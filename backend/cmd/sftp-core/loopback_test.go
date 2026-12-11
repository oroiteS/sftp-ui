package main

import (
	"bufio"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/pkg/sftp"
	"golang.org/x/crypto/ssh"

	"sftp-ui/backend/internal/rpc"
)

type fixture struct {
	port           int
	password, root string
	accepted       atomic.Int32
	deny           atomic.Bool
	missing        atomic.Bool
	folderCommands atomic.Int32
	forwardPort    atomic.Int32
	clientKey      ed25519.PrivateKey
}
type object = map[string]any

// server starts an isolated password-authenticated loopback SSH/SFTP service.
func server(t *testing.T, replyDelay ...time.Duration) *fixture {
	t.Helper()
	f := &fixture{root: t.TempDir(), password: rand.Text()}
	_, key, e := ed25519.GenerateKey(rand.Reader)
	must(t, e)
	signer, e := ssh.NewSignerFromKey(key)
	must(t, e)
	cfg := &ssh.ServerConfig{PasswordCallback: func(meta ssh.ConnMetadata, p []byte) (*ssh.Permissions, error) {
		if string(p) != f.password {
			return nil, errors.New("incorrect password")
		}
		return nil, nil
	}}
	pub, priv, e := ed25519.GenerateKey(rand.Reader)
	must(t, e)
	f.clientKey = priv
	allowed, e := ssh.NewPublicKey(pub)
	must(t, e)
	cfg.PublicKeyCallback = func(meta ssh.ConnMetadata, key ssh.PublicKey) (*ssh.Permissions, error) {
		if string(key.Marshal()) != string(allowed.Marshal()) {
			return nil, errors.New("unknown key")
		}
		return nil, nil
	}
	cfg.AddHostKey(signer)
	l, e := net.Listen("tcp4", "127.0.0.1:0")
	must(t, e)
	f.port = l.Addr().(*net.TCPAddr).Port
	t.Cleanup(func() { l.Close() })
	go func() {
		for {
			raw, e := l.Accept()
			if e != nil {
				return
			}
			if len(replyDelay) > 0 {
				raw = delayReplies(raw, replyDelay[0])
			}
			go func() {
				defer raw.Close()
				c, channels, requests, e := ssh.NewServerConn(raw, cfg)
				if e != nil {
					return
				}
				defer c.Close()
				f.accepted.Add(1)
				go ssh.DiscardRequests(requests)
				for incoming := range channels {
					if incoming.ChannelType() == "direct-tcpip" {
						go f.jump(incoming)
						continue
					}
					if incoming.ChannelType() != "session" {
						incoming.Reject(ssh.UnknownChannelType, "")
						continue
					}
					ch, reqs, e := incoming.Accept()
					if e == nil {
						go f.session(ch, reqs)
					}
				}
			}()
		}
	}()
	return f
}

// jump forwards exclusively to the next loopback fixture selected by the test.
func (f *fixture) jump(ch ssh.NewChannel) {
	var req struct {
		Host       string
		Port       uint32
		Source     string
		SourcePort uint32
	}
	if ssh.Unmarshal(ch.ExtraData(), &req) != nil || req.Host != "127.0.0.1" || req.Port == 0 || req.Port != uint32(f.forwardPort.Load()) {
		ch.Reject(ssh.Prohibited, "Unexpected test forwarding address")
		return
	}
	conn, e := net.Dial("tcp4", fmt.Sprintf("127.0.0.1:%d", req.Port))
	if e != nil {
		ch.Reject(ssh.ConnectionFailed, e.Error())
		return
	}
	defer conn.Close()
	channel, requests, e := ch.Accept()
	if e != nil {
		return
	}
	defer channel.Close()
	go ssh.DiscardRequests(requests)
	go func() { io.Copy(channel, conn); channel.CloseWrite() }()
	io.Copy(conn, channel)
}

// session handles subsystem and exec requests on one SSH channel.
func (f *fixture) session(ch ssh.Channel, reqs <-chan *ssh.Request) {
	defer ch.Close()
	for req := range reqs {
		var arg struct{ Value string }
		if ssh.Unmarshal(req.Payload, &arg) != nil {
			req.Reply(false, nil)
			continue
		}
		switch req.Type {
		case "subsystem":
			if arg.Value != "sftp" {
				req.Reply(false, nil)
				return
			}
			req.Reply(true, nil)
			s, e := sftp.NewServer(ch, sftp.WithServerWorkingDirectory(f.root))
			if e == nil {
				s.Serve()
				s.Close()
			}
			return
		case "exec":
			if f.deny.Load() {
				req.Reply(false, nil)
				return
			}
			req.Reply(true, nil)
			code := uint32(0)
			if f.missing.Load() && strings.HasPrefix(arg.Value, "command -v ") {
				code = 1
			} else {
				cmd := exec.Command("/bin/sh", "-c", arg.Value)
				if strings.Contains(arg.Value, "tar -xzf - -C") {
					cmd.Stdin = ch
					f.folderCommands.Add(1)
				} else if strings.HasPrefix(arg.Value, "tar -czf - -C") {
					f.folderCommands.Add(1)
				}
				cmd.Dir = f.root
				cmd.Stdout = ch
				cmd.Stderr = ch.Stderr()
				if e := cmd.Run(); e != nil {
					code = 1
				}
			}
			ch.SendRequest("exit-status", false, ssh.Marshal(struct{ Code uint32 }{code}))
			return
		default:
			req.Reply(false, nil)
		}
	}
}

type frame struct {
	Version        string `json:"jsonrpc"`
	ID, Method     string
	Result, Params object
	Error          *rpc.Error
}
type peer struct {
	t       *testing.T
	input   *io.PipeWriter
	frames  chan frame
	backlog []frame
	seq     int
}

// client runs the production service behind two in-memory NDJSON pipes.
func client(t *testing.T) *peer {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	t.Setenv("SSH_AUTH_SOCK", "")
	in, w := io.Pipe()
	r, out := io.Pipe()
	p := &peer{t: t, input: w, frames: make(chan frame, 256)}
	done := make(chan error, 1)
	go func() { done <- serve(context.Background(), in, out); out.Close() }()
	go func() {
		defer close(p.frames)
		scan := bufio.NewScanner(r)
		scan.Buffer(make([]byte, 65536), 16<<20)
		for scan.Scan() {
			var f frame
			if json.Unmarshal(scan.Bytes(), &f) != nil || f.Version != "2.0" {
				return
			}
			p.frames <- f
		}
	}()
	t.Cleanup(func() {
		w.Close()
		select {
		case e := <-done:
			if e != nil {
				t.Error(e)
			}
		case <-time.After(4 * time.Second):
			t.Error("backend shutdown timed out")
		}
		r.Close()
	})
	return p
}

// must reports a failed fixture operation at its call site.
func must(t *testing.T, e error) {
	t.Helper()
	if e != nil {
		t.Fatal(e)
	}
}

// send starts an RPC without waiting, allowing tests to respond to async prompts.
func (p *peer) send(method string, params object) string {
	p.t.Helper()
	p.seq++
	id := fmt.Sprint(p.seq)
	must(p.t, json.NewEncoder(p.input).Encode(object{"jsonrpc": "2.0", "id": id, "method": method, "params": params}))
	return id
}

// receive consumes the first matching frame and keeps unrelated events for later assertions.
func (p *peer) receive(match func(frame) bool) frame {
	p.t.Helper()
	for i, f := range p.backlog {
		if match(f) {
			p.backlog = append(p.backlog[:i], p.backlog[i+1:]...)
			return f
		}
	}
	timeout := time.NewTimer(8 * time.Second)
	defer timeout.Stop()
	for {
		select {
		case f, ok := <-p.frames:
			if !ok {
				p.t.Fatal("backend exited")
			}
			if match(f) {
				return f
			}
			p.backlog = append(p.backlog, f)
		case <-timeout.C:
			p.t.Fatalf("frame timed out; queued frames: %+v", p.backlog)
		}
	}
}

// response selects a response by its request id.
func (p *peer) response(id string) frame {
	p.t.Helper()
	return p.receive(func(f frame) bool { return f.ID == id })
}

// call requires a successful response and returns its result.
func (p *peer) call(method string, params object) object {
	p.t.Helper()
	f := p.response(p.send(method, params))
	if f.Error != nil {
		p.t.Fatalf("%s: %+v", method, f.Error)
	}
	return f.Result
}

// event returns the next matching event for the optional batch.
func (p *peer) event(method, batch string) object {
	p.t.Helper()
	return p.receive(func(f frame) bool { return f.Method == method && (batch == "" || f.Params["batchId"] == batch) }).Params
}

// options returns the test host settings without relying on the real user's keys.
func (f *fixture) options() object {
	return object{"hostName": "127.0.0.1", "port": f.port, "user": "test", "password": f.password, "authType": "password", "trustUnknownHost": true}
}

// connect acquires a tab reference to the loopback server.
func (p *peer) connect(f *fixture) string {
	p.t.Helper()
	return p.call("ssh.connect", f.options())["connectionId"].(string)
}

// writeFile creates a test input with known contents.
func writeFile(t *testing.T, p, s string) {
	t.Helper()
	must(t, os.MkdirAll(filepath.Dir(p), 0755))
	must(t, os.WriteFile(p, []byte(s), 0644))
}

// content verifies the actual bytes installed by a completed operation.
func content(t *testing.T, p, want string) {
	t.Helper()
	b, e := os.ReadFile(p)
	must(t, e)
	if string(b) != want {
		t.Fatalf("unexpected contents at %s (%d bytes)", p, len(b))
	}
}

// errorKey checks the numeric and named error contracts.
func errorKey(t *testing.T, f frame, code int, key string) {
	t.Helper()
	if f.Error == nil || f.Error.Code != code || f.Error.Data["errorKey"] != key {
		t.Fatalf("wanted %d %s, got %+v", code, key, f)
	}
}
