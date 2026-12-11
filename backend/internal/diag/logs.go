package diag

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"

	"sftp-ui/backend/internal/rpc"
)

type Logger struct {
	mu      sync.Mutex
	enabled bool
	dir     string
}
type directory struct{ LogDir string }
type fileSummary struct {
	Date       string `json:"date"`
	Path       string `json:"path"`
	Size       int64  `json:"size"`
	EntryCount int    `json:"entryCount"`
}

// logDir resolves the default directory and accepts an explicit absolute location.
func logDir(dir string) (string, error) {
	if dir == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return "", err
		}
		return filepath.Join(home, "Library", "Logs", "SFTPUI"), nil
	}
	if !filepath.IsAbs(dir) {
		return "", rpc.Invalid("logDir must be absolute")
	}
	return filepath.Clean(dir), nil
}

// openLog prevents symlink traversal or reads from special files in the log directory.
func openLog(path string, flags int) (*os.File, error) {
	f, err := os.OpenFile(path, flags|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0600)
	if err != nil {
		return nil, err
	}
	info, err := f.Stat()
	if err == nil && (!info.Mode().IsRegular() || info.Sys().(*syscall.Stat_t).Nlink != 1) {
		err = rpc.Invalid("Expected a regular log file")
	}
	if err != nil {
		f.Close()
		return nil, err
	}
	return f, nil
}

// Record writes only fixed event names, backend-generated IDs and protocol error keys.
// Callers never pass raw SSH errors, credentials, command output or request payloads.
func (l *Logger) Record(event, id, code string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if !l.enabled {
		return
	}
	now := time.Now()
	f, err := openLog(filepath.Join(l.dir, now.Format(time.DateOnly)+".log"), os.O_CREATE|os.O_WRONLY|os.O_APPEND)
	if err != nil {
		return
	}
	defer f.Close()
	fmt.Fprintf(f, "%s %s %s %s\n", now.Format(time.RFC3339), event, id, code)
}

// Register installs diagnostics settings and log management methods.
func (l *Logger) Register(r *rpc.Router) {
	rpc.Bind(r, "system.setDiagnostics", func(ctx context.Context, p struct {
		Enabled *bool
		LogDir  string
	}) (any, error) {
		if p.Enabled == nil {
			return nil, rpc.Invalid("enabled is required")
		}
		dir, err := logDir(p.LogDir)
		if err != nil {
			return nil, err
		}
		l.mu.Lock()
		defer l.mu.Unlock()
		if *p.Enabled {
			if err = os.MkdirAll(dir, 0700); err != nil {
				return nil, rpc.At(dir, err)
			}
		}
		l.enabled, l.dir = *p.Enabled, dir
		return rpc.M{"enabled": l.enabled, "logDir": dir}, nil
	})
	rpc.Bind(r, "system.listLogs", l.list)
	rpc.Bind(r, "system.readLog", l.read)
	rpc.Bind(r, "system.clearLogs", l.clear)
}

// list summarizes dated log files from newest to oldest.
func (l *Logger) list(ctx context.Context, p directory) (any, error) {
	dir, err := logDir(p.LogDir)
	if err != nil {
		return nil, err
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	entries, err := os.ReadDir(dir)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, rpc.At(dir, err)
	}
	files := []fileSummary{}
	for _, entry := range slices.Backward(entries) {
		date, ok := strings.CutSuffix(entry.Name(), ".log")
		if !ok || !entry.Type().IsRegular() {
			continue
		}
		if _, err := time.Parse(time.DateOnly, date); err != nil {
			continue
		}
		path := filepath.Join(dir, entry.Name())
		f, err := openLog(path, os.O_RDONLY)
		if err != nil {
			return nil, rpc.At(path, err)
		}
		row := fileSummary{Date: date, Path: path}
		br := bufio.NewReader(f)
		pendingLine := false
		for {
			line, e := br.ReadSlice('\n')
			row.Size += int64(len(line))
			if len(line) > 0 {
				pendingLine = true
			}
			if e == nil || e == io.EOF && pendingLine {
				row.EntryCount++
				pendingLine = false
			}
			if ctx.Err() != nil {
				f.Close()
				return nil, ctx.Err()
			}
			if e == io.EOF {
				break
			}
			if e != nil && e != bufio.ErrBufferFull {
				f.Close()
				return nil, e
			}
		}
		f.Close()
		files = append(files, row)
	}
	return rpc.M{"logDir": dir, "files": files}, nil
}

// read returns a UTF-8 tail without allocating memory for the skipped prefix.
func (l *Logger) read(ctx context.Context, p struct {
	Path     string
	MaxBytes *int64
}) (any, error) {
	if !filepath.IsAbs(p.Path) || filepath.Ext(p.Path) != ".log" {
		return nil, rpc.Invalid("Expected an absolute .log path")
	}
	n := int64(65536)
	if p.MaxBytes != nil {
		n = *p.MaxBytes
	}
	if n < 0 {
		return nil, rpc.Invalid("maxBytes must be nonnegative")
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	f, err := openLog(p.Path, os.O_RDONLY)
	if err != nil {
		return nil, rpc.At(p.Path, err)
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, err
	}
	start := max(0, info.Size()-n)
	data, err := io.ReadAll(io.NewSectionReader(f, start, info.Size()-start))
	if err != nil {
		return nil, err
	}
	if start > 0 {
		for len(data) > 0 && !utf8.RuneStart(data[0]) {
			data = data[1:]
		}
	}
	return rpc.M{"path": p.Path, "content": string(data), "truncated": start > 0}, nil
}

// clear removes regular log files directly inside the selected directory.
func (l *Logger) clear(ctx context.Context, p directory) (any, error) {
	dir, err := logDir(p.LogDir)
	if err != nil {
		return nil, err
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	entries, err := os.ReadDir(dir)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, rpc.At(dir, err)
	}
	count := 0
	for _, entry := range entries {
		if !entry.Type().IsRegular() || filepath.Ext(entry.Name()) != ".log" {
			continue
		}
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if err := os.Remove(filepath.Join(dir, entry.Name())); err != nil {
			return nil, err
		}
		count++
	}
	return rpc.M{"removedCount": count}, nil
}
