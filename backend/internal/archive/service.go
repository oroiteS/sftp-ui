package archive

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"path"
	"path/filepath"
	"strings"

	"golang.org/x/crypto/ssh"
	"golang.org/x/crypto/ssh/agent"

	"sftp-ui/backend/internal/rpc"
	"sftp-ui/backend/internal/sftpfs"
	"sftp-ui/backend/internal/sshpool"
)

type options struct {
	Scope, ConnectionID, WorkingDir, OutputName, Format, ArchivePath, DestDir string
	Targets                                                                   []string
}

// Quote encodes exactly one POSIX shell word.
func Quote(s string) string { return "'" + strings.ReplaceAll(s, "'", "'\\''") + "'" }

// format identifies supported archive extensions, including gzip-compressed tar aliases.
func format(p string) string {
	p = strings.ToLower(p)
	switch {
	case strings.HasSuffix(p, ".zip"):
		return "zip"
	case strings.HasSuffix(p, ".tgz"), strings.HasSuffix(p, ".tar.gz"):
		return "tar.gz"
	case strings.HasSuffix(p, ".tar"):
		return "tar"
	}
	return ""
}

// unsupported describes an archive type outside the supported set.
func unsupported(p string) error {
	return rpc.Fault("ARCHIVE_UNSUPPORTED_FORMAT", "Unsupported archive format", rpc.M{"path": p})
}

// validate checks all path operands before any files are touched.
func (o options) validate(compress bool) error {
	if o.Scope != "local" && o.Scope != "remote" {
		return rpc.Invalid("scope must be local or remote")
	}
	if !compress {
		if !sftpfs.ValidPath(o.ArchivePath) || !sftpfs.ValidPath(o.DestDir) {
			return rpc.Invalid("Expected absolute archivePath and destDir")
		}
		if format(o.ArchivePath) == "" {
			return unsupported(o.ArchivePath)
		}
		return nil
	}
	if o.Format != "zip" && o.Format != "tar.gz" {
		return unsupported(o.OutputName)
	}
	if !sftpfs.ValidPath(o.WorkingDir) || !filepath.IsLocal(o.OutputName) || path.Base(o.OutputName) != o.OutputName || o.OutputName == "." || len(o.Targets) == 0 {
		return rpc.Invalid("Invalid workingDir, targets or outputName")
	}
	for _, t := range o.Targets {
		if !filepath.IsLocal(t) || path.Clean(t) == "." || strings.ContainsRune(t, 0) || path.Clean(t) == o.OutputName {
			return rpc.Invalid("Expected relative input names distinct from outputName")
		}
	}
	return nil
}

// run executes a single fixed-operation command and separates exec rejection from exit status.
func run(ctx context.Context, s *sshpool.Session, cmd string) (string, error) {
	sh, e := s.SSH.NewSession()
	if e != nil {
		return "", rpc.Fault("REMOTE_EXEC_UNSUPPORTED", "Cannot open a shell session", rpc.M{"detail": e.Error()})
	}
	defer sh.Close()
	if s.ForwardAgent {
		if e := agent.RequestAgentForwarding(sh); e != nil {
			return "", e
		}
	}
	var out, diagnostic strings.Builder
	sh.Stdout = &out
	sh.Stderr = &diagnostic
	if e = sh.Start(cmd); e != nil {
		return "", rpc.Fault("REMOTE_EXEC_UNSUPPORTED", "Remote exec was rejected", rpc.M{"detail": e.Error()})
	}
	stop := context.AfterFunc(ctx, func() { sh.Close() })
	defer stop()
	e = sh.Wait()
	if ctx.Err() != nil {
		return "", ctx.Err()
	}
	msg := out.String() + diagnostic.String()
	if strings.Contains(strings.ToLower(msg), "sftp connections only") {
		return msg, rpc.Fault("REMOTE_EXEC_UNSUPPORTED", "Account only permits SFTP", rpc.M{"detail": msg})
	}
	return msg, e
}

// remote probes the tool then performs the requested operation through a pooled SSH session.
func remote(ctx context.Context, s *sshpool.Session, o options, compress bool) error {
	tool := "tar"
	if compress && o.Format == "zip" {
		tool = "zip"
	} else if !compress && format(o.ArchivePath) == "zip" {
		tool = "unzip"
	}
	output, e := run(ctx, s, "command -v "+tool)
	if e != nil {
		var exit *ssh.ExitError
		if !errors.As(e, &exit) {
			return e
		}
		suggest := "Install " + tool
		if tool == "zip" {
			suggest = "tar.gz"
		}
		if output == "" {
			output = e.Error()
		}
		return rpc.Fault("REMOTE_COMMAND_MISSING", "Missing remote command "+tool, rpc.M{"command": tool, "suggestion": suggest, "detail": output})
	}
	var cmd string
	if compress {
		suffix := ".tar.gz"
		if tool == "zip" {
			suffix = ".zip"
		}
		tmp := path.Join(o.WorkingDir, ".sftpui-"+rand.Text()+suffix)
		defer s.SFTP.Remove(tmp)
		args := make([]string, 0, len(o.Targets))
		for _, t := range o.Targets {
			args = append(args, Quote("./"+path.Clean(t)))
		}
		prefix := "tar -czf "
		if tool == "zip" {
			prefix = "zip -qry "
		}
		cmd = "cd " + Quote(o.WorkingDir) + " && " + prefix + Quote(tmp) + " " + strings.Join(args, " ")
		output, e = run(ctx, s, cmd)
		if e == nil {
			dest := path.Join(o.WorkingDir, o.OutputName)
			if _, ok := s.SFTP.HasExtension("posix-rename@openssh.com"); ok {
				return s.SFTP.PosixRename(tmp, dest)
			}
			return s.SFTP.Rename(tmp, dest)
		}
	} else {
		if e = s.SFTP.MkdirAll(o.DestDir); e != nil {
			return e
		}
		if tool == "unzip" {
			cmd = "unzip -oq " + Quote(o.ArchivePath) + " -d " + Quote(o.DestDir)
		} else {
			cmd = "tar -xf " + Quote(o.ArchivePath) + " -C " + Quote(o.DestDir)
		}
		output, e = run(ctx, s, cmd)
	}
	if e != nil {
		var exit *ssh.ExitError
		if errors.As(e, &exit) {
			return fmt.Errorf("%s: %w: %s", tool, e, strings.TrimSpace(output))
		}
	}
	return e
}

// Register installs local and remote archive operations with a common validation layer.
func Register(r *rpc.Router, pool *sshpool.Pool) {
	for _, method := range []string{"compress", "extract"} {
		rpc.Bind(r, "archive."+method, func(ctx context.Context, o options) (any, error) {
			compress := method == "compress"
			if e := o.validate(compress); e != nil {
				return nil, e
			}
			var e error
			if o.Scope == "remote" {
				s, err := pool.Get(o.ConnectionID)
				if err != nil {
					return nil, err
				}
				e = remote(ctx, s, o, compress)
			} else if compress {
				e = pack(ctx, o)
			} else {
				e = unpack(ctx, o)
			}
			if compress {
				p := path.Join(o.WorkingDir, o.OutputName)
				return rpc.M{"outputPath": p}, rpc.At(p, e)
			}
			return rpc.M{"destDir": o.DestDir}, rpc.At(o.ArchivePath, e)
		})
	}
}

// TarAvailable probes the same exec capability and restricted-account behavior as archive operations.
func TarAvailable(ctx context.Context, s *sshpool.Session) bool {
	out, err := run(ctx, s, "command -v tar")
	return err == nil && strings.TrimSpace(out) != ""
}
