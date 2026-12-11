package sshpool

import (
	"bytes"
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"
	"time"

	"golang.org/x/crypto/ssh"
	"golang.org/x/crypto/ssh/agent"
	"golang.org/x/crypto/ssh/knownhosts"

	"sftp-ui/backend/internal/rpc"
	"sftp-ui/backend/internal/sshcfg"
)

// agentSigners filters identities supplied by the agent when IdentitiesOnly is enabled.
func agentSigners(a agent.Agent, o Options) []ssh.Signer {
	if a == nil || o.AuthType != "agent" && o.AuthType != "auto" {
		return nil
	}
	available, _ := a.Signers()
	if !o.identitiesOnly {
		return available
	}
	var signers []ssh.Signer
	for _, file := range o.identities {
		data, e := os.ReadFile(file + ".pub")
		if e != nil {
			continue
		}
		key, _, _, _, e := ssh.ParseAuthorizedKey(data)
		if e != nil {
			continue
		}
		for _, signer := range available {
			if bytes.Equal(key.Marshal(), signer.PublicKey().Marshal()) {
				signers = append(signers, signer)
			}
		}
	}
	return signers
}

// credentials assembles agent and file signers in authentication order and leaves password last.
func credentials(ctx context.Context, s *Session, o Options) ([]ssh.AuthMethod, agent.Agent, error) {
	var a agent.Agent
	var methods []ssh.AuthMethod
	var keyErr error
	sock := os.Getenv("SSH_AUTH_SOCK")
	if sock != "" && (o.AuthType == "agent" || o.AuthType == "auto" || o.forward) {
		c, e := (&net.Dialer{Timeout: 3 * time.Second}).DialContext(ctx, "unix", sock)
		if e == nil {
			s.agentSockets = append(s.agentSockets, c)
			s.agentStops = append(s.agentStops, context.AfterFunc(ctx, func() { c.Close() }))
			a = agent.NewClient(c)
		}
	}
	signers := agentSigners(a, o)
	if o.AuthType == "key" || o.AuthType == "auto" {
		for _, file := range o.identities {
			data, e := os.ReadFile(file)
			if e != nil {
				keyErr = e
				continue
			}
			signer, e := ssh.ParsePrivateKey(data)
			var protected *ssh.PassphraseMissingError
			if errors.As(e, &protected) && o.Passphrase != "" {
				signer, e = ssh.ParsePrivateKeyWithPassphrase(data, []byte(o.Passphrase))
			}
			if e != nil {
				keyErr = e
				continue
			}
			signers = append(signers, signer)
		}
	}
	if len(signers) > 0 {
		methods = append(methods, ssh.PublicKeys(signers...))
	}
	if o.AuthType == "password" || o.AuthType == "auto" && o.Password != "" {
		methods = append(methods, ssh.Password(o.Password))
	}
	if len(methods) == 0 && o.AuthType != "auto" {
		detail := "No usable SSH credentials"
		if keyErr != nil {
			detail = keyErr.Error()
		}
		return nil, nil, rpc.Fault("AUTH_FAILED", detail, rpc.M{"detail": detail})
	}
	return methods, a, nil
}

// forward registers agent channel handling on a connection permitting agent forwarding.
func forward(client *ssh.Client, a agent.Agent) error { return agent.ForwardToAgent(client, a) }

// checkKnown checks the current known_hosts contents and distinguishes new keys from changed keys.
func checkKnown(file, addr string, remote net.Addr, key ssh.PublicKey) (bool, error) {
	if _, e := os.Stat(file); errors.Is(e, os.ErrNotExist) {
		return false, nil
	}
	callback, e := knownhosts.New(file)
	if e != nil {
		return false, e
	}
	e = callback(addr, remote, key)
	if e == nil {
		return true, nil
	}
	var mismatch *knownhosts.KeyError
	if errors.As(e, &mismatch) && len(mismatch.Want) == 0 {
		return false, nil
	}
	return false, rpc.Fault("HOST_KEY_MISMATCH", "Host key verification failed", rpc.M{"hostName": addr, "fingerprint": ssh.FingerprintSHA256(key)})
}

// verify suspends an unknown-host handshake until a matching frontend response arrives.
func (p *Pool) verify(ctx context.Context, trust bool) ssh.HostKeyCallback {
	return func(addr string, remote net.Addr, key ssh.PublicKey) error {
		file := sshcfg.Expand("~/.ssh/known_hosts")
		p.knownMu.Lock()
		known, e := checkKnown(file, addr, remote, key)
		p.knownMu.Unlock()
		if e != nil || known || trust {
			return e
		}
		id := rpc.ID("hk")
		ch := make(chan answer, 1)
		p.mu.Lock()
		p.prompts[id] = ch
		p.mu.Unlock()
		defer func() { p.mu.Lock(); delete(p.prompts, id); p.mu.Unlock() }()
		p.emit("ssh.hostKeyPrompt", rpc.M{"promptId": id, "hostName": addr, "keyType": key.Type(), "fingerprint": ssh.FingerprintSHA256(key), "mismatch": false})
		var reply answer
		select {
		case <-ctx.Done():
			return ctx.Err()
		case reply = <-ch:
		}
		if !reply.Accept {
			return rpc.Fault("HOST_KEY_REJECTED", "Host key rejected", rpc.M{"hostName": addr})
		}
		if !reply.SaveToKnownHosts {
			return nil
		}
		p.knownMu.Lock()
		defer p.knownMu.Unlock()
		known, e = checkKnown(file, addr, remote, key)
		if known || e != nil {
			return e
		}
		if e = os.MkdirAll(filepath.Dir(file), 0700); e != nil {
			return e
		}
		f, e := os.OpenFile(file, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
		if e != nil {
			return e
		}
		_, e = f.WriteString("\n" + knownhosts.Line([]string{addr}, key) + "\n")
		return errors.Join(e, f.Close())
	}
}

// respond consumes a pending trust decision at most once.
func (p *Pool) respond(ctx context.Context, a answer) (any, error) {
	p.mu.Lock()
	ch := p.prompts[a.PromptID]
	delete(p.prompts, a.PromptID)
	p.mu.Unlock()
	if ch == nil {
		return nil, rpc.Invalid("Unknown promptId")
	}
	ch <- a
	return rpc.M{"ok": true}, nil
}
