package download

import (
	"context"
	"io"
	"sync/atomic"
	"time"
)

// All built-in media readers share one clock. The token serializes pacing,
// never network I/O. Changing the rate releases both the holder and waiters.
type mediaLimit struct {
	rate    int64
	turn    chan struct{}
	changed chan struct{}
	next    time.Time // protected by turn
}

func (s *Service) setMediaLimit(kib int) {
	rate := int64(kib) * 1024
	current := s.limit.Load()
	if current == nil && rate == 0 || current != nil && current.rate == rate {
		return
	}
	var next *mediaLimit
	if rate > 0 {
		next = &mediaLimit{rate: rate, turn: make(chan struct{}, 1), changed: make(chan struct{})}
	}
	if old := s.limit.Swap(next); old != nil {
		close(old.changed)
	}
}

func (l *mediaLimit) wait(ctx context.Context, n int) error {
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-l.changed:
		return nil
	case l.turn <- struct{}{}:
	}
	defer func() { <-l.turn }()
	now := time.Now()
	// Compensate for scheduler jitter, without banking unused bandwidth.
	if l.next.IsZero() || now.Sub(l.next) > 20*time.Millisecond {
		l.next = now
	}
	l.next = l.next.Add(time.Duration(int64(n) * int64(time.Second) / l.rate))
	if delay := time.Until(l.next); delay > 0 {
		timer := time.NewTimer(delay)
		defer timer.Stop()
		select {
		case <-ctx.Done():
			l.next = time.Time{}
			return ctx.Err()
		case <-l.changed:
		case <-timer.C:
		}
	}
	return ctx.Err()
}

type mediaReader struct {
	ctx   context.Context
	body  io.Reader
	limit *atomic.Pointer[mediaLimit]
	idle  *time.Timer
}

func (r *mediaReader) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	limit := r.limit.Load()
	if limit != nil {
		// Small quanta keep low rates responsive even with parallel DASH streams.
		p = p[:min(len(p), int(limit.rate/25))]
	}
	r.idle.Reset(30 * time.Second)
	n, err := r.body.Read(p)
	r.idle.Stop() // throttling is not a network stall
	if n > 0 && limit != nil {
		if waitErr := limit.wait(r.ctx, n); waitErr != nil {
			return 0, waitErr
		}
	}
	return n, err
}
