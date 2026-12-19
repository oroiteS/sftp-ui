package transfer

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"strings"
	"sync"

	"github.com/pkg/sftp"

	"sftp-ui/backend/internal/rpc"
	"sftp-ui/backend/internal/sftpfs"
)

// available selects the first unoccupied numbered sibling.
func available(ctx context.Context, d disk, p string, isDir bool) (string, error) {
	ext := ""
	if !isDir {
		ext = path.Ext(p)
		if ext == path.Base(p) {
			ext = ""
		}
	}
	for n := 1; ; n++ {
		if e := ctx.Err(); e != nil {
			return "", e
		}
		candidate := fmt.Sprintf("%s (%d)%s", strings.TrimSuffix(p, ext), n, ext)
		_, e := d.info(candidate)
		if errors.Is(e, os.ErrNotExist) {
			return candidate, nil
		}
		if e != nil {
			return "", e
		}
	}
}

// reserve serializes competing writes to a destination until the current item publishes its result.
func (j *job) reserve(dst string) (func(), error) {
	return j.reserveContext(j.ctx, dst)
}

// reserveContext also lets cancellation cleanup acquire a lock after the attempt ended.
func (j *job) reserveContext(ctx context.Context, dst string) (func(), error) {
	m := j.manager
	key := path.Clean(dst)
	if j.batch.direction == "upload" {
		key = j.endpoint + "\x00" + key
	}
	for {
		m.mu.Lock()
		if m.destinations == nil {
			m.destinations = make(map[string]chan struct{})
		}
		wait := m.destinations[key]
		if wait == nil {
			wait = make(chan struct{})
			m.destinations[key] = wait
			m.mu.Unlock()
			return func() { m.mu.Lock(); delete(m.destinations, key); close(wait); m.mu.Unlock() }, nil
		}
		m.mu.Unlock()
		select {
		case <-wait:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
}

// reserveCopy reserves the numbered path and checks for siblings published while waiting for it.
func (j *job) reserveCopy(d disk, original string, isDir bool) (string, func(), error) {
	for {
		candidate, err := available(j.ctx, d, original, isDir)
		if err != nil {
			return "", nil, err
		}
		release, err := j.reserve(candidate)
		if err != nil {
			return "", nil, err
		}
		_, err = d.info(candidate)
		if errors.Is(err, os.ErrNotExist) {
			return candidate, release, nil
		}
		release()
		if err != nil {
			return "", nil, err
		}
	}
}

// copyNode resolves conflicts at the destination and never descends into a source symlink.
func (j *job) copyNode(a, b disk, src, dst string, limit *bandwidth, top bool) (err error) {
	if e := j.checkpoint(); e != nil {
		return e
	}
	if path.Clean(dst) == "/" {
		return rpc.Invalid("Destination must name a child of the filesystem root")
	}
	info, e := a.info(src)
	if e != nil {
		return rpc.At(src, e)
	}
	release, e := j.reserve(dst)
	if e != nil {
		return e
	}
	defer release()
	old, e := b.info(dst)
	if e != nil && !errors.Is(e, os.ErrNotExist) {
		return rpc.At(dst, e)
	}
	settings := j.manager.settings()
	key, record := j.record(src, dst, info)
	var previous checkpoint
	if j.resume {
		previous, e = j.records.load(key)
		if e != nil {
			return e
		}
	}
	record.TargetVersion = targetVersion(old)
	resumedChild := !top && previous.Published
	continuing := !previous.Published && previous.paths == record.paths && previous.Direction == record.Direction &&
		(previous.TargetVersion == record.TargetVersion || info.IsDir() && old != nil && old.IsDir())
	if old != nil && !continuing && (settings.SkipUnchanged || resumedChild) && info.Mode().IsRegular() && old.Mode().IsRegular() && info.Size() == old.Size() {
		delta := old.ModTime().Unix() - info.ModTime().Unix()
		if delta >= -settings.MtimeToleranceSec && delta <= settings.MtimeToleranceSec {
			if resumedChild {
				j.credit(info.Size(), info.Size())
				return nil
			}
			return skipped
		}
	}
	if old != nil && !continuing && !(j.resume && !top && info.IsDir() && old.IsDir()) {
		action, e := j.conflict(sftpfs.Metadata(src, info), sftpfs.Metadata(dst, old))
		if e != nil {
			return e
		}
		if info.Mode().IsRegular() && previous.PartPath != "" && (action == "skip" || action == "keep_both") {
			if e = j.discardPart(b, key, previous); e != nil {
				return e
			}
		}
		switch action {
		case "skip":
			return skipped
		case "cancel":
			j.cancel(errUserCancelled)
			return context.Canceled
		case "keep_both":
			candidate, release, e := j.reserveCopy(b, dst, info.IsDir())
			if e != nil {
				return e
			}
			defer release()
			dst = candidate
			old = nil
			if top {
				j.manager.mu.Lock()
				if j.batch.direction == "upload" {
					j.RemotePath = dst
				} else {
					j.LocalPath = dst
				}
				j.change(j.state, nil)
				j.manager.mu.Unlock()
			}
			key, record = j.record(src, dst, info)
			if j.resume {
				previous, e = j.records.load(key)
				if e != nil {
					return e
				}
			}
		}
	}
	if e = j.checkpoint(); e != nil {
		return e
	}
	if top {
		j.manager.owners.Store(j.group()+j.endpoint, j)
		if e = b.parents(dst); e != nil {
			return rpc.At(dst, e)
		}
	}
	if info.IsDir() {
		archived := top && !j.resume && (j.batch.direction == "upload" && settings.CompressFolderUpload || j.batch.direction == "download" && settings.ArchiveFolderDownload)
		if archived {
			if old == nil || !old.IsDir() {
				handled, err := j.archiveFolder(b, src, dst, info, old, limit)
				if handled || err != nil {
					return err
				}
			} else {
				j.manager.log.Record("transfer.archive.merge_fallback", j.id, "")
			}
		}
		if old != nil && !old.IsDir() {
			record.PartPath = stagingPath(dst, key)
		}
		if e = j.records.save(key, record); e != nil {
			return e
		}
		return j.copyDir(a, b, src, dst, info, old, limit, key, record.PartPath, previous.PartPath, top)
	}
	tmp := record.PartPath
	switch {
	case info.Mode()&os.ModeSymlink != 0:
		tmp = temporary(dst)
		defer func() {
			if err != nil {
				b.remove(tmp)
			}
		}()
		link, e := a.readlink(src)
		if e != nil {
			return rpc.At(src, e)
		}
		if e = b.symlink(link, tmp); e != nil {
			return rpc.At(tmp, e)
		}
	case info.Mode().IsRegular():
		if e = j.stream(a, b, src, key, record, previous, limit); e != nil {
			return e
		}
		if e = b.attributes(tmp, info); e != nil {
			return rpc.At(tmp, e)
		}
	default:
		return fmt.Errorf("unsupported file type: %s", src)
	}
	if e = j.checkpoint(); e != nil {
		return e
	}
	if e = b.publish(tmp, dst, old); e != nil {
		return rpc.At(dst, e)
	}
	if info.Mode().IsRegular() {
		if top {
			return j.records.forget(key)
		}
		record.Published = true
		record.PartPath = ""
		record.TargetVersion = ""
		return j.records.save(key, record)
	}
	return nil
}

// prepareDirectory reuses a paused stage only for a resume and recreates it for a fresh transfer.
func (j *job) prepareDirectory(b disk, target, stage, previousStage string) error {
	err := b.mkdir(target)
	if err == nil || stage == "" {
		return err
	}
	// SFTP v3 reports an existing directory as a generic failure.
	existing, statErr := b.info(target)
	if statErr != nil || !existing.IsDir() {
		return err
	}
	if j.resume {
		if stage == previousStage {
			return nil
		}
		return err
	}
	var status *sftp.StatusError
	if !errors.Is(err, os.ErrExist) && !(errors.As(err, &status) && status.FxCode() == sftp.ErrSSHFxFailure) {
		return err
	}
	if err = b.remove(target); err != nil {
		return err
	}
	return b.mkdir(target)
}

// copyDir merges existing directories and stages replacements of other object types.
func (j *job) copyDir(a, b disk, src, dst string, info, old os.FileInfo, limit *bandwidth, key, stage, previousStage string, top bool) error {
	target := dst
	if stage != "" {
		target = stage
	}
	if old == nil || stage != "" {
		if err := j.prepareDirectory(b, target, stage, previousStage); err != nil {
			return rpc.At(target, err)
		}
	}
	names, e := a.list(j.ctx, src)
	if e != nil {
		return rpc.At(src, e)
	}
	if e = j.copyChildren(a, b, src, target, names, limit); e != nil {
		return e
	}
	if e = j.checkpoint(); e != nil {
		return e
	}
	keys := []string{key}
	if top {
		keys, e = j.finishTree(b, stage)
		if e != nil {
			return e
		}
	}
	if old == nil || !old.IsDir() {
		if e = b.attributes(target, info); e != nil {
			return rpc.At(target, e)
		}
	}
	if target != dst {
		if e = b.publish(target, dst, old); e != nil {
			return rpc.At(dst, e)
		}
	}
	for _, key := range keys {
		if e = j.records.forget(key); e != nil {
			return e
		}
	}
	return nil
}

// copyChildren uses available batch capacity and runs remaining work on the caller.
func (j *job) copyChildren(a, b disk, src, dst string, names []string, limit *bandwidth) error {
	var children sync.WaitGroup
	for index, name := range names {
		if j.ctx.Err() != nil {
			break
		}
		if name == "." || name == ".." || name != path.Base(name) {
			j.cancel(fmt.Errorf("invalid child name %q", name))
			break
		}
		copyChild := func() {
			err := j.copyNode(a, b, path.Join(src, name), path.Join(dst, name), limit, false)
			if err != nil && !errors.Is(err, skipped) {
				j.cancel(err)
			}
		}
		// Run the last child inline so a one-child directory never occupies an idle parent slot.
		if index == len(names)-1 {
			copyChild()
			break
		}
		if ok, _ := j.trySlot(); ok {
			children.Go(func() { defer j.releaseSlot(); copyChild() })
		} else {
			copyChild()
		}
	}
	children.Wait()
	return context.Cause(j.ctx)
}

// stream repositions both ends, invalidating any previous clean mark before writing.
func (j *job) stream(a, b disk, src, key string, c checkpoint, previous checkpoint, limit *bandwidth) error {
	in, err := a.open(src)
	if err != nil {
		return rpc.At(src, err)
	}
	defer in.Close()
	var offset int64
	part, err := b.info(c.PartPath)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if part != nil {
		if !part.Mode().IsRegular() {
			return os.ErrExist
		}
		if j.resume {
			offset = previous.offset(c, part.Size(), j.manager.settings().MtimeToleranceSec)
		}
	}
	if offset > 0 && offset == c.SourceSize {
		j.credit(c.SourceSize, offset)
		return nil
	}
	if _, err = in.Seek(offset, io.SeekStart); err != nil {
		return err
	}
	out, err := b.openPart(c.PartPath, part == nil)
	if err != nil {
		return rpc.At(c.PartPath, err)
	}
	if err = out.Truncate(offset); err == nil {
		_, err = out.Seek(offset, io.SeekStart)
	}
	if err == nil {
		err = j.records.save(key, c)
	}
	if err != nil {
		return errors.Join(err, out.Close())
	}
	j.credit(c.SourceSize, offset)
	if offset < c.SourceSize {
		var n int64
		n, err = copyStream(j.ctx, in, out, c.SourceSize-offset, limit, j.checkpoint, j.progress)
		if err == nil && n != c.SourceSize-offset {
			err = io.ErrUnexpectedEOF
		}
	}
	// ReadFrom has joined every outstanding request. Its cursor points at the
	// earliest failed write, whereas the remote stat may include later packets.
	safe, seekErr := out.Seek(0, io.SeekCurrent)
	if seekErr == nil && err != nil && c.Direction == "upload" {
		seekErr = out.Truncate(safe)
	}
	closeErr := out.Close()
	if seekErr == nil && closeErr == nil {
		c.SafeOffset = safe
		c.CleanPause = err == nil || errors.Is(context.Cause(j.ctx), errPaused) && errors.Is(err, context.Canceled)
		if err != nil || c.Direction == "upload" {
			seekErr = j.records.save(key, c)
		}
	}
	return rpc.At(c.PartPath, errors.Join(err, seekErr, closeErr))
}

type streamControl struct {
	ctx        context.Context
	limit      *bandwidth
	checkpoint func() error
	progress   func(int)
}

// allowance waits for the next portion of the stream to pass both the rate and pause controls.
func (c streamControl) allowance(n int) (int, error) {
	allowed, err := c.limit.acquire(c.ctx, n)
	if err != nil {
		return 0, err
	}
	return allowed, c.checkpoint()
}

type uploadReader struct {
	streamControl
	source io.Reader
	size   int64
}

// Size provides the source length used by sftp.File.ReadFrom to size its packet pipeline.
func (r uploadReader) Size() int64 { return r.size }

// Read meters actual source bytes before handing each packet to the SFTP offset writer.
func (r uploadReader) Read(p []byte) (int, error) {
	if err := r.checkpoint(); err != nil {
		return 0, err
	}
	n, readErr := r.source.Read(p)
	for pos := 0; pos < n; {
		allowed, err := r.allowance(n - pos)
		if err != nil {
			return pos, err
		}
		r.progress(allowed)
		pos += allowed
	}
	return n, readErr
}

type downloadWriter struct {
	streamControl
	target io.Writer
}

// Write drains a reassembled SFTP packet in order and reports bytes accepted by the target.
func (w downloadWriter) Write(p []byte) (int, error) {
	pos := 0
	for pos < len(p) {
		allowed, err := w.allowance(len(p) - pos)
		if err != nil {
			return pos, err
		}
		n, err := w.target.Write(p[pos : pos+allowed])
		if n > 0 {
			w.progress(n)
			pos += n
		}
		if err != nil {
			return pos, err
		}
		if n != allowed {
			return pos, io.ErrShortWrite
		}
	}
	return pos, nil
}

// copyStream lets the remote file drive concurrent offset writes or ordered, pipelined reads.
func copyStream(ctx context.Context, in io.Reader, out io.Writer, size int64, limit *bandwidth, checkpoint func() error, progress func(int)) (int64, error) {
	if err := checkpoint(); err != nil {
		return 0, err
	}
	control := streamControl{ctx, limit, checkpoint, progress}
	if remote, ok := out.(*sftp.File); ok {
		var written int64
		for written < size {
			// Drain every packet in this window before issuing writes in the next one.
			chunk := min(size-written, uploadSafetyWindow)
			n, err := remote.ReadFrom(uploadReader{control, io.LimitReader(in, chunk), chunk})
			written += n
			if err != nil || n < chunk {
				return written, err
			}
		}
		return written, nil
	}
	return io.Copy(downloadWriter{control, out}, in)
}

// preview downloads one regular remote file into a private cache using atomic replacement.
func (m *Manager) preview(ctx context.Context, p struct{ ConnectionID, RemotePath, CacheDir string }) (any, error) {
	if !sftpfs.ValidPath(p.RemotePath) || !sftpfs.ValidPath(p.CacheDir) {
		return nil, rpc.Invalid("Expected absolute remotePath and cacheDir")
	}
	s, e := m.pool.Get(p.ConnectionID)
	if e != nil {
		return nil, e
	}
	f, e := s.SFTP.Open(p.RemotePath)
	if e != nil {
		return nil, rpc.At(p.RemotePath, e)
	}
	defer f.Close()
	i, e := f.Stat()
	if e != nil {
		return nil, e
	}
	if !i.Mode().IsRegular() {
		return nil, rpc.Invalid("Preview requires a regular file")
	}
	if e = os.MkdirAll(p.CacheDir, 0700); e != nil {
		return nil, rpc.At(p.CacheDir, e)
	}
	pout := path.Join(p.CacheDir, path.Base(p.RemotePath))
	tmp, e := os.CreateTemp(p.CacheDir, ".preview-*")
	if e != nil {
		return nil, e
	}
	defer os.Remove(tmp.Name())
	n, e := copyStream(ctx, f, tmp, i.Size(), m.downloadLimiter, ctx.Err, func(int) {})
	if e = errors.Join(e, tmp.Close()); e != nil {
		return nil, e
	}
	if e = os.Rename(tmp.Name(), pout); e != nil {
		return nil, rpc.At(pout, e)
	}
	return rpc.M{"localPath": pout, "size": n}, nil
}
