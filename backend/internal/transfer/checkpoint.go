package transfer

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path"
	"strings"
	"sync"
	"time"

	"sftp-ui/backend/internal/rpc"
	"sftp-ui/backend/internal/sftpfs"
)

// uploadSafetyWindow bounds both unconfirmed writes and the rollback after a disconnect.
const uploadSafetyWindow = 64 * 32 * 1024

type checkpointStore struct {
	dir    string
	memory *sync.Map
}

type checkpoint struct {
	paths
	Endpoint        string    `json:"endpoint"`
	Direction       string    `json:"direction"`
	TargetVersion   string    `json:"targetVersion,omitempty"`
	PartPath        string    `json:"partPath"`
	SourceSize      int64     `json:"sourceSize"`
	SourceMtimeUnix int64     `json:"sourceMtimeUnix"`
	SafeOffset      int64     `json:"safeOffset"`
	Published       bool      `json:"published,omitempty"`
	CleanPause      bool      `json:"cleanPause"`
	UpdatedAt       time.Time `json:"updatedAt"`
}

// digest names local records and same-directory parts without exposing source paths.
func digest(fields ...string) string {
	sum := sha256.Sum256([]byte(strings.Join(fields, "\x00")))
	return hex.EncodeToString(sum[:16])
}

// group associates every child with its queue entry even if the source tree changes.
func (j *job) group() string {
	return digest(j.hostKey, j.batch.direction, j.LocalPath, j.RemotePath) + "-"
}

// record identifies a node across sessions but never shares bytes between endpoints.
func (j *job) record(src, dst string, info os.FileInfo) (string, checkpoint) {
	key := j.group() + digest(j.endpoint, src, dst)
	c := checkpoint{Endpoint: j.endpoint, Direction: j.batch.direction, SourceSize: info.Size(), SourceMtimeUnix: info.ModTime().Unix()}
	c.LocalPath, c.RemotePath, c.IsDir = src, dst, info.IsDir()
	if c.Direction == "download" {
		c.LocalPath, c.RemotePath = dst, src
	}
	if !c.IsDir {
		c.PartPath = stagingPath(dst, key)
	}
	return key, c
}

// targetVersion prevents a prior overwrite decision from covering a newly created file.
func targetVersion(info os.FileInfo) string {
	if info == nil {
		return ""
	}
	if info.IsDir() {
		return "directory"
	}
	return fmt.Sprintf("%d:%d:%d", info.Mode(), info.Size(), info.ModTime().Unix())
}

// stagingPath keeps a partial on the same filesystem as its final destination.
func stagingPath(dst, key string) string {
	return path.Join(path.Dir(dst), ".sftpui-part-"+key)
}

// load treats an absent or damaged record as a cache miss.
func (s checkpointStore) load(key string) (checkpoint, error) {
	var c checkpoint
	if s.dir == "" {
		if value, ok := s.memory.Load(key); ok {
			c = value.(checkpoint)
		}
		return c, nil
	}
	data, err := os.ReadFile(path.Join(s.dir, key+".json"))
	if errors.Is(err, os.ErrNotExist) {
		return c, nil
	}
	if err != nil {
		return c, err
	}
	if json.Unmarshal(data, &c) != nil {
		return checkpoint{}, nil
	}
	return c, nil
}

// save replaces a complete local record atomically before data can be reused.
func (s checkpointStore) save(key string, c checkpoint) error {
	c.UpdatedAt = time.Now()
	if s.dir == "" {
		s.memory.Store(key, c)
		return nil
	}
	if err := os.MkdirAll(s.dir, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(s.dir, ".checkpoint-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err = errors.Join(json.NewEncoder(f).Encode(c), f.Close()); err != nil {
		return err
	}
	return os.Rename(f.Name(), path.Join(s.dir, key+".json"))
}

// forget removes the record once the destination has been published or discarded.
func (s checkpointStore) forget(key string) error {
	if s.dir == "" {
		s.memory.Delete(key)
		return nil
	}
	err := os.Remove(path.Join(s.dir, key+".json"))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

// keys lists only records belonging to a single queue item.
func (s checkpointStore) keys(prefix string) ([]string, error) {
	var keys []string
	if s.dir == "" {
		s.memory.Range(func(k, v any) bool {
			if strings.HasPrefix(k.(string), prefix) {
				keys = append(keys, k.(string))
			}
			return true
		})
		return keys, nil
	}
	entries, err := os.ReadDir(s.dir)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	for _, entry := range entries {
		if key, ok := strings.CutSuffix(entry.Name(), ".json"); ok && strings.HasPrefix(key, prefix) {
			keys = append(keys, key)
		}
	}
	return keys, nil
}

// offset trusts ordered downloads and explicitly drained uploads only.
func (c checkpoint) offset(next checkpoint, partSize, tolerance int64) int64 {
	delta := c.SourceMtimeUnix - next.SourceMtimeUnix
	if c.paths != next.paths || c.Direction != next.Direction || c.PartPath != next.PartPath ||
		c.SourceSize != next.SourceSize || delta < -tolerance || delta > tolerance || partSize <= 0 || partSize > next.SourceSize {
		return 0
	}
	if c.Direction == "download" || c.CleanPause && c.SafeOffset == partSize {
		return partSize
	}
	if c.SafeOffset > 0 {
		partSize = min(partSize, c.SafeOffset)
	}
	return max(0, partSize-uploadSafetyWindow)
}

// cleanup removes only known staging paths, including children no longer in the source.
func (j *job) cleanup() error {
	ownerKey := j.group() + j.endpoint
	if owner, ok := j.manager.owners.Load(ownerKey); ok && owner != j {
		// A newer submission for the same pair supersedes this item's partial.
		return nil
	}
	keys, err := j.records.keys(j.group())
	if err != nil || len(keys) == 0 {
		return err
	}
	d := localDisk()
	dst := j.LocalPath
	if j.batch.direction == "upload" {
		s, e := j.manager.pool.Get(j.conn)
		if e != nil {
			return e
		}
		d = remoteDisk(s.SFTP)
		dst = j.RemotePath
	}
	release, e := j.reserveContext(j.manager.ctx, dst)
	if e != nil {
		return e
	}
	defer release()
	if owner, ok := j.manager.owners.Load(ownerKey); ok && owner != j {
		return nil
	}
	for _, key := range keys {
		c, e := j.records.load(key)
		if e != nil {
			return e
		}
		if owner, ok := j.manager.owners.Load(j.group() + c.Endpoint); ok && owner != j {
			continue
		}
		if c.Direction != j.batch.direction || j.endpoint != "" && c.Endpoint != j.endpoint {
			continue
		}
		if e = j.discardPart(d, key, c); e != nil {
			return e
		}
	}
	return nil
}

// discardPart forgets a checkpoint only after its staging path is gone.
func (j *job) discardPart(d disk, key string, c checkpoint) error {
	if err := j.removePart(d, key, c); err != nil {
		return err
	}
	return j.records.forget(key)
}

// removePart validates the recorded path against the selected destination before deletion.
func (j *job) removePart(d disk, key string, c checkpoint) error {
	rootSource, dst := j.RemotePath, j.LocalPath
	if j.batch.direction == "upload" {
		rootSource, dst = j.LocalPath, j.RemotePath
	}
	source, target := c.LocalPath, c.RemotePath
	if c.Direction == "download" {
		source, target = target, source
	}
	if key != j.group()+digest(c.Endpoint, source, target) {
		return rpc.Invalid("Invalid checkpoint key")
	}
	if c.PartPath == "" {
		return nil
	}
	rootStage := stagingPath(dst, j.group()+digest(c.Endpoint, rootSource, dst))
	inside := target == dst || strings.HasPrefix(path.Clean(target), path.Clean(dst)+"/") || strings.HasPrefix(path.Clean(target), rootStage+"/")
	if c.PartPath != stagingPath(target, key) || !inside {
		return rpc.Invalid("Invalid checkpoint path")
	}
	if err := d.remove(c.PartPath); !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}

// finishTree removes abandoned parts before publication and returns records to retire on success.
func (j *job) finishTree(d disk, stage string) ([]string, error) {
	keys, err := j.records.keys(j.group())
	if err != nil {
		return nil, err
	}
	finished := keys[:0]
	for _, key := range keys {
		c, err := j.records.load(key)
		if err != nil {
			return nil, err
		}
		if c.Endpoint != j.endpoint {
			continue
		}
		if c.PartPath != "" && c.PartPath != stage {
			if err := j.removePart(d, key, c); err != nil {
				return nil, err
			}
		}
		finished = append(finished, key)
	}
	return finished, nil
}

// cleanupPartial discards a restored item that has no job in this process.
func (m *Manager) cleanupPartial(ctx context.Context, p struct {
	paths
	ConnectionID, Direction, HostKey string
}) (any, error) {
	if !sftpfs.ValidPath(p.LocalPath) || !sftpfs.ValidPath(p.RemotePath) || p.Direction != "upload" && p.Direction != "download" {
		return nil, rpc.Invalid("Expected direction and absolute paths")
	}
	j := job{
		paths: p.paths, batch: &batch{direction: p.Direction}, manager: m,
		conn: p.ConnectionID, hostKey: p.HostKey, records: checkpointStore{m.settings().CheckpointDir, &m.memory},
	}
	if p.ConnectionID != "" {
		s, e := m.pool.Get(p.ConnectionID)
		if e != nil {
			return nil, e
		}
		j.endpoint, j.hostKey = digest(s.Endpoint), s.HostKey
	}
	return rpc.M{"ok": true}, j.cleanup()
}
