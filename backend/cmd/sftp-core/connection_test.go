package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"golang.org/x/crypto/ssh"
	"golang.org/x/crypto/ssh/knownhosts"
)

// TestPoolAndTrust verifies host decisions, saved trust, parallel reuse and reference release.
func TestPoolAndTrust(t *testing.T) {
	f := server(t)
	p := client(t)
	opts := f.options()
	opts["trustUnknownHost"] = false
	id := p.send("ssh.connect", opts)
	prompt := p.event("ssh.hostKeyPrompt", "")
	p.call("ssh.respondHostKey", object{"promptId": prompt["promptId"], "accept": false})
	errorKey(t, p.response(id), -32003, "ERR_HOST_KEY_REJECTED")
	id = p.send("ssh.connect", opts)
	prompt = p.event("ssh.hostKeyPrompt", "")
	p.call("system.cancel", object{"requestId": id})
	errorKey(t, p.response(id), -32020, "ERR_CANCELLED")
	id = p.send("ssh.connect", opts)
	parallel := p.send("ssh.connect", opts)
	prompt = p.event("ssh.hostKeyPrompt", "")
	p.call("ssh.respondHostKey", object{"promptId": prompt["promptId"], "accept": true, "saveToKnownHosts": true})
	a, b := p.response(id), p.response(parallel)
	if a.Error != nil || b.Error != nil || a.Result["connectionId"] != b.Result["connectionId"] || a.Result["reused"] == b.Result["reused"] || f.accepted.Load() != 1 {
		t.Fatal(a, b)
	}
	conn := object{"connectionId": a.Result["connectionId"]}
	if p.call("ssh.status", conn)["connected"] != true {
		t.Fatal("connection inactive")
	}
	if p.call("ssh.disconnect", conn)["remainingRefs"] != float64(1) {
		t.Fatal("wrong reference count")
	}
	opts["forceNew"] = true
	c := p.call("ssh.connect", opts)
	if c["connectionId"] == conn["connectionId"] || c["reused"] != false {
		t.Fatal(c)
	}
	p.call("ssh.disconnect", object{"connectionId": c["connectionId"]})
	p.call("ssh.disconnect", conn)
	errorKey(t, p.response(p.send("ssh.status", conn)), -32004, "ERR_CONNECTION_NOT_FOUND")
	_, key, e := ed25519.GenerateKey(rand.Reader)
	must(t, e)
	signer, e := ssh.NewSignerFromKey(key)
	must(t, e)
	writeFile(t, filepath.Join(os.Getenv("HOME"), ".ssh/known_hosts"), knownhosts.Line([]string{fmt.Sprintf("127.0.0.1:%d", f.port)}, signer.PublicKey())+"\n")
	opts["trustUnknownHost"] = true
	errorKey(t, p.response(p.send("ssh.connect", opts)), -32002, "ERR_HOST_KEY_MISMATCH")
}

// TestRemoteCRUD verifies the full SFTP file lifecycle and link-aware metadata.
func TestRemoteCRUD(t *testing.T) {
	f := server(t)
	p := client(t)
	id := p.connect(f)
	dir := filepath.Join(f.root, "data")
	args := func(path string) object { return object{"connectionId": id, "path": path} }
	p.call("sftp.mkdir", args(dir))
	a := filepath.Join(dir, ".notes")
	b := filepath.Join(dir, "notes")
	p.call("sftp.createFile", args(a))
	errorKey(t, p.response(p.send("sftp.createFile", args(a))), -32008, "ERR_ALREADY_EXISTS")
	if list := p.call("sftp.list", args(dir)); len(list["entries"].([]any)) != 0 {
		t.Fatal(list)
	}
	p.call("sftp.rename", object{"connectionId": id, "oldPath": a, "newPath": b})
	chmod := args(b)
	chmod["mode"] = 0751
	p.call("sftp.chmod", chmod)
	stat := p.call("sftp.stat", args(b))["entry"].(object)
	if stat["mode"] != float64(0751) || stat["modeString"] != "-rwxr-x--x" || stat["name"] != "notes" {
		t.Fatal(stat)
	}
	link := filepath.Join(dir, "parent")
	must(t, os.Symlink(f.root, link))
	entry := p.call("sftp.stat", args(link))["entry"].(object)
	if entry["isDir"] != true || entry["isSymlink"] != true || entry["linkTarget"] != f.root {
		t.Fatal(entry)
	}
	if p.call("sftp.delete", object{"connectionId": id, "paths": []string{dir}, "recursive": true})["deletedCount"] != float64(1) {
		t.Fatal("delete count")
	}
	errorKey(t, p.response(p.send("sftp.stat", args(b))), -32007, "ERR_NOT_FOUND")
	if _, e := os.Stat(f.root); e != nil {
		t.Fatal(e)
	}
}
