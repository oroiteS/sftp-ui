package archive

import (
	"archive/tar"
	"archive/zip"
	"compress/gzip"
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type reader struct {
	ctx context.Context
	r   io.Reader
}

// Read checks cancellation between archive chunks.
func (c reader) Read(p []byte) (int, error) {
	if e := c.ctx.Err(); e != nil {
		return 0, e
	}
	return c.r.Read(p)
}

// pack writes a complete archive beside its destination before publishing it by rename.
func pack(ctx context.Context, o options) error {
	root, e := os.OpenRoot(o.WorkingDir)
	if e != nil {
		return e
	}
	defer root.Close()
	f, e := os.CreateTemp(o.WorkingDir, ".archive-*")
	if e != nil {
		return e
	}
	defer os.Remove(f.Name())
	defer f.Close()
	var z *zip.Writer
	var t *tar.Writer
	var g *gzip.Writer
	if o.Format == "zip" {
		z = zip.NewWriter(f)
	} else {
		g = gzip.NewWriter(f)
		t = tar.NewWriter(g)
	}
	for _, target := range o.Targets {
		e = fs.WalkDir(root.FS(), filepath.Clean(target), func(name string, d fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if e := ctx.Err(); e != nil {
				return e
			}
			i, e := d.Info()
			if e != nil {
				return e
			}
			var link string
			if i.Mode()&os.ModeSymlink != 0 {
				link, e = root.Readlink(name)
				if e != nil {
					return e
				}
			} else if !i.Mode().IsRegular() && !i.IsDir() {
				return fmt.Errorf("unsupported file type %s", name)
			}
			var w io.Writer
			if z != nil {
				h, e := zip.FileInfoHeader(i)
				if e != nil {
					return e
				}
				h.Name = name
				if i.IsDir() {
					h.Name += "/"
				} else {
					h.Method = zip.Deflate
				}
				w, e = z.CreateHeader(h)
				if e != nil {
					return e
				}
				if link != "" {
					_, e = io.WriteString(w, link)
					return e
				}
			} else {
				h, e := tar.FileInfoHeader(i, link)
				if e != nil {
					return e
				}
				h.Name = name
				if e = t.WriteHeader(h); e != nil {
					return e
				}
				w = t
			}
			if !i.Mode().IsRegular() {
				return nil
			}
			src, e := root.Open(name)
			if e != nil {
				return e
			}
			defer src.Close()
			_, e = io.Copy(w, reader{ctx, src})
			return e
		})
		if e != nil {
			return e
		}
	}
	if z != nil {
		e = z.Close()
	} else {
		e = errors.Join(t.Close(), g.Close())
	}
	if e != nil {
		return e
	}
	if e = f.Close(); e != nil {
		return e
	}
	return os.Rename(f.Name(), filepath.Join(o.WorkingDir, o.OutputName))
}

// extractEntry confines writes to the extraction root and replaces complete regular files atomically.
func extractEntry(ctx context.Context, root *os.Root, name string, m os.FileMode, mtime time.Time, data io.Reader, link string) error {
	if e := ctx.Err(); e != nil {
		return e
	}
	if !filepath.IsLocal(name) {
		return fmt.Errorf("invalid archive member %q", name)
	}
	name = filepath.Clean(name)
	if m.IsDir() {
		return root.MkdirAll(name, 0755)
	}
	dir := filepath.Dir(name)
	if e := root.MkdirAll(dir, 0755); e != nil {
		return e
	}
	tmp := filepath.Join(dir, ".extract-"+rand.Text())
	defer root.Remove(tmp)
	if m&os.ModeSymlink != 0 {
		if filepath.IsAbs(link) || !filepath.IsLocal(filepath.Join(dir, link)) {
			return fmt.Errorf("invalid link target %q", link)
		}
		if e := root.Symlink(link, tmp); e != nil {
			return e
		}
		return root.Rename(tmp, name)
	}
	if !m.IsRegular() {
		return fmt.Errorf("unsupported archive member %q", name)
	}
	f, e := root.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if e != nil {
		return e
	}
	_, e = io.Copy(f, reader{ctx, data})
	if e == nil {
		e = f.Chmod(m.Perm())
	}
	e = errors.Join(e, f.Close())
	if e != nil {
		return e
	}
	if !mtime.IsZero() {
		if e = root.Chtimes(tmp, mtime, mtime); e != nil {
			return e
		}
	}
	return root.Rename(tmp, name)
}

// unpack streams local zip and tar variants into a traversal-resistant filesystem root.
func unpack(ctx context.Context, o options) error {
	if e := os.MkdirAll(o.DestDir, 0755); e != nil {
		return e
	}
	root, e := os.OpenRoot(o.DestDir)
	if e != nil {
		return e
	}
	defer root.Close()
	kind := format(o.ArchivePath)
	if kind == "zip" {
		z, e := zip.OpenReader(o.ArchivePath)
		if e != nil {
			return e
		}
		defer z.Close()
		for _, f := range z.File {
			r, e := f.Open()
			if e != nil {
				return e
			}
			link := ""
			if f.Mode()&os.ModeSymlink != 0 {
				b, err := io.ReadAll(io.LimitReader(r, 4097))
				if err != nil || len(b) > 4096 {
					r.Close()
					return fmt.Errorf("invalid link %s", f.Name)
				}
				link = string(b)
			}
			e = extractEntry(ctx, root, f.Name, f.Mode(), f.Modified, r, link)
			r.Close()
			if e != nil {
				return e
			}
		}
		return nil
	}
	f, e := os.Open(o.ArchivePath)
	if e != nil {
		return e
	}
	defer f.Close()
	var stream io.Reader = f
	if kind == "tar.gz" {
		gz, e := gzip.NewReader(f)
		if e != nil {
			return e
		}
		defer gz.Close()
		stream = gz
	}
	tr := tar.NewReader(stream)
	for {
		h, e := tr.Next()
		if e == io.EOF {
			return nil
		}
		if e != nil {
			return e
		}
		if h.Typeflag == tar.TypeLink {
			if !filepath.IsLocal(h.Linkname) || !filepath.IsLocal(h.Name) {
				return fmt.Errorf("invalid hard link %q", h.Name)
			}
			if e := root.Link(h.Linkname, h.Name); e != nil {
				return e
			}
			continue
		}
		if e = extractEntry(ctx, root, strings.TrimSuffix(h.Name, "/"), h.FileInfo().Mode(), h.ModTime, tr, h.Linkname); e != nil {
			return e
		}
	}
}
