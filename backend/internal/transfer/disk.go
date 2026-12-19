package transfer

import (
	"context"
	"crypto/rand"
	"errors"
	"io"
	"os"
	"path"
	"time"

	"github.com/pkg/sftp"

	"sftp-ui/backend/internal/sftpfs"
)

type disk struct{ client *sftp.Client }

// localDisk selects macOS filesystem operations.
func localDisk() disk { return disk{} }

// remoteDisk selects operations on the current SFTP session.
func remoteDisk(c *sftp.Client) disk { return disk{c} }

// info inspects a path without traversing its final link.
func (d disk) info(p string) (os.FileInfo, error) {
	if d.client != nil {
		return d.client.Lstat(p)
	}
	return os.Lstat(p)
}

// list enumerates immediate child names.
func (d disk) list(ctx context.Context, p string) ([]string, error) {
	var names []string
	if d.client != nil {
		entries, e := d.client.ReadDirContext(ctx, p)
		if e != nil {
			return nil, e
		}
		for _, i := range entries {
			names = append(names, i.Name())
		}
	} else {
		entries, e := os.ReadDir(p)
		if e != nil {
			return nil, e
		}
		for _, i := range entries {
			names = append(names, i.Name())
		}
	}
	return names, nil
}

// open opens a regular source stream.
func (d disk) open(p string) (io.ReadSeekCloser, error) {
	if d.client != nil {
		return d.client.Open(p)
	}
	return os.Open(p)
}

type partFile interface {
	io.WriteCloser
	io.Seeker
	Truncate(int64) error
}

// openPart never uses append, which overrides explicit SFTP packet offsets.
func (d disk) openPart(p string, create bool) (partFile, error) {
	flags := os.O_WRONLY
	if create {
		flags |= os.O_CREATE | os.O_EXCL
	}
	if d.client != nil {
		return d.client.OpenFile(p, flags)
	}
	return os.OpenFile(p, flags, 0600)
}

// mkdir creates one directory, requiring its parent to exist.
func (d disk) mkdir(p string) error {
	if d.client != nil {
		return d.client.Mkdir(p)
	}
	return os.Mkdir(p, 0755)
}

// parents creates missing parent directories for a user-selected destination.
func (d disk) parents(p string) error {
	if d.client != nil {
		return d.client.MkdirAll(path.Dir(p))
	}
	return os.MkdirAll(path.Dir(p), 0755)
}

// readlink returns the stored link target without traversing it.
func (d disk) readlink(p string) (string, error) {
	if d.client != nil {
		return d.client.ReadLink(p)
	}
	return os.Readlink(p)
}

// symlink copies the link itself, preventing recursive cycles in its target.
func (d disk) symlink(target, p string) error {
	if d.client != nil {
		return d.client.Symlink(target, p)
	}
	return os.Symlink(target, p)
}

// rename moves a path with the endpoint's ordinary rename semantics.
func (d disk) rename(src, dst string) error {
	if d.client != nil {
		return d.client.Rename(src, dst)
	}
	return os.Rename(src, dst)
}

// remove disposes of temporary or replaced paths without following symlinks.
func (d disk) remove(p string) error {
	if d.client != nil {
		return sftpfs.Remove(context.Background(), d.client, p, true)
	}
	return os.RemoveAll(p)
}

// attributes preserves permissions and modification time for later directory comparisons.
func (d disk) attributes(p string, i os.FileInfo) error {
	mtime := i.ModTime().Truncate(time.Second)
	if d.client != nil {
		if e := d.client.Chmod(p, i.Mode().Perm()); e != nil {
			return e
		}
		return d.client.Chtimes(p, mtime, mtime)
	}
	if e := os.Chmod(p, i.Mode().Perm()); e != nil {
		return e
	}
	return os.Chtimes(p, mtime, mtime)
}

// temporary returns an unpredictable sibling name for same-filesystem staging.
func temporary(p string) string { return path.Join(path.Dir(p), ".sftpui-"+rand.Text()) }

// publish installs a complete file and rolls back the old destination if rename fails.
func (d disk) publish(tmp, dst string, old os.FileInfo) error {
	if old == nil {
		if d.client != nil {
			return d.rename(tmp, dst)
		}
		i, err := os.Lstat(tmp)
		if err != nil {
			return err
		}
		if i.Mode()&os.ModeSymlink != 0 {
			link, err := os.Readlink(tmp)
			if err != nil {
				return err
			}
			if err := os.Symlink(link, dst); err != nil {
				return err
			}
			return os.Remove(tmp)
		}
		if e := os.Link(tmp, dst); e != nil {
			return e
		}
		return os.Remove(tmp)
	}
	staged, err := d.info(tmp)
	if err != nil {
		return err
	}
	if !old.IsDir() && !staged.IsDir() {
		if d.client == nil {
			return os.Rename(tmp, dst)
		}
		if _, ok := d.client.HasExtension("posix-rename@openssh.com"); ok {
			return d.client.PosixRename(tmp, dst)
		}
	}
	backup := temporary(dst)
	if e := d.rename(dst, backup); e != nil {
		return e
	}
	if e := d.rename(tmp, dst); e != nil {
		return errors.Join(e, d.rename(backup, dst))
	}
	return d.remove(backup)
}
