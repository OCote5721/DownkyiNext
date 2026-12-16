package download

import (
	"context"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Keep submissions sequential. A single background worker can estimate the
// remaining streams without waiting for aria2 to start each one.
func (s *Service) fetchAriaStreams(ctx context.Context, work string, streams []stream, external External, progress func(Progress)) (int64, error) {
	type part struct {
		size     int64
		measured bool
	}
	parts := make([]part, len(streams))
	var mu sync.Mutex
	var done, current int64
	var active int
	var resume chan<- struct{}
	publish := func() {
		if progress == nil {
			return
		}
		p := Progress{Stage: "downloading", Bytes: done + current, ResumeAria: resume}
		for _, part := range parts {
			if part.size <= 0 {
				p.Total = 0
				p.Estimated = false
				break
			}
			p.Total += part.size
			p.Estimated = p.Estimated || !part.measured
		}
		progress(p)
	}
	probeCtx, cancel := context.WithCancel(ctx)
	finished := make(chan struct{})
	defer func() { cancel(); <-finished }()
	go func() {
		defer close(finished)
		if progress == nil {
			return
		}
		for i := 1; i < len(streams) && probeCtx.Err() == nil; i++ {
			mu.Lock()
			skip := i <= active
			mu.Unlock()
			if skip {
				continue
			}
			stream := streams[i]
			dest := filepath.Join(work, stream.name)
			var checkpoint transferCheckpoint
			var size int64
			if readJSON(dest+".json", &checkpoint) == nil && checkpoint.Key == stream.key && checkpoint.Finished {
				if info, err := os.Stat(dest); err == nil && info.Size() == checkpoint.Total && info.ModTime().UnixNano() == checkpoint.WriteTime {
					size = checkpoint.Total
				}
			}
			measured := size > 0
			if !measured {
				size = s.probeAriaLength(probeCtx, stream.addresses)
			}
			mu.Lock()
			if i > active && size > 0 && probeCtx.Err() == nil {
				parts[i] = part{size, measured}
				if parts[active].measured {
					publish()
				}
			}
			mu.Unlock()
		}
	}()
	for i, stream := range streams {
		if ctx.Err() != nil {
			return 0, ctx.Err()
		}
		var paused func(chan<- struct{})
		if progress != nil {
			paused = func(signal chan<- struct{}) {
				mu.Lock()
				defer mu.Unlock()
				resume = signal
				publish()
			}
		}
		err := s.ariaStream(ctx, external, filepath.Join(work, stream.name), stream, func(n, total int64) {
			mu.Lock()
			defer mu.Unlock()
			current = n
			if total > 0 {
				parts[i] = part{total, true}
			}
			publish()
		}, paused)
		if err != nil {
			return 0, err
		}
		mu.Lock()
		done += current
		current = 0
		active++
		mu.Unlock()
	}
	return done, nil
}

func (s *Service) probeAriaLength(ctx context.Context, addresses []string) int64 {
	ctx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	for _, address := range addresses {
		for _, method := range []string{http.MethodHead, http.MethodGet} {
			req, err := http.NewRequestWithContext(ctx, method, address, nil)
			if err != nil {
				break
			}
			req.Header.Set("User-Agent", s.resolvedUserAgent())
			req.Header.Set("Referer", referer)
			req.Header.Set("Accept-Encoding", "identity")
			if method == http.MethodGet {
				req.Header.Set("Range", "bytes=0-0")
			}
			resp, err := s.media.Do(req)
			if err != nil {
				continue
			}
			resp.Body.Close()
			if encoding := resp.Header.Get("Content-Encoding"); encoding != "" && !strings.EqualFold(encoding, "identity") {
				continue
			}
			if resp.StatusCode == http.StatusOK && resp.ContentLength > 0 {
				return resp.ContentLength
			}
			if method == http.MethodGet && resp.StatusCode == http.StatusPartialContent {
				if raw, ok := strings.CutPrefix(resp.Header.Get("Content-Range"), "bytes 0-0/"); ok {
					if length, err := strconv.ParseInt(raw, 10, 64); err == nil && length > 0 {
						return length
					}
				}
			}
		}
	}
	return 0
}
