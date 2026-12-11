package main

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

// TestCancelDiff cancels after the first progress notification and then reuses the same SSH connection.
func TestCancelDiff(t *testing.T) {
	f := server(t)
	p := client(t)
	conn := p.connect(f)
	local := t.TempDir()
	for i := range 250 {
		must(t, os.Mkdir(filepath.Join(local, fmt.Sprint(i)), 0755))
		must(t, os.Mkdir(filepath.Join(f.root, fmt.Sprint(i)), 0755))
	}
	id := p.send("diff.compare", object{"connectionId": conn, "localDir": local, "remoteDir": f.root})
	p.event("diff.progress", "")
	r := p.call("system.cancel", object{"requestId": id})
	if r["cancelled"] != true {
		t.Fatal(r)
	}
	err := p.response(id)
	errorKey(t, err, -32020, "ERR_CANCELLED")
	if err.Error.Data["requestId"] != id {
		t.Fatal(err)
	}
	p.call("ssh.status", object{"connectionId": conn})
}

// TestConcurrentKeepBoth ensures competing uploads preserve all copies without duplicate names.
func TestConcurrentKeepBoth(t *testing.T) {
	f := server(t)
	p := client(t)
	conn := p.connect(f)
	remote := filepath.Join(f.root, "doc.txt")
	local := filepath.Join(t.TempDir(), "doc.txt")
	writeFile(t, remote, "original")
	writeFile(t, local, "copy")
	item := object{"remotePath": remote, "localPath": local}
	batch := p.enqueue(conn, "upload", "keep_both", item, item, item)
	for range 3 {
		p.terminal(batch, "completed")
	}
	content(t, remote, "original")
	for n := 1; n <= 3; n++ {
		content(t, filepath.Join(f.root, fmt.Sprintf("doc (%d).txt", n)), "copy")
	}
}
