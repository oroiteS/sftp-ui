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
	m := j.manager
	key := path.Clean(dst)
	if j.batch.direction == "upload" {
		key = j.batch.conn + "\x00" + key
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
		case <-j.ctx.Done():
			return nil, j.ctx.Err()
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
	if old != nil && settings.SkipUnchanged && info.Mode().IsRegular() && old.Mode().IsRegular() && info.Size() == old.Size() {
		delta := old.ModTime().Unix() - info.ModTime().Unix()
		if delta >= -settings.MtimeToleranceSec && delta <= settings.MtimeToleranceSec {
			return skipped
		}
	}
	if old != nil {
		action, e := j.conflict(sftpfs.Metadata(src, info), sftpfs.Metadata(dst, old))
		if e != nil {
			return e
		}
		switch action {
		case "skip":
			return skipped
		case "cancel":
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
				j.manager.mu.Unlock()
			}
		}
	}
	if e = j.checkpoint(); e != nil {
		return e
	}
	if top {
		if e = b.parents(dst); e != nil {
			return rpc.At(dst, e)
		}
	}
	if info.IsDir() {
		archived := top && (j.batch.direction == "upload" && settings.CompressFolderUpload || j.batch.direction == "download" && settings.ArchiveFolderDownload)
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
		return j.copyDir(a, b, src, dst, info, old, limit)
	}
	tmp := temporary(dst)
	defer func() {
		if err != nil {
			b.remove(tmp)
		}
	}()
	switch {
	case info.Mode()&os.ModeSymlink != 0:
		link, e := a.readlink(src)
		if e != nil {
			return rpc.At(src, e)
		}
		if e = b.symlink(link, tmp); e != nil {
			return rpc.At(tmp, e)
		}
	case info.Mode().IsRegular():
		j.manager.mu.Lock()
		j.total += info.Size()
		j.manager.mu.Unlock()
		if e = j.stream(a, b, src, tmp, info.Size(), limit); e != nil {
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
	return rpc.At(dst, b.publish(tmp, dst, old))
}

// copyDir merges existing directories and stages replacements of other object types.
func (j *job) copyDir(a, b disk, src, dst string, info, old os.FileInfo, limit *bandwidth) error {
	target := dst
	if old != nil && !old.IsDir() {
		target = temporary(dst)
		defer b.remove(target)
	}
	if old == nil || !old.IsDir() {
		if e := b.mkdir(target); e != nil {
			return rpc.At(target, e)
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
	if old == nil || !old.IsDir() {
		if e = b.attributes(target, info); e != nil {
			return rpc.At(target, e)
		}
	}
	if target != dst {
		return rpc.At(dst, b.publish(target, dst, old))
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

// stream copies a file in bounded chunks with cancellation, pause and bandwidth checks.
func (j *job) stream(a, b disk, src, tmp string, size int64, limit *bandwidth) error {
	in, e := a.open(src)
	if e != nil {
		return rpc.At(src, e)
	}
	defer in.Close()
	out, e := b.create(tmp)
	if e != nil {
		return rpc.At(tmp, e)
	}
	_, e = copyStream(j.ctx, in, out, size, limit, j.checkpoint, j.progress)
	return rpc.At(tmp, errors.Join(e, out.Close()))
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
		return remote.ReadFrom(uploadReader{control, in, size})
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
