package main

import (
	"encoding/pem"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"testing"

	"golang.org/x/crypto/ssh"
	"golang.org/x/crypto/ssh/agent"
)

// TestKeyAndAgentAuth verifies encrypted key, agent and auto credentials with a real SSH handshake.
func TestKeyAndAgentAuth(t *testing.T) {
	f := server(t)
	p := client(t)
	keyPath := filepath.Join(t.TempDir(), "identity")
	block, e := ssh.MarshalPrivateKeyWithPassphrase(f.clientKey, "test", []byte("temporary"))
	must(t, e)
	must(t, os.WriteFile(keyPath, pem.EncodeToMemory(block), 0600))
	opts := f.options()
	opts["authType"] = "key"
	opts["keyPath"] = keyPath
	opts["passphrase"] = "incorrect"
	errorKey(t, p.response(p.send("ssh.connect", opts)), -32001, "ERR_AUTH_FAILED")
	opts["passphrase"] = "temporary"
	p.call("ssh.connect", opts)
	sock := filepath.Join(os.Getenv("HOME"), "a")
	listener, e := net.Listen("unix", sock)
	must(t, e)
	t.Cleanup(func() { listener.Close() })
	ring := agent.NewKeyring()
	must(t, ring.Add(agent.AddedKey{PrivateKey: f.clientKey}))
	go func() {
		for {
			conn, e := listener.Accept()
			if e != nil {
				return
			}
			go func() { defer conn.Close(); agent.ServeAgent(ring, conn) }()
		}
	}()
	t.Setenv("SSH_AUTH_SOCK", sock)
	opts = f.options()
	opts["password"] = "invalid"
	for _, mode := range []string{"agent", "auto"} {
		opts["authType"] = mode
		p.call("ssh.connect", opts)
	}
}

// TestProxyJump traverses two distinct SSH bastions with separate per-hop key files.
func TestProxyJump(t *testing.T) {
	first, second, target := server(t), server(t), server(t)
	first.forwardPort.Store(int32(second.port))
	second.forwardPort.Store(int32(target.port))
	p := client(t)
	t.Setenv("PATH", t.TempDir())
	base := filepath.Join(os.Getenv("HOME"), ".ssh")
	var config string
	for i, f := range []*fixture{first, second} {
		name := fmt.Sprintf("jump%d", i)
		block, e := ssh.MarshalPrivateKey(f.clientKey, "test")
		must(t, e)
		writeFile(t, filepath.Join(base, name), string(pem.EncodeToMemory(block)))
		config += fmt.Sprintf("Host %s\n HostName 127.0.0.1\n Port %d\n IdentityFile ~/.ssh/%s\n", name, f.port, name)
	}
	writeFile(t, filepath.Join(base, "config"), config)
	opts := target.options()
	opts["proxyJump"] = "jump0,jump1"
	r := p.call("ssh.connect", opts)
	if r["homeDir"] != target.root || first.accepted.Load() != 1 || second.accepted.Load() != 1 {
		t.Fatal(r)
	}
}
