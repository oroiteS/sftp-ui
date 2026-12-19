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
	Resume                                         bool `json:"resume,omitempty"`
}
type batch struct {
	active                int
	id, direction, policy string
	controls              sync.Mutex
	gate                  chan struct{}
	items                 map[string]*job
}
type job struct {
	paths
	id, state               string
	batch                   *batch
	manager                 *Manager
	ctx                     context.Context
	cancel                  context.CancelCauseFunc
	conflictDone            chan struct{}
	runDone                 chan struct{}
	conn, endpoint, hostKey string
	resume                  bool
	records                 checkpointStore
	total, done, lastBytes  int64
	last                    time.Time
}
type decision struct {
	ConflictID, Action string
	ApplyToAll         bool
}
type Manager struct {
	options                        engineOptions
	memory                         sync.Map
	owners                         sync.Map // most recent writer per endpoint and queue path pair
	stopping                       bool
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

var (
	skipped          = errors.New("item skipped")
	errPaused        = errors.New("transfer paused")
	errUserCancelled = errors.New("transfer cancelled by user")
)

// New creates the asynchronous transfer queue and its shared bandwidth limits.
func New(ctx context.Context, p *sshpool.Pool, emit rpc.Emitter, log *diag.Logger) *Manager {
	return &Manager{options: engineOptions{MaxConcurrentFiles: 4, MtimeToleranceSec: 2}, changed: make(chan struct{}), log: log, ctx: ctx, pool: p, emit: emit, batches: map[string]*batch{}, conflicts: map[string]chan decision{}, uploadLimiter: newBandwidth(), downloadLimiter: newBandwidth(), slots: make(chan struct{}, 12)}
}

// Wait waits for background transfer workers after the owning context is cancelled.
func (m *Manager) Wait() {
	m.mu.Lock()
	m.stopping = true
	m.mu.Unlock()
	m.wg.Wait()
}

// validPolicy accepts the conflict policies permitted at enqueue time.
func validPolicy(s string) bool {
	return s == "ask" || s == "skip" || s == "overwrite" || s == "keep_both"
}

// enqueue validates inputs and starts work after the frontend receives item identifiers.
func (m *Manager) enqueue(ctx context.Context, p enqueue) (any, error) {
	session, e := m.pool.Get(p.ConnectionID)
	if e != nil {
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
	b := &batch{id: rpc.ID("batch"), direction: p.Direction, policy: p.DefaultConflictPolicy, gate: make(chan struct{}, 1), items: map[string]*job{}}
	out := []rpc.M{}
	records := checkpointStore{m.settings().CheckpointDir, &m.memory}
	for _, item := range p.Items {
		if !sftpfs.ValidPath(item.LocalPath) || !sftpfs.ValidPath(item.RemotePath) {
			return nil, rpc.Invalid("Expected absolute item paths")
		}
		j := &job{
			paths: item, id: rpc.ID("item"), batch: b, manager: m, state: "queued",
			conn: session.ID, endpoint: digest(session.Endpoint), hostKey: session.HostKey,
			resume: p.Resume, records: records,
		}
		j.reset()
		b.items[j.id] = j
		out = append(out, rpc.M{"itemId": j.id, "localPath": item.LocalPath, "remotePath": item.RemotePath, "isDir": item.IsDir, "state": "queued"})
	}
	m.mu.Lock()
	if m.stopping {
		m.mu.Unlock()
		return nil, context.Canceled
	}
	m.batches[b.id] = b
	m.mu.Unlock()
	rpc.AfterReply(ctx, func() {
		m.mu.Lock()
		defer m.mu.Unlock()
		for _, j := range b.items {
			if m.stopping {
				close(j.runDone)
				continue
			}
			m.wg.Go(j.run)
		}
	})
	return rpc.M{"batchId": b.id, "items": out}, nil
}

// reset creates fresh cancellation and pause controls for one attempt.
func (j *job) reset() {
	j.ctx, j.cancel = context.WithCancelCause(j.manager.ctx)
	j.runDone = make(chan struct{})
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

// checkpoint waits for sibling conflicts and returns promptly on cancellation.
func (j *job) checkpoint() error {
	m := j.manager
	for {
		m.mu.Lock()
		wake := j.conflictDone
		m.mu.Unlock()
		if wake == nil {
			return j.ctx.Err()
		}
		select {
		case <-j.ctx.Done():
			return j.ctx.Err()
		case <-wake:
		}
	}
}

// credit adds existing bytes to the traversal without charging them to live throughput.
func (j *job) credit(size, offset int64) {
	m := j.manager
	m.mu.Lock()
	defer m.mu.Unlock()
	j.total += size
	j.done += offset
	j.lastBytes += offset
	if j.resume && (offset > 0 || !j.IsDir) {
		m.emit("transfer.progress", rpc.M{"batchId": j.batch.id, "itemId": j.id, "transferredBytes": j.done, "totalBytes": j.total, "speedBytesPerSec": int64(0)})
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

// run publishes a terminal transition only after all handles, locks and slots are released.
func (j *job) run() {
	m := j.manager
	e := j.attempt()
	cause := context.Cause(j.ctx)
	cancelled := errors.Is(cause, errUserCancelled) && e != nil
	if cancelled {
		e = j.cleanup()
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	defer close(j.runDone)
	defer j.cancel(nil)
	if e == nil {
		m.owners.CompareAndDelete(j.group()+j.endpoint, j)
	}
	switch {
	case cancelled && e == nil:
		j.change("cancelled", nil)
	case e == nil:
		j.change("completed", nil)
	case errors.Is(e, skipped):
		j.change("skipped", nil)
	case errors.Is(cause, errPaused) || m.ctx.Err() != nil:
		j.change("paused", nil)
	default:
		m.log.Record("transfer.failed", j.id, rpc.Classify(e, "", j.id).Data["errorKey"].(string))
		j.change("failed", e)
	}
}

// attempt acquires capacity for one traversal and uses the connection bound to this attempt.
func (j *job) attempt() error {
	m := j.manager
	if e := j.takeSlot(); e != nil {
		return e
	}
	defer j.releaseSlot()
	select {
	case <-j.ctx.Done():
		return j.ctx.Err()
	case m.slots <- struct{}{}:
		defer func() { <-m.slots }()
	}
	if e := j.checkpoint(); e != nil {
		return e
	}
	m.mu.Lock()
	j.change("running", nil)
	j.done, j.total, j.lastBytes = 0, 0, 0
	j.last = time.Now()
	m.mu.Unlock()
	s, err := m.pool.Get(j.conn)
	if err != nil {
		return err
	}
	if j.batch.direction == "download" {
		return j.copyNode(remoteDisk(s.SFTP), localDisk(), j.RemotePath, j.LocalPath, m.downloadLimiter, true)
	}
	return j.copyNode(localDisk(), remoteDisk(s.SFTP), j.LocalPath, j.RemotePath, m.uploadLimiter, true)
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
			j.cancel(errUserCancelled)
		}
		if d.ApplyToAll {
			b.policy = d.Action
		}
		if j.ctx.Err() == nil {
			j.change("running", nil)
		}
		m.mu.Unlock()
		return d.Action, j.ctx.Err()
	}
}

// control serializes commands within a batch. Never hold m.mu while draining workers.
func (m *Manager) control(ctx context.Context, p struct{ BatchID, ItemID, Action, ConnectionID string }) (any, error) {
	m.mu.Lock()
	b := m.batches[p.BatchID]
	m.mu.Unlock()
	if b == nil || p.ItemID != "" && b.items[p.ItemID] == nil {
		return nil, rpc.Invalid("Unknown batchId or itemId")
	}
	b.controls.Lock()
	defer b.controls.Unlock()
	var session *sshpool.Session
	if p.ConnectionID != "" && p.Action != "pause" {
		var e error
		session, e = m.pool.Get(p.ConnectionID)
		if e != nil {
			return nil, e
		}
	}
	var waiting []<-chan struct{}
	var clean []*job
	m.mu.Lock()
	if m.stopping {
		m.mu.Unlock()
		return nil, context.Canceled
	}
	for id, j := range b.items {
		if p.ItemID != "" && id != p.ItemID {
			continue
		}
		if session != nil && digest(session.Endpoint) != j.endpoint {
			m.mu.Unlock()
			return nil, rpc.Invalid("Connection belongs to another endpoint")
		}
		active := j.state == "running" || j.state == "queued" || j.state == "waiting_conflict"
		switch p.Action {
		case "pause", "cancel":
			if active {
				if p.Action == "pause" {
					j.cancel(errPaused)
				} else {
					j.cancel(errUserCancelled)
				}
				waiting = append(waiting, j.runDone)
			} else if p.Action == "cancel" && (j.state == "paused" || j.state == "failed") {
				if session != nil {
					j.conn = session.ID
				}
				clean = append(clean, j)
			}
		case "resume", "retry":
			if j.state == "paused" || j.state == "failed" || p.Action == "retry" && j.state == "cancelled" {
				if session != nil {
					j.conn = session.ID
				}
				j.resume = j.state != "cancelled"
				if !j.resume {
					j.done, j.total = 0, 0
				}
				j.reset()
				j.change("queued", nil)
				m.wg.Go(j.run)
			}
		default:
			m.mu.Unlock()
			return nil, rpc.Invalid("Unknown transfer action")
		}
	}
	m.mu.Unlock()
	for _, done := range waiting {
		<-done
	}
	var err error
	for _, j := range clean {
		if e := j.cleanup(); e != nil {
			err = errors.Join(err, e)
			continue
		}
		m.owners.CompareAndDelete(j.group()+j.endpoint, j)
		m.mu.Lock()
		j.change("cancelled", nil)
		m.mu.Unlock()
	}
	return rpc.M{"ok": true}, err
}

// Register exposes transfer submission, preview, control, conflict resolution and bandwidth settings.
func (m *Manager) Register(r *rpc.Router) {
	rpc.Bind(r, "transfer.setOptions", m.setOptions)
	rpc.Bind(r, "transfer.enqueue", m.enqueue)
	rpc.Bind(r, "transfer.resolveConflict", m.resolve)
	rpc.Bind(r, "transfer.control", m.control)
	rpc.Bind(r, "transfer.cleanupPartial", m.cleanupPartial)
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
