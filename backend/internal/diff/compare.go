package diff

import (
	"context"
	"errors"
	"io"
	"io/fs"
	"os"
	"path"
	"slices"
	"strings"
	"sync"
	"time"

	"sftp-ui/backend/internal/rpc"
	"sftp-ui/backend/internal/sftpfs"
	"sftp-ui/backend/internal/sshpool"
)

type options struct {
	ConnectionID, LocalDir, RemoteDir string
	IgnorePatterns                    []string
	MtimeToleranceSec                 *int64
	IncludeSame                       bool
}
type item struct {
	RelativePath string       `json:"relativePath"`
	IsDir        bool         `json:"isDir"`
	Status       string       `json:"status"`
	Local        *sftpfs.Meta `json:"localMeta,omitempty"`
	Remote       *sftpfs.Meta `json:"remoteMeta,omitempty"`
}

// A reader visits immediate children with link-aware metadata. The caller can filter
// a name before a local DirEntry.Info call incurs a stat.
type readDir func(context.Context, string, func(fs.DirEntry) error) error

// localEntries reads one directory in cancellable batches without following child links.
func localEntries(ctx context.Context, dir string, visit func(fs.DirEntry) error) error {
	f, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer f.Close()
	for ctx.Err() == nil {
		entries, err := f.ReadDir(128)
		for _, entry := range entries {
			if e := visit(entry); e != nil {
				return e
			}
		}
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
	}
	return ctx.Err()
}

type directory struct {
	rel      string
	children [2]map[string]*sftpfs.Meta
}
type scan struct {
	ignorePatterns []string
	includeSame    bool
	roots          [2]string
	readers        [2]readDir
	tolerance      int64
	id             string
	emit           rpc.Emitter
	mu             sync.Mutex
	counts         [2]int
	last           time.Time
}

// progress counts visible entries and serializes throttled notifications across both sides.
func (s *scan) progress(side int, relative string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if relative != "" {
		s.counts[side]++
		if time.Since(s.last) < 150*time.Millisecond {
			return
		}
	}
	s.last = time.Now()
	s.emit("diff.progress", rpc.M{"scanId": s.id, "scannedLocal": s.counts[0], "scannedRemote": s.counts[1], "currentPath": relative})
}

// ignored applies the validated name and relative-path globs before inspecting metadata.
func (s *scan) ignored(base, rel string) bool {
	for _, pattern := range s.ignorePatterns {
		match, _ := path.Match(pattern, base)
		if match {
			return true
		}
		match, _ = path.Match(pattern, rel)
		if match {
			return true
		}
	}
	return false
}

// children indexes only the visible immediate children of one directory.
func (s *scan) children(ctx context.Context, side int, rel string) (map[string]*sftpfs.Meta, error) {
	dir := path.Join(s.roots[side], rel)
	entries := make(map[string]*sftpfs.Meta)
	err := s.readers[side](ctx, dir, func(entry fs.DirEntry) error {
		if err := ctx.Err(); err != nil {
			return err
		}
		name := entry.Name()
		child := path.Join(rel, name)
		if s.ignored(name, child) {
			return nil
		}
		info, err := entry.Info()
		if err != nil {
			return rpc.At(path.Join(dir, name), err)
		}
		meta := sftpfs.Metadata(path.Join(dir, name), info)
		entries[name] = &meta
		s.progress(side, child)
		return nil
	})
	return entries, rpc.At(dir, err)
}

// readPairs serves one directory at a time and overlaps its local and remote reads.
func (s *scan) readPairs(ctx context.Context, cancel context.CancelCauseFunc, jobs <-chan string, ready chan<- directory) {
	for rel := range jobs {
		if ctx.Err() != nil {
			return
		}
		pair := directory{rel: rel}
		read := func(side int) {
			entries, err := s.children(ctx, side, rel)
			if err != nil {
				cancel(err)
				return
			}
			pair.children[side] = entries
		}
		var wg sync.WaitGroup
		wg.Go(func() { read(0) })
		read(1)
		wg.Wait()
		select {
		case <-ctx.Done():
			return
		case ready <- pair:
		}
	}
}

// status classifies metadata using whole-second timestamps before testing file sizes.
func status(l, r *sftpfs.Meta, t int64) string {
	switch {
	case l == nil:
		return "remote_only"
	case r == nil:
		return "local_only"
	case l.IsDir != r.IsDir:
		return "size_mismatch"
	case l.ModTime-r.ModTime > t:
		return "local_newer"
	case r.ModTime-l.ModTime > t:
		return "remote_newer"
	case !l.IsDir && l.Size != r.Size:
		return "size_mismatch"
	default:
		return "same"
	}
}

type comparison struct {
	items   []item
	summary map[string]int
}

var countKeys = map[string]string{
	"same":          "sameCount",
	"local_only":    "localOnlyCount",
	"remote_only":   "remoteOnlyCount",
	"local_newer":   "localNewerCount",
	"remote_newer":  "remoteNewerCount",
	"size_mismatch": "sizeMismatchCount",
}

// record counts one visible entry and retains only rows requested by the caller.
func (s *scan) record(out *comparison, rel string, l, r *sftpfs.Meta) {
	state := status(l, r, s.tolerance)
	out.summary["totalCount"]++
	out.summary[countKeys[state]]++
	if s.includeSame || state != "same" {
		out.items = append(out.items, item{rel, l != nil && l.IsDir || r != nil && r.IsDir, state, l, r})
	}
}

// compareDirectory adds shared directories to the queue and represents one-sided subtrees by their roots.
func (s *scan) compareDirectory(ctx context.Context, pair directory, out *comparison, queue *[]string) error {
	local, remote := pair.children[0], pair.children[1]
	for name, l := range local {
		if err := ctx.Err(); err != nil {
			return err
		}
		rel := path.Join(pair.rel, name)
		r := remote[name]
		s.record(out, rel, l, r)
		if l.IsDir && r != nil && r.IsDir {
			*queue = append(*queue, rel)
		}
		delete(remote, name)
	}
	for name, r := range remote {
		if err := ctx.Err(); err != nil {
			return err
		}
		s.record(out, path.Join(pair.rel, name), nil, r)
	}
	return nil
}

// compare schedules shared directories across eight workers and joins every read before returning.
func (s *scan) compare(parent context.Context) (comparison, error) {
	ctx, cancel := context.WithCancelCause(parent)
	jobs := make(chan string)
	ready := make(chan directory)
	var workers sync.WaitGroup
	for range 8 {
		workers.Go(func() { s.readPairs(ctx, cancel, jobs, ready) })
	}
	defer func() {
		cancel(nil)
		close(jobs)
		workers.Wait()
	}()
	out := comparison{items: []item{}, summary: map[string]int{"totalCount": 0}}
	for _, key := range countKeys {
		out.summary[key] = 0
	}
	queue := []string{""}
	active := 0
	for len(queue) > 0 || active > 0 {
		var send chan string
		var next string
		if len(queue) > 0 {
			send = jobs
			next = queue[0]
		}
		select {
		case <-ctx.Done():
			return comparison{}, context.Cause(ctx)
		case send <- next:
			queue[0] = ""
			queue = queue[1:]
			active++
		case pair := <-ready:
			active--
			if err := s.compareDirectory(ctx, pair, &out, &queue); err != nil {
				return comparison{}, context.Cause(ctx)
			}
		}
	}
	if err := context.Cause(ctx); err != nil {
		return comparison{}, err
	}
	slices.SortFunc(out.items, func(a, b item) int { return strings.Compare(a.RelativePath, b.RelativePath) })
	if err := context.Cause(ctx); err != nil {
		return comparison{}, err
	}
	s.progress(0, "")
	return out, nil
}

// Register installs the concurrent, cancellable directory comparison method.
func Register(router *rpc.Router, pool *sshpool.Pool) {
	rpc.Bind(router, "diff.compare", func(ctx context.Context, p options) (any, error) {
		if !sftpfs.ValidPath(p.LocalDir) || !sftpfs.ValidPath(p.RemoteDir) {
			return nil, rpc.Invalid("Expected absolute localDir and remoteDir")
		}
		s, e := pool.Get(p.ConnectionID)
		if e != nil {
			return nil, e
		}
		tolerance := int64(2)
		if p.MtimeToleranceSec != nil {
			tolerance = *p.MtimeToleranceSec
		}
		if tolerance < 0 {
			return nil, rpc.Invalid("mtimeToleranceSec must be nonnegative")
		}
		if p.IgnorePatterns == nil {
			p.IgnorePatterns = []string{".git", "node_modules", ".DS_Store", "__pycache__", ".build"}
		}
		for _, pattern := range p.IgnorePatterns {
			if _, e := path.Match(pattern, ""); e != nil {
				return nil, rpc.Invalid(e.Error())
			}
		}
		remoteEntries := func(ctx context.Context, dir string, visit func(fs.DirEntry) error) error {
			infos, err := s.SFTP.ReadDirContext(ctx, dir)
			if err != nil {
				return err
			}
			for _, info := range infos {
				if err := visit(fs.FileInfoToDirEntry(info)); err != nil {
					return err
				}
			}
			return nil
		}
		scan := scan{
			ignorePatterns: p.IgnorePatterns,
			includeSame:    p.IncludeSame,
			roots:          [2]string{p.LocalDir, p.RemoteDir},
			readers:        [2]readDir{localEntries, remoteEntries},
			tolerance:      tolerance,
			id:             rpc.ID("scan"),
			emit:           router.Emit,
		}
		out, err := scan.compare(ctx)
		if err != nil {
			return nil, err
		}
		return rpc.M{"scanId": scan.id, "localDir": p.LocalDir, "remoteDir": p.RemoteDir, "summary": out.summary, "items": out.items}, nil
	})
}
