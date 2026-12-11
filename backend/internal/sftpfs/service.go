package sftpfs

import (
	"context"
	"fmt"
	"os"
	"path"
	"strings"

	"github.com/pkg/sftp"

	"sftp-ui/backend/internal/rpc"
	"sftp-ui/backend/internal/sshpool"
)

type Entry struct {
	Name       string `json:"name"`
	Path       string `json:"path"`
	IsDir      bool   `json:"isDir"`
	IsSymlink  bool   `json:"isSymlink"`
	LinkTarget string `json:"linkTarget,omitempty"`
	Size       int64  `json:"size"`
	ModTime    int64  `json:"modTime"`
	Mode       uint32 `json:"mode"`
	ModeString string `json:"modeString"`
}
type Meta struct {
	Path    string `json:"path"`
	Size    int64  `json:"size"`
	ModTime int64  `json:"modTime"`
	IsDir   bool   `json:"isDir"`
}

// Metadata encodes a path and its comparison or conflict attributes.
func Metadata(p string, i os.FileInfo) Meta { return Meta{p, i.Size(), i.ModTime().Unix(), i.IsDir()} }

// ValidPath enforces the absolute path contract for filesystem operations.
func ValidPath(p string) bool { return path.IsAbs(p) && !strings.ContainsRune(p, 0) }

// fileEntry combines lstat metadata with link information and POSIX permission bits.
func fileEntry(c *sftp.Client, p string, i os.FileInfo) (Entry, error) {
	mode := i.Mode()
	bits := uint32(mode.Perm())
	for flag, n := range map[os.FileMode]uint32{os.ModeSetuid: 04000, os.ModeSetgid: 02000, os.ModeSticky: 01000} {
		if mode&flag != 0 {
			bits |= n
		}
	}
	perm := []byte(mode.Perm().String())
	switch {
	case mode.IsDir():
		perm[0] = 'd'
	case mode&os.ModeSymlink != 0:
		perm[0] = 'l'
	case mode&os.ModeNamedPipe != 0:
		perm[0] = 'p'
	case mode&os.ModeSocket != 0:
		perm[0] = 's'
	case mode&os.ModeCharDevice != 0:
		perm[0] = 'c'
	case mode&os.ModeDevice != 0:
		perm[0] = 'b'
	}
	for j, v := range []uint32{04000, 02000, 01000} {
		if bits&v != 0 {
			k := 3 + j*3
			ch := byte("sst"[j])
			if perm[k] != 'x' {
				ch -= 32
			}
			perm[k] = ch
		}
	}
	e := Entry{Name: path.Base(p), Path: p, IsDir: i.IsDir(), IsSymlink: mode&os.ModeSymlink != 0, Size: i.Size(), ModTime: i.ModTime().Unix(), Mode: bits, ModeString: string(perm)}
	if e.IsSymlink {
		target, err := c.ReadLink(p)
		if err != nil {
			return e, err
		}
		e.LinkTarget = target
		if info, err := c.Stat(p); err == nil {
			e.IsDir = info.IsDir()
		}
	}
	return e, nil
}

// Remove deletes a tree without following symlinks and checks cancellation between entries.
func Remove(ctx context.Context, c *sftp.Client, p string, recursive bool) error {
	if !ValidPath(p) || path.Clean(p) == "/" {
		return rpc.Invalid("Expected a non-root absolute path")
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	i, err := c.Lstat(p)
	if err != nil {
		return err
	}
	if !i.IsDir() {
		return c.Remove(p)
	}
	if recursive {
		entries, e := c.ReadDirContext(ctx, p)
		if e != nil {
			return e
		}
		for _, entry := range entries {
			if err := Remove(ctx, c, path.Join(p, entry.Name()), true); err != nil {
				return err
			}
		}
	}
	return c.RemoveDirectory(p)
}

type args struct {
	ConnectionID, Path, OldPath, NewPath string
	ShowHidden, Recursive                bool
	Paths                                []string
	Mode                                 *uint32
}

// Register installs remote browsing, metadata, and mutating operations.
func Register(r *rpc.Router, pool *sshpool.Pool) {
	for _, method := range []string{"list", "stat", "mkdir", "createFile", "rename", "delete", "chmod"} {
		rpc.Bind(r, "sftp."+method, func(ctx context.Context, a args) (any, error) {
			s, e := pool.Get(a.ConnectionID)
			if e != nil {
				return nil, e
			}
			c := s.SFTP
			p := a.Path
			if method != "rename" && method != "delete" && !ValidPath(p) {
				return nil, rpc.Invalid("Expected an absolute path")
			}
			switch method {
			case "list":
				items, e := c.ReadDirContext(ctx, p)
				if e != nil {
					return nil, rpc.At(p, e)
				}
				entries := []Entry{}
				for _, i := range items {
					if !a.ShowHidden && strings.HasPrefix(i.Name(), ".") {
						continue
					}
					entry, e := fileEntry(c, path.Join(p, i.Name()), i)
					if e != nil {
						return nil, rpc.At(p, e)
					}
					entries = append(entries, entry)
				}
				return rpc.M{"entries": entries, "path": p}, nil
			case "stat":
				i, e := c.Lstat(p)
				if e != nil {
					return nil, rpc.At(p, e)
				}
				entry, e := fileEntry(c, p, i)
				return rpc.M{"entry": entry}, rpc.At(p, e)
			case "mkdir":
				e = c.Mkdir(p)
			case "createFile":
				var f *sftp.File
				f, e = c.OpenFile(p, os.O_WRONLY|os.O_CREATE|os.O_EXCL)
				if e == nil {
					e = f.Close()
				}
			case "rename":
				if !ValidPath(a.OldPath) || !ValidPath(a.NewPath) {
					return nil, rpc.Invalid("Expected oldPath and newPath")
				}
				p = a.OldPath
				e = c.Rename(p, a.NewPath)
			case "delete":
				if len(a.Paths) == 0 {
					return nil, rpc.Invalid("paths is required")
				}
				for _, name := range a.Paths {
					if !ValidPath(name) || path.Clean(name) == "/" {
						return nil, rpc.Invalid("Invalid deletion path")
					}
				}
				for _, name := range a.Paths {
					if err := Remove(ctx, c, path.Clean(name), a.Recursive); err != nil {
						return nil, rpc.At(name, err)
					}
				}
				return rpc.M{"deletedCount": len(a.Paths)}, nil
			case "chmod":
				if a.Mode == nil || *a.Mode > 07777 {
					return nil, rpc.Invalid("mode must contain only the lower 12 bits")
				}
				m := os.FileMode(*a.Mode & 0777)
				for bit, flag := range map[uint32]os.FileMode{04000: os.ModeSetuid, 02000: os.ModeSetgid, 01000: os.ModeSticky} {
					if *a.Mode&bit != 0 {
						m |= flag
					}
				}
				e = c.Chmod(p, m)
			default:
				return nil, fmt.Errorf("unexpected operation %s", method)
			}
			if e != nil {
				if method == "mkdir" || method == "createFile" || method == "rename" {
					dest := p
					if method == "rename" {
						dest = a.NewPath
					}
					if _, exists := c.Lstat(dest); exists == nil {
						return nil, rpc.At(dest, os.ErrExist)
					}
				}
				return nil, rpc.At(p, e)
			}
			return rpc.M{"ok": true}, nil
		})
	}
}
