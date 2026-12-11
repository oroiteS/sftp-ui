package transfer

import (
	"context"
	"sync"
	"sync/atomic"
	"time"

	"golang.org/x/time/rate"
)

const chunk = 32 * 1024

type bandwidth struct {
	limited atomic.Bool
	mu      sync.Mutex
	limiter *rate.Limiter
	changed chan struct{}
}

// newBandwidth creates one shared directional token bucket.
func newBandwidth() *bandwidth {
	return &bandwidth{limiter: rate.NewLimiter(rate.Inf, chunk), changed: make(chan struct{})}
}

// set wakes pending reservations and updates the common bucket in place.
func (b *bandwidth) set(n int64) {
	b.mu.Lock()
	defer b.mu.Unlock()
	limit := rate.Inf
	burst := chunk
	if n > 0 {
		limit = rate.Limit(n)
		burst = int(max(1, min(int64(chunk), n/10)))
	}
	b.limiter.SetLimit(limit)
	b.limiter.SetBurst(burst)
	b.limited.Store(n != 0)
	close(b.changed)
	b.changed = make(chan struct{})
}

// acquire waits for a bounded portion of a buffer, recomputing on live rate changes.
func (b *bandwidth) acquire(ctx context.Context, n int) (int, error) {
	for {
		if e := ctx.Err(); e != nil {
			return 0, e
		}
		if !b.limited.Load() {
			return n, nil
		}
		b.mu.Lock()
		count := min(n, b.limiter.Burst())
		changed := b.changed
		// Only consume immediately available tokens so a rate change never inherits outstanding reservations.
		now := time.Now()
		if b.limiter.AllowN(now, count) {
			b.mu.Unlock()
			return count, nil
		}
		delay := time.Duration(float64(time.Second) * (float64(count) - b.limiter.TokensAt(now)) / float64(b.limiter.Limit()))
		b.mu.Unlock()
		timer := time.NewTimer(max(delay, time.Millisecond))
		select {
		case <-ctx.Done():
			timer.Stop()
			return 0, ctx.Err()
		case <-changed:
			timer.Stop()
		case <-timer.C:
		}
	}
}
