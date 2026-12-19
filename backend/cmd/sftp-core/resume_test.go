package main

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/binary"
	"encoding/json"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
)

// transferRate meters both directions to make the interrupted interval observable.
func (p *peer) transferRate(rate int) {
	p.t.Helper()
	p.call("transfer.setRateLimit", object{"uploadBytesPerSec": rate, "downloadBytesPerSec": rate})
}

// waitBytes waits until a batch passes a specific cumulative byte count.
func (p *peer) waitBytes(batch string, threshold int64) object {
	p.t.Helper()
	for {
		event := p.event("transfer.progress", batch)
		if int64(event["transferredBytes"].(float64)) >= threshold {
			return event
		}
	}
}

// singlePart returns the only staging file beside the destination.
func singlePart(t *testing.T, dst string) string {
	t.Helper()
	paths, e := filepath.Glob(filepath.Join(filepath.Dir(dst), ".sftpui-part-*"))
	must(t, e)
	if len(paths) != 1 {
		t.Fatalf("expected one partial beside %s, got %v", dst, paths)
	}
	return paths[0]
}

// noPart checks the staging directory as well as the private checkpoint store.
func noPart(t *testing.T, dst, dir string) {
	t.Helper()
	matches, e := filepath.Glob(filepath.Join(filepath.Dir(dst), ".sftpui-part-*"))
	must(t, e)
	entries, e := os.ReadDir(dir)
	must(t, e)
	if len(matches)+len(entries) != 0 {
		t.Fatalf("left partials %v, records %v", matches, entries)
	}
}

// TestPauseResume verifies real slot release, exact clean offsets and byte-for-byte publication.
func TestPauseResume(t *testing.T) {
	for _, direction := range []string{"upload", "download"} {
		t.Run(direction, func(t *testing.T) {
			f, p := server(t), client(t)
			conn, dir := p.connect(f), t.TempDir()
			p.call("transfer.setOptions", object{"checkpointDir": dir, "maxConcurrentFiles": 1})
			p.transferRate(5 << 20)
			local, remote := t.TempDir(), f.root
			src, dst := local, remote
			if direction == "download" {
				src, dst = remote, local
			}
			data := strings.Repeat("0123456789abc", 500000)
			var items []object
			for _, name := range []string{"a", "b"} {
				writeFile(t, filepath.Join(src, name), data)
				items = append(items, object{"localPath": filepath.Join(local, name), "remotePath": filepath.Join(remote, name)})
			}
			batch := p.enqueue(conn, direction, "overwrite", items...)
			id := p.waitBytes(batch, 3<<20)["itemId"]
			p.call("transfer.control", object{"batchId": batch, "itemId": id, "action": "pause"})
			paused := p.receive(func(f frame) bool { return f.Method == "transfer.stateChanged" && f.Params["state"] == "paused" }).Params
			if paused["itemId"] != id {
				t.Fatal(paused)
			}
			// Only the sibling can make progress with a single available worker.
			p.receive(func(f frame) bool { return f.Method == "transfer.progress" && f.Params["itemId"] != id })
			p.transferRate(0)
			p.terminal(batch, "completed")
			part := singlePart(t, filepath.Join(dst, "a"))
			info, e := os.Stat(part)
			must(t, e)
			entries, e := os.ReadDir(dir)
			must(t, e)
			if len(entries) != 1 {
				t.Fatal(entries)
			}
			raw, e := os.ReadFile(filepath.Join(dir, entries[0].Name()))
			must(t, e)
			var record struct {
				SafeOffset int64
				CleanPause bool
			}
			must(t, json.Unmarshal(raw, &record))
			if !record.CleanPause || record.SafeOffset != info.Size() || info.Size() < 2<<20 {
				t.Fatal(record, info.Size())
			}
			p.call("transfer.control", object{"batchId": batch, "itemId": id, "action": "resume"})
			ev := p.receive(func(f frame) bool {
				return f.Method == "transfer.progress" && f.Params["itemId"] == id && f.Params["speedBytesPerSec"] == float64(0)
			}).Params
			if ev["transferredBytes"] != float64(info.Size()) {
				t.Fatal(ev)
			}
			p.terminal(batch, "completed")
			for _, name := range []string{"a", "b"} {
				content(t, filepath.Join(dst, name), data)
			}
			noPart(t, filepath.Join(dst, "a"), dir)
		})
	}
}

// TestReconnectResume drops a live SSH transport and corrupts the tail of its unclean upload.
func TestReconnectResume(t *testing.T) {
	f, p := server(t), client(t)
	id, dir := p.connect(f), t.TempDir()
	p.call("ssh.setPoolOptions", object{"keepAliveIdleSec": 0})
	p.call("transfer.setOptions", object{"checkpointDir": dir, "maxConcurrentFiles": 1})
	p.transferRate(5 << 20)
	local, remote := filepath.Join(t.TempDir(), "file"), filepath.Join(f.root, "file")
	data := strings.Repeat("contiguous-", 700000)
	writeFile(t, local, data)
	batch := p.enqueue(id, "upload", "overwrite", object{"localPath": local, "remotePath": remote})
	p.waitBytes(batch, 3<<20)
	p.call("ssh.disconnect", object{"connectionId": id})
	p.terminal(batch, "failed")
	part := singlePart(t, remote)
	info, e := os.Stat(part)
	must(t, e)
	if info.Size() <= 2<<20 {
		t.Fatal(info.Size())
	}
	file, e := os.OpenFile(part, os.O_WRONLY, 0)
	must(t, e)
	_, e = file.WriteAt(make([]byte, 1<<20), info.Size()-(1<<20))
	must(t, e)
	must(t, file.Close())
	next := p.connect(f)
	if next == id {
		t.Fatal("stale connection")
	}
	p.transferRate(0)
	p.call("transfer.control", object{"batchId": batch, "action": "resume", "connectionId": next})
	event := p.receive(func(f frame) bool {
		return f.Method == "transfer.progress" && f.Params["speedBytesPerSec"] == float64(0)
	}).Params
	if event["transferredBytes"] != float64(info.Size()-(2<<20)) {
		t.Fatal(event, info.Size())
	}
	p.terminal(batch, "completed")
	content(t, remote, data)
	noPart(t, remote, dir)
}

// TestRestartResume starts a new service after EOF while a recursive transfer is active.
func TestRestartResume(t *testing.T) {
	for _, direction := range []string{"upload", "download"} {
		t.Run(direction, func(t *testing.T) {
			f, p := server(t), client(t)
			dir := t.TempDir()
			options := object{"checkpointDir": dir, "maxConcurrentFiles": 1}
			p.call("transfer.setOptions", options)
			p.transferRate(4 << 20)
			local, remote := filepath.Join(t.TempDir(), "tree"), filepath.Join(f.root, "tree")
			src, dst := local, remote
			if direction == "download" {
				src, dst = remote, local
			}
			data := strings.Repeat("restart", 1000000)
			writeFile(t, filepath.Join(src, "nested", "data"), data)
			item := object{"localPath": local, "remotePath": remote, "isDir": true}
			batch := p.enqueue(p.connect(f), direction, "ask", item)
			p.waitBytes(batch, 3<<20)
			must(t, p.input.Close())
			for range p.frames {
			}
			target := filepath.Join(dst, "nested", "data")
			info, e := os.Stat(singlePart(t, target))
			must(t, e)
			second := client(t)
			options["compressFolderUpload"], options["archiveFolderDownload"] = true, true
			second.call("transfer.setOptions", options)
			batch = second.call("transfer.enqueue", object{"connectionId": second.connect(f), "direction": direction, "items": []object{item}, "resume": true})["batchId"].(string)
			progress := second.event("transfer.progress", batch)
			expected := info.Size()
			if direction == "upload" {
				expected -= 2 << 20
			}
			if expected <= 0 || progress["transferredBytes"] != float64(expected) {
				t.Fatal(progress, expected)
			}
			second.terminal(batch, "completed")
			content(t, target, data)
			noPart(t, target, dir)
			if f.folderCommands.Load() != 0 {
				t.Fatal("archive used during resume")
			}
		})
	}
}

// TestInvalidatedAndCancelledPartial exercises reset, failed cleanup and offline restored cleanup.
func TestInvalidatedAndCancelledPartial(t *testing.T) {
	for _, mode := range []string{"changed", "cancel", "failed", "offline", "superseded", "fresh"} {
		t.Run(mode, func(t *testing.T) {
			f, p := server(t), client(t)
			conn, dir := p.connect(f), t.TempDir()
			p.call("transfer.setOptions", object{"checkpointDir": dir, "maxConcurrentFiles": 1})
			p.transferRate(1 << 20)
			local, remote := filepath.Join(t.TempDir(), "dst"), filepath.Join(f.root, "src")
			item := object{"localPath": local, "remotePath": remote}
			data := strings.Repeat("original", 130000)
			writeFile(t, remote, data)
			batch := p.enqueue(conn, "download", "overwrite", item)
			p.waitBytes(batch, 1)
			control := func(action string) { p.call("transfer.control", object{"batchId": batch, "action": action}) }
			control("pause")
			part := singlePart(t, local)
			switch mode {
			case "changed", "fresh":
				p.transferRate(0)
				if mode == "changed" {
					data = strings.Repeat("updated", 120000)
					writeFile(t, remote, data)
					control("resume")
				} else {
					writeFile(t, part, "wrong prefix")
					batch = p.enqueue(conn, "download", "overwrite", item)
				}
				p.terminal(batch, "completed")
				content(t, local, data)
			case "offline", "superseded":
				must(t, p.input.Close())
				for range p.frames {
				}
				p = client(t)
				p.call("transfer.setOptions", object{"checkpointDir": dir, "maxConcurrentFiles": 1})
				if mode == "superseded" {
					p.transferRate(1 << 20)
					batch = p.enqueue(p.connect(f), "download", "overwrite", item)
					p.waitBytes(batch, 1)
					control("pause")
				}
				p.call("transfer.cleanupPartial", object{"localPath": local, "remotePath": remote, "direction": "download"})
				if mode == "superseded" {
					info, e := os.Stat(part)
					must(t, e)
					p.transferRate(0)
					control("resume")
					event := p.event("transfer.progress", batch)
					if info.Size() == 0 || event["transferredBytes"] != float64(info.Size()) || event["speedBytesPerSec"] != float64(0) {
						t.Fatal(event, info.Size())
					}
					p.terminal(batch, "completed")
					content(t, local, data)
				}
			default:
				if mode == "failed" {
					must(t, os.Remove(remote))
					control("resume")
					p.terminal(batch, "failed")
					singlePart(t, local)
				}
				control("cancel")
				p.terminal(batch, "cancelled")
			}
			noPart(t, local, dir)
		})
	}
}

// TestResumeDirectoryReplacement preserves the original file until a whole tree is ready.
func TestResumeDirectoryReplacement(t *testing.T) {
	f, p := server(t), client(t)
	conn, dir := p.connect(f), t.TempDir()
	p.call("transfer.setOptions", object{"checkpointDir": dir, "maxConcurrentFiles": 1})
	local, remote := t.TempDir(), filepath.Join(f.root, "target")
	data := strings.Repeat("replace", 200000)
	writeFile(t, filepath.Join(local, "file"), data)
	writeFile(t, remote, "old")
	for _, action := range []string{"cancel", "resume"} {
		p.transferRate(1 << 20)
		batch := p.enqueue(conn, "upload", "overwrite", object{"localPath": local, "remotePath": remote, "isDir": true})
		p.waitBytes(batch, 1)
		p.call("transfer.control", object{"batchId": batch, "action": "pause"})
		content(t, remote, "old")
		stage := singlePart(t, remote)
		singlePart(t, filepath.Join(stage, "file"))
		p.transferRate(0)
		p.call("transfer.control", object{"batchId": batch, "action": action})
		if action == "cancel" {
			p.terminal(batch, "cancelled")
			content(t, remote, "old")
		} else {
			p.terminal(batch, "completed")
			content(t, filepath.Join(remote, "file"), data)
		}
		noPart(t, remote, dir)
	}
}

// TestNewConflictOnResume discards the old partial for each decision that abandons it.
func TestNewConflictOnResume(t *testing.T) {
	for _, action := range []string{"cancel", "skip", "keep_both"} {
		t.Run(action, func(t *testing.T) {
			f, p := server(t), client(t)
			conn, dir := p.connect(f), t.TempDir()
			p.call("transfer.setOptions", object{"checkpointDir": dir, "maxConcurrentFiles": 1})
			local, remote := filepath.Join(t.TempDir(), "dst"), filepath.Join(f.root, "src")
			data := strings.Repeat("payload", 120000)
			writeFile(t, remote, data)
			p.transferRate(1 << 20)
			batch := p.enqueue(conn, "download", "ask", object{"localPath": local, "remotePath": remote})
			p.waitBytes(batch, 1)
			p.call("transfer.control", object{"batchId": batch, "action": "pause"})
			writeFile(t, local, "another application")
			p.transferRate(0)
			p.call("transfer.control", object{"batchId": batch, "action": "resume"})
			p.resolve(batch, action, false)
			p.terminal(batch, map[string]string{"cancel": "cancelled", "skip": "skipped", "keep_both": "completed"}[action])
			content(t, local, "another application")
			if action == "keep_both" {
				content(t, local+" (1)", data)
			}
			noPart(t, local, dir)
		})
	}
}

// TestResumeUnpublishedChild overwrites a matching old sibling that the paused job never reached.
func TestResumeUnpublishedChild(t *testing.T) {
	f, p := server(t), client(t)
	conn, dir := p.connect(f), t.TempDir()
	p.call("transfer.setOptions", object{"checkpointDir": dir, "maxConcurrentFiles": 1, "skipUnchanged": false})
	local, remote := t.TempDir(), filepath.Join(f.root, "tree")
	writeFile(t, filepath.Join(local, "0"), "published")
	writeFile(t, filepath.Join(local, "a"), strings.Repeat("a", 1<<20))
	src, dst := filepath.Join(local, "z"), filepath.Join(remote, "z")
	writeFile(t, src, "new")
	writeFile(t, dst, "old")
	stamp := time.Unix(1700000000, 0)
	must(t, os.Chtimes(src, stamp, stamp))
	must(t, os.Chtimes(dst, stamp, stamp))
	p.transferRate(1 << 20)
	batch := p.enqueue(conn, "upload", "overwrite", object{"localPath": local, "remotePath": remote, "isDir": true})
	p.waitBytes(batch, 1)
	p.call("transfer.control", object{"batchId": batch, "action": "pause"})
	content(t, dst, "old")
	published := filepath.Join(remote, "0")
	before, err := os.Stat(published)
	must(t, err)
	p.transferRate(0)
	p.call("transfer.control", object{"batchId": batch, "action": "resume"})
	p.terminal(batch, "completed")
	after, err := os.Stat(published)
	must(t, err)
	if !os.SameFile(before, after) {
		t.Fatal("already published child was retransferred")
	}
	content(t, dst, "new")
	noPart(t, dst, dir)
}

// TestAbandonedDirectoryParts removes deleted sources' parts in merged, resumed and restarted trees.
func TestAbandonedDirectoryParts(t *testing.T) {
	for _, mode := range []string{"merge", "replace", "fresh-upload", "fresh-download"} {
		t.Run(mode, func(t *testing.T) {
			f, p := server(t), client(t)
			conn, dir := p.connect(f), t.TempDir()
			p.call("transfer.setOptions", object{"checkpointDir": dir, "maxConcurrentFiles": 1})
			local, remote := filepath.Join(t.TempDir(), "tree"), filepath.Join(f.root, "tree")
			src, dst, direction := local, remote, "upload"
			if mode == "fresh-download" {
				src, dst, direction = remote, local, "download"
			}
			if mode != "merge" {
				writeFile(t, dst, "original")
			}
			writeFile(t, filepath.Join(src, "data"), strings.Repeat("x", 1<<20))
			item := object{"localPath": local, "remotePath": remote, "isDir": true}
			p.transferRate(1 << 20)
			batch := p.enqueue(conn, direction, "overwrite", item)
			p.waitBytes(batch, 1)
			p.call("transfer.control", object{"batchId": batch, "action": "pause"})
			stage := dst
			if mode != "merge" {
				stage = singlePart(t, dst)
			}
			singlePart(t, filepath.Join(stage, "data"))
			must(t, os.Remove(filepath.Join(src, "data")))
			writeFile(t, filepath.Join(src, "new"), "ready")
			p.transferRate(0)
			if strings.HasPrefix(mode, "fresh") {
				writeFile(t, filepath.Join(stage, "stale"), "obsolete")
				batch = p.enqueue(conn, direction, "overwrite", item)
			} else {
				p.call("transfer.control", object{"batchId": batch, "action": "resume"})
			}
			p.terminal(batch, "completed")
			content(t, filepath.Join(dst, "new"), "ready")
			entries, e := os.ReadDir(dst)
			must(t, e)
			if len(entries) != 1 {
				t.Fatal(entries)
			}
			noPart(t, dst, dir)
		})
	}
}

// missingWriteChannel leaves the first SFTP write unacknowledged while forwarding later packets.
type missingWriteChannel struct {
	ssh.Channel
	frame   bytes.Reader
	dropped bool
}

// Read filters one SSH_FXP_WRITE frame out of the SFTP byte stream.
func (ch *missingWriteChannel) Read(p []byte) (int, error) {
	for ch.frame.Len() == 0 {
		var header [4]byte
		if _, err := io.ReadFull(ch.Channel, header[:]); err != nil {
			return 0, err
		}
		frame := make([]byte, 4+binary.BigEndian.Uint32(header[:]))
		copy(frame, header[:])
		if _, err := io.ReadFull(ch.Channel, frame[4:]); err != nil {
			return 0, err
		}
		const fxpWrite = 6
		if !ch.dropped && frame[4] == fxpWrite {
			ch.dropped = true
			continue
		}
		ch.frame.Reset(frame)
	}
	return ch.frame.Read(p)
}

// interruptedServer drops the first write only on the initial connection, then accepts a normal retry.
func interruptedServer(t *testing.T) *fixture {
	t.Helper()
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	must(t, err)
	t.Cleanup(func() { listener.Close() })
	f := &fixture{root: t.TempDir(), port: listener.Addr().(*net.TCPAddr).Port, password: rand.Text()}
	_, key, err := ed25519.GenerateKey(rand.Reader)
	must(t, err)
	signer, err := ssh.NewSignerFromKey(key)
	must(t, err)
	cfg := &ssh.ServerConfig{NoClientAuth: true}
	cfg.AddHostKey(signer)
	go func() {
		for attempt := range 2 {
			raw, err := listener.Accept()
			if err != nil {
				return
			}
			conn, channels, requests, err := ssh.NewServerConn(raw, cfg)
			if err != nil {
				return
			}
			go ssh.DiscardRequests(requests)
			for incoming := range channels {
				ch, reqs, err := incoming.Accept()
				if err != nil {
					break
				}
				if attempt == 0 {
					ch = &missingWriteChannel{Channel: ch}
				}
				go f.session(ch, reqs)
			}
			conn.Close()
		}
	}()
	return f
}

// TestMissingFirstUploadPacket verifies that a hole at byte zero cannot escape the rollback window.
func TestMissingFirstUploadPacket(t *testing.T) {
	f, p := interruptedServer(t), client(t)
	conn, dir := p.connect(f), t.TempDir()
	p.call("ssh.setPoolOptions", object{"keepAliveIdleSec": 0})
	p.call("transfer.setOptions", object{"checkpointDir": dir, "maxConcurrentFiles": 1})
	local, remote := filepath.Join(t.TempDir(), "source"), filepath.Join(f.root, "target")
	data := strings.Repeat("nonzero-packet", 400000)
	writeFile(t, local, data)
	p.transferRate(4 << 20)
	batch := p.enqueue(conn, "upload", "overwrite", object{"localPath": local, "remotePath": remote})
	p.waitBytes(batch, 1<<20)
	part := singlePart(t, remote)
	const window = 2 << 20
	deadline := time.Now().Add(4 * time.Second)
	for {
		info, err := os.Stat(part)
		must(t, err)
		if info.Size() >= window {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("first window did not fill")
		}
		time.Sleep(10 * time.Millisecond)
	}
	// Allow later packets to overtake the missing one if the sender has no window boundary.
	time.Sleep(150 * time.Millisecond)
	p.call("ssh.disconnect", object{"connectionId": conn})
	p.terminal(batch, "failed")
	partial, err := os.ReadFile(part)
	must(t, err)
	if len(partial) != window || !bytes.Equal(partial[:32<<10], make([]byte, 32<<10)) || string(partial[32<<10:]) != data[32<<10:window] {
		t.Fatalf("unexpected first window with missing packet: %d bytes", len(partial))
	}
	p.transferRate(0)
	p.call("transfer.control", object{"batchId": batch, "action": "resume", "connectionId": p.connect(f)})
	p.terminal(batch, "completed")
	content(t, remote, data)
	noPart(t, remote, dir)
}
