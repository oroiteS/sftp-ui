package sshpool

import (
	"context"
	"time"

	"sftp-ui/backend/internal/rpc"
)

// stopIdle invalidates a pending callback even when its timer already fired. The pool mutex must be held.
func (s *Session) stopIdle() {
	s.generation++
	if s.timer != nil {
		s.timer.Stop()
		s.timer = nil
	}
}

// schedule arms an expiry relative to the original detach time while the pool mutex is held.
func (p *Pool) schedule(s *Session) {
	s.stopIdle()
	generation := s.generation
	s.timer = time.AfterFunc(time.Until(s.idleSince.Add(p.grace)), func() {
		p.mu.Lock()
		if s.generation != generation || s.refs != 0 || p.byID[s.ID] != s {
			p.mu.Unlock()
			return
		}
		p.forget(s)
		p.mu.Unlock()
		p.expire(s)
	})
}

// expire closes an exclusively detached transport and reports its final state.
func (p *Pool) expire(s *Session) {
	s.close()
	p.log.Record("ssh.keepalive.expired", s.ID, "")
	p.emit("connection.stateChanged", rpc.M{"connectionId": s.ID, "state": "disconnected", "reason": "idle timeout"})
}

// setOptions applies the grace period to future releases and already idle sessions.
func (p *Pool) setOptions(ctx context.Context, a struct{ KeepAliveIdleSec *int }) (any, error) {
	if a.KeepAliveIdleSec == nil || *a.KeepAliveIdleSec < 0 || *a.KeepAliveIdleSec > 3600 {
		return nil, rpc.Invalid("keepAliveIdleSec must be between 0 and 3600")
	}
	p.mu.Lock()
	p.grace = time.Duration(*a.KeepAliveIdleSec) * time.Second
	var expired []*Session
	for _, s := range p.byID {
		if s.refs != 0 {
			continue
		}
		if time.Since(s.idleSince) >= p.grace {
			p.forget(s)
			expired = append(expired, s)
		} else {
			p.schedule(s)
		}
	}
	p.mu.Unlock()
	for _, s := range expired {
		p.expire(s)
	}
	return rpc.M{"keepAliveIdleSec": *a.KeepAliveIdleSec}, nil
}
