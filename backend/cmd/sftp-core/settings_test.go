package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// TestIdlePool verifies idle reuse, expiry, live reconfiguration, and detached handle rejection.
func TestIdlePool(t *testing.T) {
	f := server(t)
	p := client(t)
	for _, n := range []int{-1, 3601} {
		errorKey(t, p.response(p.send("ssh.setPoolOptions", object{"keepAliveIdleSec": n})), -32602, "ERR_INVALID_PARAMS")
	}
	set := func(n int) {
		r := p.call("ssh.setPoolOptions", object{"keepAliveIdleSec": n})
		if r["keepAliveIdleSec"] != float64(n) {
			t.Fatal(r)
		}
	}
	set(1)
	id := p.connect(f)
	h := object{"connectionId": id}
	drop := func() {
		r := p.call("ssh.disconnect", h)
		if r["remainingRefs"] != float64(0) || r["disconnected"] != true {
			t.Fatal(r)
		}
	}
	drop()
	errorKey(t, p.response(p.send("ssh.disconnect", h)), -32004, "ERR_CONNECTION_NOT_FOUND")
	reused := p.call("ssh.connect", f.options())
	if reused["reused"] != true || reused["connectionId"] != id || f.accepted.Load() != 1 {
		t.Fatal(reused)
	}
	drop()
	p.receive(func(e frame) bool {
		return e.Method == "connection.stateChanged" && e.Params["reason"] == "idle timeout" && e.Params["connectionId"] == id
	})
	next := p.call("ssh.connect", f.options())
	if next["reused"] != false || next["connectionId"] == id || f.accepted.Load() != 2 {
		t.Fatal(next)
	}
	set(300)
	h["connectionId"] = next["connectionId"]
	drop()
	set(0)
	if r := p.call("ssh.connect", f.options()); r["reused"] != false {
		t.Fatal(r)
	}
}

// folderOptions constructs the complete settings object sent by the frontend.
func folderOptions() object {
	return object{"maxConcurrentFiles": 3, "skipUnchanged": true, "mtimeToleranceSec": 2, "compressFolderUpload": true, "archiveFolderDownload": true}
}

// TestSkipUnchanged checks both tolerance boundaries without an interactive conflict.
func TestSkipUnchanged(t *testing.T) {
	f := server(t)
	p := client(t)
	id := p.connect(f)
	cfg := folderOptions()
	for _, bad := range []struct {
		k string
		n int
	}{{"maxConcurrentFiles", 0}, {"maxConcurrentFiles", 13}, {"mtimeToleranceSec", -1}, {"mtimeToleranceSec", 61}} {
		invalid := folderOptions()
		invalid[bad.k] = bad.n
		errorKey(t, p.response(p.send("transfer.setOptions", invalid)), -32602, "ERR_INVALID_PARAMS")
	}
	if r := p.call("transfer.setOptions", cfg); r["maxConcurrentFiles"] != float64(3) || r["mtimeToleranceSec"] != float64(2) || r["skipUnchanged"] != true {
		t.Fatal(r)
	}
	local := filepath.Join(t.TempDir(), "item")
	remote := filepath.Join(f.root, "item")
	writeFile(t, local, "new")
	writeFile(t, remote, "old")
	now := time.Now().Truncate(time.Second)
	must(t, os.Chtimes(local, now, now))
	must(t, os.Chtimes(remote, now.Add(2*time.Second), now.Add(2*time.Second)))
	item := object{"localPath": local, "remotePath": remote}
	for _, dir := range []string{"upload", "download"} {
		b := p.enqueue(id, dir, "ask", item)
		p.terminal(b, "skipped")
	}
	content(t, remote, "old")
	cfg["mtimeToleranceSec"] = 1
	p.call("transfer.setOptions", cfg)
	b := p.enqueue(id, "upload", "ask", item)
	p.resolve(b, "overwrite", false)
	p.terminal(b, "completed")
	content(t, remote, "new")
}

// TestFolderTransport verifies tar execution and both SFTP fallback conditions over a real SSH channel.
func TestFolderTransport(t *testing.T) {
	for _, mode := range []string{"tar", "missing", "restricted", "merge"} {
		t.Run(mode, func(t *testing.T) {
			f := server(t)
			p := client(t)
			id := p.connect(f)
			p.call("transfer.setOptions", folderOptions())
			f.missing.Store(mode == "missing")
			f.deny.Store(mode == "restricted")
			src := t.TempDir()
			remote := filepath.Join(f.root, "tree ' $")
			dest := filepath.Join(t.TempDir(), "copy")
			writeFile(t, filepath.Join(src, "sub", "file"), "payload")
			if mode == "merge" {
				writeFile(t, filepath.Join(remote, "kept"), "remote")
				writeFile(t, filepath.Join(dest, "kept"), "local")
			}
			enqueueDir := func(direction, local string) {
				b := p.enqueue(id, direction, "overwrite", object{"localPath": local, "remotePath": remote, "isDir": true})
				p.terminal(b, "completed")
			}
			enqueueDir("upload", src)
			content(t, filepath.Join(remote, "sub/file"), "payload")
			enqueueDir("download", dest)
			content(t, filepath.Join(dest, "sub/file"), "payload")
			want := int32(0)
			if mode == "tar" {
				want = 2
			}
			if n := f.folderCommands.Load(); n != want {
				t.Fatalf("tar executions %d, want %d", n, want)
			}
			if mode == "merge" {
				content(t, filepath.Join(remote, "kept"), "remote")
			}
		})
	}
}

// TestDiagnostics verifies dated log rotation, error keys, tail reads, and selective deletion.
func TestDiagnostics(t *testing.T) {
	f := server(t)
	p := client(t)
	r := p.call("system.setDiagnostics", object{"enabled": true, "logDir": ""})
	dir := r["logDir"].(string)
	if dir != filepath.Join(os.Getenv("HOME"), "Library/Logs/SFTPUI") {
		t.Fatal(dir)
	}
	p.call("ssh.setPoolOptions", object{"keepAliveIdleSec": 0})
	opts := f.options()
	opts["password"] = "unique-failed-test-password"
	opts["passphrase"] = "unique-key-passphrase"
	errorKey(t, p.response(p.send("ssh.connect", opts)), -32001, "ERR_AUTH_FAILED")
	id := p.connect(f)
	p.call("ssh.disconnect", object{"connectionId": id})
	writeFile(t, filepath.Join(dir, "2000-01-01.log"), "old\n")
	writeFile(t, filepath.Join(dir, "note.txt"), "keep")
	files := p.call("system.listLogs", object{"logDir": dir})["files"].([]any)
	if len(files) != 2 || files[1].(object)["date"] != "2000-01-01" {
		t.Fatal(files)
	}
	row := files[0].(object)
	result := p.call("system.readLog", object{"path": row["path"]})
	text := result["content"].(string)
	if strings.Contains(text, opts["password"].(string)) || strings.Contains(text, opts["passphrase"].(string)) || strings.Contains(text, f.password) || !strings.Contains(text, "ERR_AUTH_FAILED") || !strings.Contains(text, "ssh.disconnect") || result["truncated"] != false {
		t.Fatal("unexpected diagnostics content")
	}
	if row["size"] != float64(len(text)) || row["entryCount"] != float64(strings.Count(text, "\n")) {
		t.Fatal(row)
	}
	tail := p.call("system.readLog", object{"path": row["path"], "maxBytes": 4})
	if tail["truncated"] != true || tail["content"] != text[len(text)-4:] {
		t.Fatal(tail)
	}
	p.call("system.setDiagnostics", object{"enabled": false, "logDir": dir})
	if r := p.call("system.clearLogs", object{"logDir": dir}); r["removedCount"] != float64(2) {
		t.Fatal(r)
	}
	p.connect(f)
	if len(p.call("system.listLogs", object{"logDir": dir})["files"].([]any)) != 0 {
		t.Fatal("logged while disabled")
	}
	content(t, filepath.Join(dir, "note.txt"), "keep")
}
