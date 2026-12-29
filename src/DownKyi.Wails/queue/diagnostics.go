package queue

import (
	"context"
	"errors"
	"io"
	"io/fs"
	"net"
	"slices"
	"strings"
	"time"

	"downkyinext.local/app/download"
)

// Diagnostics is a separate allowlist. Never serialize jobs, settings or raw errors.
type Diagnostics struct {
	Parallel     int               `json:"parallel"`
	LimitKiB     int               `json:"builtInLimitKiB"`
	Proxy        bool              `json:"proxyEnabled"`
	Aria2        bool              `json:"aria2Selected"`
	StorageError bool              `json:"queueStorageError"`
	Counts       map[string]int    `json:"tasksByStatus"`
	Events       []DiagnosticEvent `json:"events"`
}

type DiagnosticEvent struct {
	At     time.Time `json:"at"`
	Run    int       `json:"run,omitempty"` // process-local sequence, unrelated to job or video IDs
	Action string    `json:"action"`
	download.FailureInfo
}

func errorKind(err error) string {
	var network net.Error
	switch {
	case err == nil:
		return ""
	case errors.Is(err, context.Canceled):
		return "canceled"
	case errors.Is(err, context.DeadlineExceeded):
		return "timeout"
	case errors.Is(err, fs.ErrPermission):
		return "permission"
	case errors.Is(err, fs.ErrNotExist):
		return "missing-file"
	case errors.Is(err, io.ErrUnexpectedEOF):
		return "incomplete"
	case errors.As(err, &network):
		return "network"
	case strings.Contains(err.Error(), "FFmpeg"):
		return "ffmpeg"
	case strings.Contains(err.Error(), "Aria2"):
		return "aria2"
	default:
		return "other"
	}
}

func (q *Queue) RecordOperation(action string, err error) {
	q.mu.Lock()
	defer q.mu.Unlock()
	q.record(0, action, err)
}

// Must be called with q.mu held. Capture transitions, never progress ticks.
func (q *Queue) record(run int, action string, err error) {
	switch action {
	case "preview", "playback", "test-aria2", "updates", "save-queue", "start-built-in", "start-aria2",
		"resolving", "downloading", "attachments", "muxing", "publishing", Paused, Failed, Canceled, Completed, cancelPending:
	default:
		return
	}
	const capacity = 100
	if len(q.events) == capacity {
		q.events = q.events[1:]
	}
	info := download.FailureDetails(err)
	if info.Failure == "" {
		info.Failure = errorKind(err)
	}
	q.events = append(q.events, DiagnosticEvent{At: time.Now().UTC().Truncate(time.Second), Run: run, Action: action, FailureInfo: info})
}

func (q *Queue) Diagnostics() Diagnostics {
	q.mu.Lock()
	defer q.mu.Unlock()
	s := q.state.Settings
	d := Diagnostics{Parallel: s.Parallel, LimitKiB: s.Network.SpeedKiB, Proxy: s.Network.ProxyURL != "", Aria2: s.Engine == "aria2",
		StorageError: q.state.Error != "", Counts: make(map[string]int), Events: slices.Clone(q.events)}
	for _, job := range q.state.Jobs {
		switch job.Status {
		case Waiting, Running, Paused, Failed, Canceled, Completed, stopping, cancelPending:
			d.Counts[job.Status]++
		}
	}
	return d
}
