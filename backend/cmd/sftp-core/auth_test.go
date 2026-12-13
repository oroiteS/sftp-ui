package main

import (
	"encoding/pem"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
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

// TestProxyCommand connects through a ProxyCommand tunnel rather than dialing the unreachable target directly.
func TestProxyCommand(t *testing.T) {
	f := server(t)
	p := client(t)
	keyPath := filepath.Join(t.TempDir(), "id_proxy")
	block, e := ssh.MarshalPrivateKey(f.clientKey, "test")
	must(t, e)
	must(t, os.WriteFile(keyPath, pem.EncodeToMemory(block), 0600))

	base := filepath.Join(os.Getenv("HOME"), ".ssh")
	must(t, os.MkdirAll(base, 0700))
	// Point HostName to TEST-NET-3 (unreachable directly) while dynamic Match+Include ProxyCommand forwards to the local SSH fixture.
	managed := fmt.Sprintf(
		"Match host 203.0.113.10 exec \"true\"\n ProxyCommand /usr/bin/nc 127.0.0.1 %d\n",
		f.port,
	)
	must(t, os.WriteFile(filepath.Join(base, "managed.conf"), []byte(managed), 0600))
	cfg := fmt.Sprintf(
		"Host proxied-lab\n HostName 203.0.113.10\n Port 11117\n User tester\n IdentityFile %s\n\nMatch all\n Include %s\n",
		keyPath, filepath.Join(base, "managed.conf"),
	)
	must(t, os.WriteFile(filepath.Join(base, "config"), []byte(cfg), 0600))

	r := p.call("ssh.connect", object{
		"hostKey":          "config:proxied-lab",
		"alias":            "proxied-lab",
		"authType":         "key",
		"trustUnknownHost": true,
	})
	if r["homeDir"] != f.root || r["resolvedHost"] != "203.0.113.10" || r["resolvedPort"] != float64(11117) || f.accepted.Load() != 1 {
		t.Fatal(r)
	}
	connID := r["connectionId"]
	if p.call("ssh.status", object{"connectionId": connID})["connected"] != true {
		t.Fatal("proxied connection inactive")
	}
	p.call("ssh.disconnect", object{"connectionId": connID})

	// Also verify hostName-only connection (without sshConfigAlias) picks up Match host ProxyCommand.
	rDirect := p.call("ssh.connect", object{
		"hostKey":          "saved:ip-only-lab",
		"hostName":         "203.0.113.10",
		"port":             11117,
		"user":             "tester",
		"authType":         "key",
		"keyPath":          keyPath,
		"forceNew":         true,
		"trustUnknownHost": true,
	})
	if rDirect["homeDir"] != f.root || f.accepted.Load() != 2 {
		t.Fatal(rDirect)
	}
	p.call("ssh.disconnect", object{"connectionId": rDirect["connectionId"]})

	// Failing ProxyCommand should surface stderr details in the returned error.
	res := p.response(p.send("ssh.connect", object{
		"hostKey":          "saved:broken-proxy",
		"hostName":         "203.0.113.10",
		"port":             11117,
		"user":             "tester",
		"authType":         "key",
		"keyPath":          keyPath,
		"proxyCommand":     "echo 'socks5 upstream refused' >&2; exit 1",
		"trustUnknownHost": true,
	}))
	if res.Error == nil || !strings.Contains(res.Error.Message, "socks5 upstream refused") {
		t.Fatalf("expected stderr detail in ProxyCommand error, got: %+v", res.Error)
	}
}
