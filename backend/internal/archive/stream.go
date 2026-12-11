package archive

import (
	"archive/tar"
	"bufio"
	"compress/gzip"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// WriteFolder streams regular files and directories without traversing or exporting symbolic links.
func WriteFolder(ctx context.Context, src string, w io.Writer, checkpoint func() error) error {
	root, err := os.OpenRoot(src)
	if err != nil {
		return err
	}
	defer root.Close()
	gz := gzip.NewWriter(w)
	tw := tar.NewWriter(gz)
	err = fs.WalkDir(root.FS(), ".", func(name string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if err = checkpoint(); err != nil {
			return err
		}
		if d.Type()&os.ModeSymlink != 0 {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		if !info.IsDir() && !info.Mode().IsRegular() {
			return fmt.Errorf("unsupported file %q", name)
		}
		h, err := tar.FileInfoHeader(info, "")
		if err != nil {
			return err
		}
		h.Name = name
		if err = tw.WriteHeader(h); err != nil {
			return err
		}
		if info.IsDir() {
			return nil
		}
		f, err := root.Open(name)
		if err != nil {
			return err
		}
		defer f.Close()
		_, err = io.Copy(tw, checkedReader{f, checkpoint})
		return err
	})
	if err != nil {
		return err
	}
	if err = tw.Close(); err != nil {
		return err
	}
	return gz.Close()
}

type checkedReader struct {
	r     io.Reader
	check func() error
}

// Read permits cancellation and pause between uncompressed payload chunks.
func (r checkedReader) Read(p []byte) (int, error) {
	if err := r.check(); err != nil {
		return 0, err
	}
	return r.r.Read(p)
}

// safeMember rejects traversal and any archive member nested under a symbolic link.
func safeMember(root *os.Root, name string) error {
	if !filepath.IsLocal(name) || slices.Contains(strings.Split(name, "/"), "..") {
		return fmt.Errorf("unsafe archive path %q", name)
	}
	for parent := filepath.Dir(filepath.Clean(name)); parent != "."; parent = filepath.Dir(parent) {
		info, err := root.Lstat(parent)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return err
		}
		if !info.IsDir() {
			return fmt.Errorf("invalid archive parent %q", parent)
		}
	}
	return nil
}

// safeTarget allows relative symlinks that ascend only through the member's real directory ancestors.
func safeTarget(name, target string) bool {
	if target == "" || filepath.IsAbs(target) || !filepath.IsLocal(filepath.Join(filepath.Dir(name), target)) {
		return false
	}
	named := false
	for _, part := range strings.Split(target, "/") {
		switch part {
		case "", ".":
		case "..":
			if named {
				return false
			}
		default:
			named = true
		}
	}
	return true
}

// ReadFolder extracts a streamed gzip tar into a newly staged directory and checks its gzip trailer.
func ReadFolder(ctx context.Context, dst string, r io.Reader, checkpoint func() error) error {
	root, err := os.OpenRoot(dst)
	if err != nil {
		return err
	}
	defer root.Close()
	buffered := bufio.NewReader(r)
	gz, err := gzip.NewReader(buffered)
	if err != nil {
		return err
	}
	defer gz.Close()
	gz.Multistream(false)
	payload := checkedReader{gz, checkpoint}
	tr := tar.NewReader(payload)
	type dirInfo struct {
		name  string
		mode  os.FileMode
		mtime time.Time
	}
	var dirs []dirInfo
	for {
		h, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
		if err = safeMember(root, h.Name); err != nil {
			return err
		}
		name := filepath.Clean(h.Name)
		switch h.Typeflag {
		case tar.TypeDir:
			if err = root.MkdirAll(name, 0700); err != nil {
				return err
			}
			dirs = append(dirs, dirInfo{name, h.FileInfo().Mode().Perm(), h.ModTime})
		case tar.TypeLink:
			if err = safeMember(root, h.Linkname); err != nil {
				return err
			}
			i, err := root.Lstat(h.Linkname)
			if err != nil {
				return err
			}
			if !i.Mode().IsRegular() {
				return fmt.Errorf("invalid hard link %q", h.Linkname)
			}
			if err = root.MkdirAll(filepath.Dir(name), 0700); err != nil {
				return err
			}
			if err = root.Link(h.Linkname, name); err != nil {
				return err
			}
		case tar.TypeSymlink, tar.TypeReg, tar.TypeRegA:
			if h.Typeflag == tar.TypeSymlink && !safeTarget(name, h.Linkname) {
				return fmt.Errorf("unsafe archive symlink %q", name)
			}
			if err = extractEntry(ctx, root, name, h.FileInfo().Mode(), h.ModTime, tr, h.Linkname); err != nil {
				return err
			}
		default:
			return fmt.Errorf("unsupported archive entry %q", name)
		}
	}
	if _, err = io.Copy(io.Discard, payload); err != nil {
		return err
	}
	// BSD tar pads a compressed archive written to stdout to its tape block size.
	for {
		b, err := buffered.ReadByte()
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
		if b != 0 {
			return fmt.Errorf("unexpected data following gzip member")
		}
	}
	for _, d := range slices.Backward(dirs) {
		if err = root.Chmod(d.name, d.mode); err != nil {
			return err
		}
		if !d.mtime.IsZero() {
			if err = root.Chtimes(d.name, d.mtime, d.mtime); err != nil {
				return err
			}
		}
	}
	return nil
}
