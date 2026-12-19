package sshpool

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"os/user"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/pkg/sftp"
	"golang.org/x/crypto/ssh"

	"sftp-ui/backend/internal/diag"
	"sftp-ui/backend/internal/rpc"
	"sftp-ui/backend/internal/sshcfg"
)

type Options struct {
	HostKey, Alias, HostName, User, AuthType, Password, KeyPath, Passphrase, ProxyJump, ProxyCommand string
	Port                                                                                             int
	ForceNew, TrustUnknownHost                                                                       bool
	identities                                                                                       []string
	forward, identitiesOnly                                                                          bool
}
type Session struct {
	SSH               *ssh.Client
	SFTP              *sftp.Client
	Home, ID          string
	Endpoint, HostKey string
	ForwardAgent      bool
	hops              []*ssh.Client
	agentSockets      []net.Conn
	agentStops        []func() bool
	refs              int
	idleSince         time.Time
	timer             *time.Timer
	generation        uint64
	key               [32]byte
}
type Pool struct {
	mu      sync.Mutex
	byID    map[string]*Session
	byKey   map[[32]byte]*Session
	pending map[[32]byte]chan struct{}
	prompts map[string]chan answer
	emit    rpc.Emitter
	closed  bool
	knownMu sync.Mutex
	grace   time.Duration
	log     *diag.Logger
}
type answer struct {
	PromptID                 string
	Accept, SaveToKnownHosts bool
}
type handle struct{ ConnectionID string }

// New allocates a pool scoped to the lifetime of one backend process.
func New(emit rpc.Emitter, log *diag.Logger) *Pool {
	return &Pool{grace: 300 * time.Second, log: log, byID: map[string]*Session{}, byKey: map[[32]byte]*Session{}, pending: map[[32]byte]chan struct{}{}, prompts: map[string]chan answer{}, emit: emit}
}

// Get resolves an active connection handle for a filesystem or shell operation.
func (p *Pool) Get(id string) (*Session, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	s := p.byID[id]
	if s == nil || s.refs == 0 {
		return nil, rpc.Fault("CONNECTION_NOT_FOUND", "Connection is closed", rpc.M{"connectionId": id})
	}
	return s, nil
}

// complete applies explicit overrides to alias-derived connection options.
func (o *Options) complete(ctx context.Context) error {
	if o.Alias != "" {
		h, err := sshcfg.Resolve(ctx, o.Alias)
		if err != nil {
			return err
		}
		if o.HostName == "" {
			o.HostName = h.HostName
		}
		if o.User == "" {
			o.User = h.User
		}
		if o.Port == 0 {
			o.Port = h.Port
		}
		if o.ProxyJump == "" {
			o.ProxyJump = h.ProxyJump
		}
		if o.ProxyCommand == "" {
			o.ProxyCommand = h.ProxyCommand
		}
		o.identities = h.IdentityFiles
		o.forward = h.ForwardAgent
		o.identitiesOnly = h.IdentitiesOnly
	}
	if o.HostName == "" || strings.ContainsAny(o.HostName, "\x00\r\n /") {
		return rpc.Invalid("Invalid hostName")
	}
	if o.Alias == "" && o.ProxyCommand == "" && o.ProxyJump == "" && !strings.HasPrefix(o.HostName, "-") {
		if h, err := sshcfg.Resolve(ctx, o.HostName); err == nil {
			o.ProxyCommand = h.ProxyCommand
			o.ProxyJump = h.ProxyJump
		} else if ctx.Err() != nil {
			return ctx.Err()
		}
	}
	if o.Port == 0 {
		o.Port = 22
	}
	if o.Port < 1 || o.Port > 65535 {
		return rpc.Invalid("Invalid port")
	}
	if o.User == "" {
		u, e := user.Current()
		if e != nil {
			return e
		}
		o.User = u.Username
	}
	if o.AuthType == "" {
		o.AuthType = "auto"
	}
	switch o.AuthType {
	case "auto", "agent", "key", "password":
	default:
		return rpc.Invalid("Unknown authType")
	}
	if o.KeyPath != "" {
		o.identities = append([]string{sshcfg.Expand(o.KeyPath)}, o.identities...)
	} else if o.Alias == "" {
		for _, f := range []string{"id_ed25519", "id_ecdsa", "id_rsa"} {
			o.identities = append(o.identities, sshcfg.Expand("~/.ssh/"+f))
		}
	}
	return nil
}

// result describes the resolved target and whether its connection was shared.
func (o Options) result(s *Session, reused bool) rpc.M {
	return rpc.M{"connectionId": s.ID, "homeDir": s.Home, "reused": reused, "resolvedHost": o.HostName, "resolvedUser": o.User, "resolvedPort": o.Port}
}

// Connect coordinates simultaneous dials without holding the pool lock during I/O or prompts.
func (p *Pool) Connect(ctx context.Context, o Options) (any, error) {
	if err := o.complete(ctx); err != nil {
		return nil, err
	}
	attempt := rpc.ID("dial")
	p.log.Record("ssh.connect.attempt", attempt, "")
	identity := o
	identity.ForceNew = false
	configBytes, _ := json.Marshal([]any{identity, o.identities, o.forward, o.identitiesOnly, os.Getenv("SSH_AUTH_SOCK")})
	key := sha256.Sum256(configBytes)
	for {
		p.mu.Lock()
		if p.closed {
			p.mu.Unlock()
			return nil, context.Canceled
		}
		if !o.ForceNew {
			if s := p.byKey[key]; s != nil {
				s.stopIdle()
				s.refs++
				p.mu.Unlock()
				p.log.Record("ssh.connect.reused", s.ID, "")
				return o.result(s, true), nil
			}
			if wait := p.pending[key]; wait != nil {
				p.mu.Unlock()
				select {
				case <-wait:
					continue
				case <-ctx.Done():
					return nil, ctx.Err()
				}
			}
			p.pending[key] = make(chan struct{})
		}
		p.mu.Unlock()
		break
	}
	s, err := p.dial(ctx, o)
	p.mu.Lock()
	if !o.ForceNew {
		close(p.pending[key])
		delete(p.pending, key)
	}
	if err != nil {
		p.mu.Unlock()
		p.log.Record("ssh.connect.failed", attempt, rpc.Classify(err, "", "").Data["errorKey"].(string))
		return nil, err
	}
	if p.closed || ctx.Err() != nil {
		p.mu.Unlock()
		s.close()
		return nil, context.Canceled
	}
	s.key = key
	s.Endpoint = o.User + "@" + net.JoinHostPort(o.HostName, strconv.Itoa(o.Port))
	s.HostKey = o.HostKey
	s.ID = rpc.ID("conn")
	s.refs = 1
	p.byID[s.ID] = s
	if !o.ForceNew {
		p.byKey[key] = s
	}
	p.mu.Unlock()
	p.emit("connection.stateChanged", rpc.M{"connectionId": s.ID, "state": "connected", "reason": ""})
	p.log.Record("ssh.connect.established", s.ID, "")
	go p.watch(s)
	return o.result(s, false), nil
}

// close releases the target, all jump transports, and forwarded agent sockets.
func (s *Session) close() {
	for i := len(s.hops) - 1; i >= 0; i-- {
		s.hops[i].Close()
	}
	if s.SFTP != nil {
		s.SFTP.Close()
	}
	for _, c := range s.agentSockets {
		c.Close()
	}
}

// forget removes a connection from both indexes while the caller holds the mutex.
func (p *Pool) forget(s *Session) {
	s.stopIdle()
	delete(p.byID, s.ID)
	if p.byKey[s.key] == s {
		delete(p.byKey, s.key)
	}
}

// watch invalidates a disconnected handle and reports transport loss to the UI.
func (p *Pool) watch(s *Session) {
	err := s.SFTP.Wait()
	p.mu.Lock()
	if p.byID[s.ID] != s {
		p.mu.Unlock()
		return
	}
	p.forget(s)
	p.mu.Unlock()
	s.close()
	p.log.Record("ssh.transport.closed", s.ID, "")
	reason := "EOF"
	if err != nil {
		reason = err.Error()
	}
	p.emit("connection.stateChanged", rpc.M{"connectionId": s.ID, "state": "disconnected", "reason": reason})
}

// Close terminates every open connection and prevents new registrations.
func (p *Pool) Close() {
	p.mu.Lock()
	p.closed = true
	all := p.byID
	for _, s := range all {
		s.stopIdle()
	}
	p.byID = map[string]*Session{}
	clear(p.byKey)
	p.mu.Unlock()
	for _, s := range all {
		s.close()
	}
}

// disconnect releases one tab reference and closes the final reference.
func (p *Pool) disconnect(ctx context.Context, h handle) (any, error) {
	p.mu.Lock()
	s := p.byID[h.ConnectionID]
	if s == nil || s.refs == 0 {
		p.mu.Unlock()
		return nil, rpc.Fault("CONNECTION_NOT_FOUND", "Unknown connection", rpc.M{"connectionId": h.ConnectionID})
	}
	s.refs--
	remaining := s.refs
	closeNow := false
	if remaining == 0 {
		if p.grace > 0 {
			if p.byKey[s.key] == nil {
				p.byKey[s.key] = s
			}
			s.idleSince = time.Now()
			p.schedule(s)
		} else {
			p.forget(s)
			closeNow = true
		}
	}
	p.mu.Unlock()
	p.log.Record("ssh.disconnect", s.ID, "")
	if closeNow {
		s.close()
		p.emit("connection.stateChanged", rpc.M{"connectionId": s.ID, "state": "disconnected", "reason": "disconnect"})
	}
	return rpc.M{"disconnected": remaining == 0, "remainingRefs": remaining}, nil
}

// Register exposes connection lifecycle, trust decisions, and a round-trip status probe.
func (p *Pool) Register(r *rpc.Router) {
	rpc.Bind(r, "ssh.setPoolOptions", p.setOptions)
	rpc.Bind(r, "ssh.connect", p.Connect)
	rpc.Bind(r, "ssh.disconnect", p.disconnect)
	rpc.Bind(r, "ssh.respondHostKey", p.respond)
	rpc.Bind(r, "ssh.status", func(ctx context.Context, h handle) (any, error) {
		s, e := p.Get(h.ConnectionID)
		if e != nil {
			return nil, e
		}
		start := time.Now()
		_, e = s.SFTP.RealPath(".")
		if e != nil {
			return nil, rpc.Classify(e, "", "")
		}
		return rpc.M{"connected": true, "latencyMs": time.Since(start).Milliseconds()}, nil
	})
}

// jumpOptions parses [user@]host[:port] and resolves jump-specific credentials separately.
func jumpOptions(ctx context.Context, spec string, trust bool) (Options, error) {
	o := Options{TrustUnknownHost: trust}
	host := spec
	if u, h, ok := strings.Cut(spec, "@"); ok {
		o.User = u
		host = h
	}
	if h, port, e := net.SplitHostPort(host); e == nil {
		o.Alias = h
		o.Port, e = strconv.Atoi(port)
		if e != nil {
			return o, rpc.Invalid("Invalid ProxyJump port")
		}
	} else {
		o.Alias = strings.Trim(host, "[]")
	}
	return o, o.complete(ctx)
}

// dial establishes each jump transport before opening the target SFTP subsystem.
func (p *Pool) dial(ctx context.Context, o Options) (s *Session, err error) {
	session := &Session{}
	defer func() {
		for _, stop := range session.agentStops {
			stop()
		}
		session.agentStops = nil
	}()
	defer func() {
		if err != nil {
			session.close()
		}
	}()
	var chain []Options
	if o.ProxyJump != "" && o.ProxyJump != "none" {
		for _, j := range strings.Split(o.ProxyJump, ",") {
			hop, e := jumpOptions(ctx, j, o.TrustUnknownHost)
			if e != nil {
				return nil, e
			}
			chain = append(chain, hop)
		}
	}
	for _, hop := range append(chain, o) {
		addr := net.JoinHostPort(strings.Trim(hop.HostName, "[]"), strconv.Itoa(hop.Port))
		var conn net.Conn
		var pc *proxyConn
		dctx, stop := context.WithTimeout(ctx, 30*time.Second)
		if session.SSH == nil {
			if hop.ProxyCommand != "" && !strings.EqualFold(hop.ProxyCommand, "none") {
				expanded, e := expandProxyCommand(hop.ProxyCommand, hop.Alias, hop.HostName, hop.User, hop.Port)
				if e != nil {
					stop()
					return nil, e
				}
				pc, err = dialProxyCommand(dctx, expanded, addr)
				if err == nil {
					conn = pc
				}
			} else {
				conn, err = (&net.Dialer{}).DialContext(dctx, "tcp", addr)
			}
		} else {
			conn, err = session.SSH.DialContext(dctx, "tcp", addr)
		}
		stop()
		if err != nil {
			return nil, err
		}
		abort := context.AfterFunc(ctx, func() { conn.Close() })
		client, e := p.handshake(ctx, session, hop, conn, addr)
		abort()
		if e != nil {
			conn.Close()
			var typed *rpc.Error
			if pc != nil && !errors.As(e, &typed) {
				if detail := pc.stderrDetail(); detail != "" {
					return nil, fmt.Errorf("%w (ProxyCommand: %s)", e, detail)
				}
			}
			return nil, e
		}
		session.SSH = client
		session.hops = append(session.hops, client)
	}
	abort := context.AfterFunc(ctx, func() { session.SSH.Close() })
	defer abort()
	session.SFTP, err = sftp.NewClient(session.SSH,
		sftp.MaxPacket(32*1024),
		sftp.MaxConcurrentRequestsPerFile(64),
		sftp.UseConcurrentWrites(true),
		sftp.UseConcurrentReads(true),
	)
	if err != nil {
		return nil, err
	}
	session.Home, err = session.SFTP.RealPath(".")
	if err != nil {
		return nil, err
	}
	return session, nil
}

// handshake authenticates a single hop while preserving structured trust errors.
func (p *Pool) handshake(ctx context.Context, s *Session, o Options, conn net.Conn, addr string) (*ssh.Client, error) {
	methods, agentClient, err := credentials(ctx, s, o)
	if err != nil {
		return nil, err
	}
	config := &ssh.ClientConfig{User: o.User, Auth: methods, HostKeyCallback: p.verify(ctx, o.TrustUnknownHost)}
	c, ch, req, err := ssh.NewClientConn(conn, addr, config)
	if err != nil {
		var typed *rpc.Error
		if errors.As(err, &typed) {
			return nil, typed
		}
		if strings.Contains(err.Error(), "authenticate") {
			return nil, rpc.Fault("AUTH_FAILED", "SSH authentication failed", rpc.M{"detail": err.Error()})
		}
		return nil, err
	}
	client := ssh.NewClient(c, ch, req)
	s.ForwardAgent = false
	if o.forward && agentClient != nil {
		if err := forward(client, agentClient); err != nil {
			client.Close()
			return nil, err
		}
		s.ForwardAgent = true
	}
	return client, nil
}
