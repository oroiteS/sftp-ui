package main

import (
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// enqueue submits transfers and returns the batch identifier.
func (p *peer) enqueue(conn, dir, policy string, items ...object) string {
	p.t.Helper()
	return p.call("transfer.enqueue", object{"connectionId": conn, "direction": dir, "items": items, "defaultConflictPolicy": policy})["batchId"].(string)
}

// terminal waits for an item to reach the requested terminal state.
func (p *peer) terminal(batch, want string) object {
	p.t.Helper()
	for {
		e := p.event("transfer.stateChanged", batch)
		switch e["state"] {
		case "failed", "completed", "skipped", "cancelled":
			if e["state"] != want {
				p.t.Fatalf("wanted %s, got %+v", want, e)
			}
			return e
		}
	}
}

// resolve answers the batch's next pending conflict.
func (p *peer) resolve(batch, action string, all bool) {
	p.t.Helper()
	e := p.event("transfer.conflict", batch)
	p.call("transfer.resolveConflict", object{"conflictId": e["conflictId"], "action": action, "applyToAll": all})
}

// TestTransferConflicts verifies bytes and names for all interactive decisions in both directions.
func TestTransferConflicts(t *testing.T) {
	f := server(t)
	p := client(t)
	conn := p.connect(f)
	for _, direction := range []string{"upload", "download"} {
		for _, action := range []string{"overwrite", "skip", "keep_both", "cancel"} {
			t.Run(direction+"_"+action, func(t *testing.T) {
				local := filepath.Join(t.TempDir(), "a.txt")
				remote := filepath.Join(f.root, direction+action+".txt")
				src, dst := local, remote
				if direction == "download" {
					src, dst = remote, local
				}
				writeFile(t, src, "new")
				writeFile(t, dst, "old")
				b := p.enqueue(conn, direction, "ask", object{"localPath": local, "remotePath": remote})
				p.resolve(b, action, false)
				want := "completed"
				if action == "skip" {
					want = "skipped"
				} else if action == "cancel" {
					want = "cancelled"
				}
				p.terminal(b, want)
				if action == "overwrite" {
					content(t, dst, "new")
				} else {
					content(t, dst, "old")
				}
				if action == "keep_both" {
					content(t, strings.TrimSuffix(dst, ".txt")+" (1).txt", "new")
				}
			})
		}
	}
}

// TestBatchPolicyAndPreview verifies apply-to-all isolation and cache replacement.
func TestBatchPolicyAndPreview(t *testing.T) {
	f := server(t)
	p := client(t)
	conn := p.connect(f)
	data := t.TempDir()
	items := []object{}
	for _, name := range []string{"one", "two", "three"} {
		l, r := filepath.Join(data, name), filepath.Join(f.root, name)
		writeFile(t, l, "new")
		writeFile(t, r, "old")
		items = append(items, object{"localPath": l, "remotePath": r})
	}
	b := p.enqueue(conn, "upload", "ask", items...)
	p.resolve(b, "overwrite", true)
	for range items {
		p.terminal(b, "completed")
	}
	for _, i := range items {
		content(t, i["remotePath"].(string), "new")
	}
	b = p.enqueue(conn, "upload", "ask", items[0])
	p.resolve(b, "skip", false)
	p.terminal(b, "skipped")
	cache := t.TempDir()
	writeFile(t, filepath.Join(cache, "two"), "stale")
	r := p.call("transfer.downloadPreview", object{"connectionId": conn, "remotePath": items[1]["remotePath"], "cacheDir": cache})
	if r["size"] != float64(3) {
		t.Fatal(r)
	}
	content(t, r["localPath"].(string), "new")
}

// TestRecursiveTransfer copies a tree with a cyclic symlink in both directions.
func TestRecursiveTransfer(t *testing.T) {
	f := server(t)
	p := client(t)
	conn := p.connect(f)
	dir := t.TempDir()
	remote := filepath.Join(f.root, "tree")
	writeFile(t, filepath.Join(dir, "sub/data"), "value")
	must(t, os.Symlink("..", filepath.Join(dir, "sub/cycle")))
	b := p.enqueue(conn, "upload", "ask", object{"localPath": dir, "remotePath": remote, "isDir": true})
	p.terminal(b, "completed")
	dest := filepath.Join(t.TempDir(), "copy")
	b = p.enqueue(conn, "download", "ask", object{"localPath": dest, "remotePath": remote, "isDir": true})
	p.terminal(b, "completed")
	content(t, filepath.Join(dest, "sub/data"), "value")
	link, e := os.Readlink(filepath.Join(dest, "sub/cycle"))
	if e != nil || link != ".." {
		t.Fatal(link, e)
	}
}

// TestRateControlAndRetry changes bandwidth mid-copy and checks pause, cancel, atomicity and retry.
func TestRateControlAndRetry(t *testing.T) {
	f := server(t)
	p := client(t)
	conn := p.connect(f)
	l := filepath.Join(t.TempDir(), "big")
	r := filepath.Join(f.root, "big")
	data := strings.Repeat("q", 128*1024)
	writeFile(t, l, data)
	writeFile(t, r, "original")
	p.call("transfer.setRateLimit", object{"uploadBytesPerSec": 8192, "downloadBytesPerSec": 0})
	start := time.Now()
	b := p.enqueue(conn, "upload", "overwrite", object{"localPath": l, "remotePath": r})
	ev := p.event("transfer.progress", b)
	if time.Since(start) < 140*time.Millisecond || ev["transferredBytes"].(float64) > 8192 {
		t.Fatal(ev)
	}
	ctrl := func(action string) { p.call("transfer.control", object{"batchId": b, "action": action}) }
	ctrl("pause")
	content(t, r, "original")
	ctrl("resume")
	ctrl("cancel")
	p.terminal(b, "cancelled")
	content(t, r, "original")
	ctrl("retry")
	p.event("transfer.progress", b)
	fast := time.Now()
	p.call("transfer.setRateLimit", object{"uploadBytesPerSec": 0, "downloadBytesPerSec": 0})
	p.terminal(b, "completed")
	if time.Since(fast) > 2*time.Second {
		t.Fatal("rate change failed to wake writer")
	}
	content(t, r, data)
}

// TestDirectoryWorkers verifies four active sibling files, cancellation cleanup and a complete retry in each direction.
func TestDirectoryWorkers(t *testing.T) {
	for _, direction := range []string{"upload", "download"} {
		t.Run(direction, func(t *testing.T) {
			f := server(t)
			p := client(t)
			id := p.connect(f)
			local := filepath.Join(t.TempDir(), "tree")
			remote := filepath.Join(f.root, "tree")
			src, dst := local, remote
			if direction == "download" {
				src, dst = remote, local
			}
			data := strings.Repeat("x", 64*1024)
			for i := range 8 {
				writeFile(t, filepath.Join(src, fmt.Sprint(i), "data"), data)
			}
			rates := object{"uploadBytesPerSec": 1, "downloadBytesPerSec": 1}
			p.call("transfer.setRateLimit", rates)
			batch := p.enqueue(id, direction, "overwrite", object{"localPath": local, "remotePath": remote, "isDir": true})
			staging := func() int {
				n := 0
				_ = filepath.WalkDir(dst, func(path string, d fs.DirEntry, err error) error {
					if err == nil && strings.HasPrefix(d.Name(), ".sftpui-") {
						n++
					}
					return nil
				})
				return n
			}
			deadline := time.Now().Add(4 * time.Second)
			n := staging()
			for n < 4 && time.Now().Before(deadline) {
				time.Sleep(5 * time.Millisecond)
				n = staging()
			}
			if n != 4 {
				t.Fatalf("expected four active files, found %d", n)
			}
			p.call("transfer.control", object{"batchId": batch, "action": "pause"})
			p.call("transfer.control", object{"batchId": batch, "action": "cancel"})
			p.terminal(batch, "cancelled")
			if n := staging(); n != 0 {
				t.Fatalf("cancel left %d staging files", n)
			}
			p.call("transfer.setRateLimit", object{"uploadBytesPerSec": 0, "downloadBytesPerSec": 0})
			p.call("transfer.control", object{"batchId": batch, "action": "retry"})
			done := p.terminal(batch, "completed")
			if done["transferredBytes"] != float64(8*len(data)) || done["totalBytes"] != done["transferredBytes"] {
				t.Fatal(done)
			}
			for i := range 8 {
				content(t, filepath.Join(dst, fmt.Sprint(i), "data"), data)
			}
		})
	}
}

// TestDirectoryConflictPolicy checks that parallel siblings honor the same batch decision and aggregate byte count.
func TestDirectoryConflictPolicy(t *testing.T) {
	f := server(t)
	p := client(t)
	id := p.connect(f)
	local := t.TempDir()
	remote := filepath.Join(f.root, "tree")
	for i := range 12 {
		name := fmt.Sprint(i)
		writeFile(t, filepath.Join(local, name), "new")
		writeFile(t, filepath.Join(remote, name), "old")
	}
	batch := p.enqueue(id, "upload", "ask", object{"localPath": local, "remotePath": remote, "isDir": true})
	p.resolve(batch, "overwrite", false)
	p.resolve(batch, "keep_both", true)
	result := p.terminal(batch, "completed")
	if result["transferredBytes"] != float64(36) || result["totalBytes"] != float64(36) {
		t.Fatal(result)
	}
	for i := range 12 {
		name := filepath.Join(remote, fmt.Sprint(i))
		content(t, name, "old")
		content(t, name+" (1)", "new")
	}
}
