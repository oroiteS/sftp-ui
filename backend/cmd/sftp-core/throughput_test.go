package main

import (
	"bytes"
	"crypto/rand"
	"net"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

type reply struct {
	data []byte
	due  time.Time
}
type delayedConn struct {
	net.Conn
	lag     time.Duration
	replies chan reply
	stopped chan struct{}
	once    sync.Once
}

// delayReplies holds server-to-client bytes for a fixed delay while subsequent SSH packets can enter the link.
func delayReplies(conn net.Conn, lag time.Duration) net.Conn {
	d := &delayedConn{Conn: conn, lag: lag, replies: make(chan reply, 256), stopped: make(chan struct{})}
	go func() {
		for {
			select {
			case <-d.stopped:
				return
			case packet := <-d.replies:
				time.Sleep(time.Until(packet.due))
				if _, err := conn.Write(packet.data); err != nil {
					d.Close()
					return
				}
			}
		}
	}()
	return d
}

// Write queues an independent delivery time for each write, preserving byte order.
func (d *delayedConn) Write(p []byte) (int, error) {
	packet := reply{bytes.Clone(p), time.Now().Add(d.lag)}
	select {
	case <-d.stopped:
		return 0, net.ErrClosed
	case d.replies <- packet:
		return len(p), nil
	}
}

// Close unblocks both ends when the fixture's SSH connection shuts down.
func (d *delayedConn) Close() error {
	d.once.Do(func() { close(d.stopped); d.Conn.Close() })
	return nil
}

// TestPipelinedThroughput times production RPCs with a 10 ms reply delay and verifies all transferred bytes.
func TestPipelinedThroughput(t *testing.T) {
	const rtt = 10 * time.Millisecond
	const size = 8 << 20
	ceiling := (32.0 / 1024) / rtt.Seconds()
	f := server(t, rtt)
	p := client(t)
	id := p.connect(f)
	local := filepath.Join(t.TempDir(), "payload")
	remote := filepath.Join(f.root, "payload")
	payload := make([]byte, size)
	if _, err := rand.Read(payload); err != nil {
		t.Fatal(err)
	}
	must(t, os.WriteFile(local, payload, 0600))
	for _, direction := range []string{"upload", "download", "preview"} {
		dest := remote
		start := time.Now()
		if direction == "preview" {
			result := p.call("transfer.downloadPreview", object{"connectionId": id, "remotePath": remote, "cacheDir": t.TempDir()})
			dest = result["localPath"].(string)
			if result["size"] != float64(size) {
				t.Fatal(result)
			}
		} else {
			if direction == "download" {
				local = filepath.Join(t.TempDir(), "received")
				dest = local
			}
			batch := p.enqueue(id, direction, "overwrite", object{"localPath": local, "remotePath": remote})
			state := p.terminal(batch, "completed")
			if state["transferredBytes"] != float64(size) || state["totalBytes"] != float64(size) {
				t.Fatal(state)
			}
		}
		elapsed := time.Since(start)
		rate := size / (1024.0 * 1024) / elapsed.Seconds()
		actual, err := os.ReadFile(dest)
		must(t, err)
		if !bytes.Equal(actual, payload) {
			t.Fatalf("%s content mismatch", direction)
		}
		t.Logf("%s: 8 MiB over %v simulated RTT in %.3f s = %.2f MiB/s (%.2fx single-packet ceiling %.3f MiB/s)", direction, rtt, elapsed.Seconds(), rate, rate/ceiling, ceiling)
		if rate < 3*ceiling {
			t.Fatalf("%s throughput below three times single-packet ceiling", direction)
		}
	}
}
