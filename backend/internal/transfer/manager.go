package transfer

import (
	"context"
	"errors"
	"sync"
	"time"

	"sftp-ui/backend/internal/diag"
	"sftp-ui/backend/internal/rpc"
	"sftp-ui/backend/internal/sftpfs"
	"sftp-ui/backend/internal/sshpool"
)

type paths struct {
	LocalPath  string `json:"localPath"`
	RemotePath string `json:"remotePath"`
	IsDir      bool   `json:"isDir"`
}
type enqueue struct {
	ConnectionID, Direction, DefaultConflictPolicy string
	Items                                          []paths
}
type batch struct {
	active                      int
	id, conn, direction, policy string
	gate                        chan struct{}
	items                       map[string]*job
}
type job struct {
	paths
	id, state              string
	batch                  *batch
	manager                *Manager
	ctx                    context.Context
	cancel                 context.CancelCauseFunc
	conflictDone           chan struct{}
	paused                 bool
	wake                   chan struct{}
	total, done, lastBytes int64
	last                   time.Time
}
type decision struct {
	ConflictID, Action string
	ApplyToAll         bool
}
type Manager struct {
	options                        engineOptions
	changed                        chan struct{}
	log                            *diag.Logger
	mu                             sync.Mutex
	ctx                            context.Context
	pool                           *sshpool.Pool
	emit                           rpc.Emitter
	batches                        map[string]*batch
	conflicts                      map[string]chan decision
	destinations                   map[string]chan struct{}
	uploadLimiter, downloadLimiter *bandwidth
	slots                          chan struct{}
	wg                             sync.WaitGroup
}

var skipped = errors.New("item skipped")

// New creates the asynchronous transfer queue and its shared bandwidth limits.
func New(ctx context.Context, p *sshpool.Pool, emit rpc.Emitter, log *diag.Logger) *Manager {
	return &Manager{options: engineOptions{MaxConcurrentFiles: 4, MtimeToleranceSec: 2}, changed: make(chan struct{}), log: log, ctx: ctx, pool: p, emit: emit, batches: map[string]*batch{}, conflicts: map[string]chan decision{}, uploadLimiter: newBandwidth(), downloadLimiter: newBandwidth(), slots: make(chan struct{}, 12)}
}

// Wait waits for background transfer workers after the owning context is cancelled.
func (m *Manager) Wait() { m.wg.Wait() }

// validPolicy accepts the conflict policies permitted at enqueue time.
func validPolicy(s string) bool {
	return s == "ask" || s == "skip" || s == "overwrite" || s == "keep_both"
}

// enqueue validates inputs and starts work after the frontend receives item identifiers.
func (m *Manager) enqueue(ctx context.Context, p enqueue) (any, error) {
	if _, e := m.pool.Get(p.ConnectionID); e != nil {
		return nil, e
	}
	if p.Direction != "upload" && p.Direction != "download" || len(p.Items) == 0 {
		return nil, rpc.Invalid("Expected direction and items")
	}
	if p.DefaultConflictPolicy == "" {
		p.DefaultConflictPolicy = "ask"
	}
	if !validPolicy(p.DefaultConflictPolicy) {
		return nil, rpc.Invalid("Unknown conflict policy")
	}
	b := &batch{id: rpc.ID("batch"), conn: p.ConnectionID, direction: p.Direction, policy: p.DefaultConflictPolicy, gate: make(chan struct{}, 1), items: map[string]*job{}}
	out := []rpc.M{}
	for _, item := range p.Items {
		if !sftpfs.ValidPath(item.LocalPath) || !sftpfs.ValidPath(item.RemotePath) {
			return nil, rpc.Invalid("Expected absolute item paths")
		}
		j := &job{paths: item, id: rpc.ID("item"), batch: b, manager: m, state: "queued"}
		j.reset()
		b.items[j.id] = j
		out = append(out, rpc.M{"itemId": j.id, "localPath": item.LocalPath, "remotePath": item.RemotePath, "isDir": item.IsDir, "state": "queued"})
	}
	m.mu.Lock()
	m.batches[b.id] = b
	m.mu.Unlock()
	rpc.AfterReply(ctx, func() {
		for _, j := range b.items {
			m.wg.Go(j.run)
		}
	})
	return rpc.M{"batchId": b.id, "items": out}, nil
}

// reset creates fresh cancellation and pause controls for one attempt.
func (j *job) reset() {
	j.ctx, j.cancel = context.WithCancelCause(j.manager.ctx)
	j.wake = make(chan struct{})
	j.paused = false
	j.done = 0
	j.total = 0
	j.lastBytes = 0
	j.last = time.Now()
}

// change records and sends a state transition while the manager mutex is held.
func (j *job) change(state string, err error) {
	j.state = state
	msg, key := "", ""
	if err != nil {
		typed := rpc.Classify(err, "", j.id)
		msg = typed.Message
		key = typed.Data["errorKey"].(string)
	}
	j.manager.emit("transfer.stateChanged", rpc.M{"batchId": j.batch.id, "itemId": j.id, "direction": j.batch.direction, "localPath": j.LocalPath, "remotePath": j.RemotePath, "state": state, "totalBytes": j.total, "transferredBytes": j.done, "error": msg, "errorKey": key})
}

// checkpoint waits during a pause and returns promptly on cancellation.
func (j *job) checkpoint() error {
	m := j.manager
	for {
		m.mu.Lock()
		paused, wake := j.paused, j.wake
		if j.conflictDone != nil {
			paused = true
			wake = j.conflictDone
		}
		m.mu.Unlock()
		if !paused {
			return j.ctx.Err()
		}
		select {
		case <-j.ctx.Done():
			return j.ctx.Err()
		case <-wake:
		}
	}
}

// progress updates cumulative counts and reports speed over the latest reporting interval.
func (j *job) progress(n int) {
	m := j.manager
	m.mu.Lock()
	defer m.mu.Unlock()
	j.done += int64(n)
	elapsed := time.Since(j.last)
	if elapsed < 150*time.Millisecond {
		return
	}
	m.emit("transfer.progress", rpc.M{"batchId": j.batch.id, "itemId": j.id, "transferredBytes": j.done, "totalBytes": j.total, "speedBytesPerSec": int64(float64(j.done-j.lastBytes) / elapsed.Seconds())})
	j.lastBytes = j.done
	j.last = time.Now()
}

// run owns one attempt, including its terminal state and slot release.
func (j *job) run() {
	m := j.manager
	ctx := j.ctx
	defer j.cancel(nil)
	e := j.takeSlot()
	if e == nil {
		defer j.releaseSlot()
		select {
		case <-ctx.Done():
			e = ctx.Err()
		case m.slots <- struct{}{}:
			defer func() { <-m.slots }()
			if e = j.checkpoint(); e == nil {
				m.mu.Lock()
				if !j.paused {
					j.change("running", nil)
				}
				m.mu.Unlock()
				s, err := m.pool.Get(j.batch.conn)
				e = err
				if e == nil {
					a, b := localDisk(), remoteDisk(s.SFTP)
					src, dst := j.LocalPath, j.RemotePath
					limit := m.uploadLimiter
					if j.batch.direction == "download" {
						a, b = b, a
						src, dst = dst, src
						limit = m.downloadLimiter
					}
					e = j.copyNode(a, b, src, dst, limit, true)
				}
			}
		}
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	switch {
	case errors.Is(e, context.Canceled):
		j.change("cancelled", nil)
	case errors.Is(e, skipped):
		j.change("skipped", nil)
	case e != nil:
		m.log.Record("transfer.failed", j.id, rpc.Classify(e, "", j.id).Data["errorKey"].(string))
		j.change("failed", e)
	default:
		j.change("completed", nil)
	}
}

// resolve delivers one conflict response to its waiting transfer.
func (m *Manager) resolve(ctx context.Context, p decision) (any, error) {
	if p.Action != "cancel" && (!validPolicy(p.Action) || p.Action == "ask") {
		return nil, rpc.Invalid("Invalid conflict action")
	}
	m.mu.Lock()
	ch := m.conflicts[p.ConflictID]
	delete(m.conflicts, p.ConflictID)
	m.mu.Unlock()
	if ch == nil {
		return nil, rpc.Invalid("Unknown conflictId")
	}
	ch <- p
	return rpc.M{"ok": true}, nil
}

// conflict serializes prompts within the batch so applyToAll also reaches queued siblings.
func (j *job) conflict(src, dst sftpfs.Meta) (string, error) {
	m, b := j.manager, j.batch
	select {
	case b.gate <- struct{}{}:
		defer func() { <-b.gate }()
	case <-j.ctx.Done():
		return "", j.ctx.Err()
	}
	m.mu.Lock()
	if err := j.ctx.Err(); err != nil {
		m.mu.Unlock()
		return "", err
	}
	if b.policy != "ask" {
		v := b.policy
		m.mu.Unlock()
		return v, nil
	}
	id := rpc.ID("conf")
	ch := make(chan decision, 1)
	m.conflicts[id] = ch
	j.conflictDone = make(chan struct{})
	j.change("waiting_conflict", nil)
	m.emit("transfer.conflict", rpc.M{"conflictId": id, "batchId": b.id, "itemId": j.id, "direction": b.direction, "source": src, "target": dst})
	m.mu.Unlock()
	defer func() {
		m.mu.Lock()
		delete(m.conflicts, id)
		close(j.conflictDone)
		j.conflictDone = nil
		m.mu.Unlock()
	}()
	select {
	case <-j.ctx.Done():
		return "", j.ctx.Err()
	case d := <-ch:
		m.mu.Lock()
		if d.Action == "cancel" {
			j.cancel(context.Canceled)
		}
		if d.ApplyToAll {
			b.policy = d.Action
		}
		if j.paused {
			j.change("paused", nil)
		} else {
			j.change("running", nil)
		}
		m.mu.Unlock()
		return d.Action, j.ctx.Err()
	}
}

// control applies a state-appropriate action to one item or the entire batch.
func (m *Manager) control(ctx context.Context, p struct{ BatchID, ItemID, Action string }) (any, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	b := m.batches[p.BatchID]
	if b == nil || p.ItemID != "" && b.items[p.ItemID] == nil {
		return nil, rpc.Invalid("Unknown batchId or itemId")
	}
	switch p.Action {
	case "pause", "resume", "cancel", "retry":
	default:
		return nil, rpc.Invalid("Unknown transfer action")
	}
	for id, j := range b.items {
		if p.ItemID != "" && id != p.ItemID {
			continue
		}
		switch p.Action {
		case "pause":
			if j.state == "running" || j.state == "queued" || j.state == "waiting_conflict" {
				j.paused = true
				if j.state != "waiting_conflict" {
					j.change("paused", nil)
				}
			}
		case "resume":
			if j.paused {
				j.paused = false
				close(j.wake)
				j.wake = make(chan struct{})
				if j.state == "paused" {
					j.change("running", nil)
				}
			}
		case "cancel":
			j.cancel(nil)
		case "retry":
			if j.state == "failed" || j.state == "cancelled" {
				j.reset()
				j.change("queued", nil)
				m.wg.Go(j.run)
			}
		}
	}
	return rpc.M{"ok": true}, nil
}

// Register exposes transfer submission, preview, control, conflict resolution and bandwidth settings.
func (m *Manager) Register(r *rpc.Router) {
	rpc.Bind(r, "transfer.setOptions", m.setOptions)
	rpc.Bind(r, "transfer.enqueue", m.enqueue)
	rpc.Bind(r, "transfer.resolveConflict", m.resolve)
	rpc.Bind(r, "transfer.control", m.control)
	rpc.Bind(r, "transfer.downloadPreview", m.preview)
	rpc.Bind(r, "transfer.setRateLimit", func(ctx context.Context, p struct{ UploadBytesPerSec, DownloadBytesPerSec *int64 }) (any, error) {
		if p.UploadBytesPerSec == nil || p.DownloadBytesPerSec == nil || *p.UploadBytesPerSec < 0 || *p.DownloadBytesPerSec < 0 {
			return nil, rpc.Invalid("Expected two nonnegative byte rates")
		}
		m.mu.Lock()
		defer m.mu.Unlock()
		m.uploadLimiter.set(*p.UploadBytesPerSec)
		m.downloadLimiter.set(*p.DownloadBytesPerSec)
		return rpc.M{"uploadBytesPerSec": *p.UploadBytesPerSec, "downloadBytesPerSec": *p.DownloadBytesPerSec}, nil
	})
}
