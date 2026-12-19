package transfer

import (
	"context"

	"sftp-ui/backend/internal/rpc"
)

type engineOptions struct {
	CheckpointDir         string `json:"checkpointDir,omitempty"`
	MaxConcurrentFiles    int    `json:"maxConcurrentFiles"`
	SkipUnchanged         bool   `json:"skipUnchanged"`
	MtimeToleranceSec     int64  `json:"mtimeToleranceSec"`
	CompressFolderUpload  bool   `json:"compressFolderUpload"`
	ArchiveFolderDownload bool   `json:"archiveFolderDownload"`
}

// setOptions updates future scheduling and metadata decisions for all running batches.
func (m *Manager) setOptions(ctx context.Context, p engineOptions) (any, error) {
	if p.MaxConcurrentFiles < 1 || p.MaxConcurrentFiles > 12 || p.MtimeToleranceSec < 0 || p.MtimeToleranceSec > 60 {
		return nil, rpc.Invalid("Expected maxConcurrentFiles 1–12 and mtimeToleranceSec 0–60")
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	m.options = p
	m.notifySlots()
	return p, nil
}

// settings snapshots options for one filesystem decision.
func (m *Manager) settings() engineOptions { m.mu.Lock(); defer m.mu.Unlock(); return m.options }

// notifySlots wakes schedulers after capacity changes while the manager lock is held.
func (m *Manager) notifySlots() { close(m.changed); m.changed = make(chan struct{}) }

// trySlot reserves one file worker or returns a notification for the next capacity change.
func (j *job) trySlot() (bool, <-chan struct{}) {
	m := j.manager
	m.mu.Lock()
	defer m.mu.Unlock()
	if j.batch.active >= m.options.MaxConcurrentFiles {
		return false, m.changed
	}
	j.batch.active++
	return true, nil
}

// takeSlot waits for a top-level item's inline worker.
func (j *job) takeSlot() error {
	for {
		ok, wake := j.trySlot()
		if ok {
			return nil
		}
		select {
		case <-j.ctx.Done():
			return j.ctx.Err()
		case <-wake:
		}
	}
}

// releaseSlot returns one inline or background worker to this batch.
func (j *job) releaseSlot() {
	m := j.manager
	m.mu.Lock()
	defer m.mu.Unlock()
	j.batch.active--
	m.notifySlots()
}
