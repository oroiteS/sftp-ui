package diff

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// TestDirectoryReadSet rejects any read below a one-sided, ignored, mismatched or symlink entry.
func TestDirectoryReadSet(t *testing.T) {
	s := scan{ignorePatterns: []string{"ignore"}, roots: [2]string{t.TempDir(), t.TempDir()}, tolerance: 2, emit: func(string, any) {}}
	var mu sync.Mutex
	var reads [2]map[string]int
	for side, root := range s.roots {
		reads[side] = map[string]int{}
		unique := []string{"private", ".venv"}[side]
		for _, dir := range []string{"shared", "ignore/deep", unique + "/deep"} {
			if err := os.MkdirAll(filepath.Join(root, dir), 0755); err != nil {
				t.Fatal(err)
			}
		}
		if err := os.Symlink("..", filepath.Join(root, "shared", "cycle")); err != nil {
			t.Fatal(err)
		}
		var err error
		if side == 0 {
			err = os.MkdirAll(filepath.Join(root, "conflict", "deep"), 0755)
		} else {
			err = os.WriteFile(filepath.Join(root, "conflict"), nil, 0600)
		}
		if err != nil {
			t.Fatal(err)
		}
		s.readers[side] = func(ctx context.Context, dir string, visit func(fs.DirEntry) error) error {
			relative, err := filepath.Rel(root, dir)
			if err != nil {
				return err
			}
			if relative != "." && relative != "shared" {
				return fmt.Errorf("unexpected directory read: %s", dir)
			}
			mu.Lock()
			reads[side][relative]++
			mu.Unlock()
			return localEntries(ctx, dir, visit)
		}
	}
	result, err := s.compare(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	for _, side := range reads {
		if side["."] != 1 || side["shared"] != 1 {
			t.Fatalf("directory reads: %v", reads)
		}
	}
	if result.summary["totalCount"] != 5 || result.summary["sizeMismatchCount"] != 1 {
		t.Fatal(result)
	}
}

// TestCancelActiveWorkers waits until all eight directory pairs are reading, then checks that every reader exits.
func TestCancelActiveWorkers(t *testing.T) {
	root := t.TempDir()
	for i := range 24 {
		if err := os.Mkdir(filepath.Join(root, fmt.Sprint(i)), 0755); err != nil {
			t.Fatal(err)
		}
	}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	started := make(chan struct{}, 48)
	var active atomic.Int32
	read := func(ctx context.Context, dir string, visit func(fs.DirEntry) error) error {
		if dir == root {
			return localEntries(ctx, dir, visit)
		}
		active.Add(1)
		defer active.Add(-1)
		started <- struct{}{}
		<-ctx.Done()
		return ctx.Err()
	}
	s := scan{roots: [2]string{root, root}, readers: [2]readDir{read, read}, emit: func(string, any) {}}
	done := make(chan error, 1)
	go func() { _, err := s.compare(ctx); done <- err }()
	timeout := time.NewTimer(3 * time.Second)
	defer timeout.Stop()
	for range 16 {
		select {
		case <-started:
		case <-timeout.C:
			t.Fatal("shared directory reads did not run concurrently")
		}
	}
	cancel()
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) || active.Load() != 0 {
			t.Fatalf("scan returned %v with %d reads still active", err, active.Load())
		}
	case <-timeout.C:
		t.Fatal("cancelled scan did not join its workers")
	}
}
