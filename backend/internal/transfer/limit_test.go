package transfer

import (
	"bytes"
	"context"
	"io"
	"sync"
	"testing"
	"time"
)

// TestSharedBandwidth verifies concurrent streams share one directional budget.
func TestSharedBandwidth(t *testing.T) {
	limit := newBandwidth()
	limit.set(20000)
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	start := time.Now()
	var wg sync.WaitGroup
	for range 2 {
		wg.Go(func() {
			if _, err := copyStream(ctx, bytes.NewReader(make([]byte, 4000)), io.Discard, 4000, limit, ctx.Err, func(int) {}); err != nil {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	if elapsed := time.Since(start); elapsed < 290*time.Millisecond {
		t.Fatalf("two streams exceeded the shared budget in %v", elapsed)
	}
}

// TestUnlimitedAllowance verifies live changes preserve the full buffer fast path.
func TestUnlimitedAllowance(t *testing.T) {
	limit := newBandwidth()
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	for _, value := range []int64{0, 1000, 0} {
		limit.set(value)
		n, err := limit.acquire(ctx, 4*chunk)
		if err != nil || value == 0 && n != 4*chunk || value != 0 && n != 100 {
			t.Fatalf("rate %d: %d bytes, %v", value, n, err)
		}
	}
	cancel()
	if _, err := limit.acquire(ctx, chunk); err != context.Canceled {
		t.Fatal(err)
	}
}
