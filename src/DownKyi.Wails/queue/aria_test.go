package queue

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"

	"downkyinext.local/app/download"
)

func TestAriaTotalSurvivesInterruption(t *testing.T) {
	dir := t.TempDir()
	const id = "AAAAAAAAAAAAAAAAAAAAAAAAAA"
	q := Open(dir, nil)
	q.state.Jobs = []Job{{ID: id, Status: Running}}
	q.workers[id] = &worker{}
	for _, sample := range []struct {
		total       int64
		estimate    bool
		want        int64
		approximate bool
	}{
		{100, true, 100, true}, {0, false, 100, true}, {120, false, 120, false}, {90, true, 120, false}, {0, false, 120, false}, {125, false, 125, false},
	} {
		q.progress(id, download.Progress{Stage: "downloading", Bytes: 25, Total: sample.total, Estimated: sample.estimate})
		// Read from disk without calling Close, as after a crash.
		state := Open(dir, nil).Snapshot()
		if len(state.Jobs) != 1 || state.Jobs[0].Total != sample.want || state.Jobs[0].Estimated != sample.approximate || state.Jobs[0].Status != Paused {
			t.Fatalf("sample %+v: %+v", sample, state)
		}
	}
}

func TestAriaCancelAfterRestart(t *testing.T) {
	var connected atomic.Bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !connected.Load() {
			w.WriteHeader(503)
			return
		}
		w.WriteHeader(400)
		fmt.Fprint(w, `{"id":"downkyi","error":{"message":"GID 0123456789abcdef is not found"}}`)
	}))
	defer server.Close()
	dir := t.TempDir()
	q := Open(dir, nil)
	const id = "AAAAAAAAAAAAAAAAAAAAAAAAAA"
	job := Job{ID: id, Status: Paused, Request: download.Request{External: download.External{Endpoint: server.URL}}}
	q.state.Jobs = []Job{job}
	work := q.work(job)
	if err := os.MkdirAll(work, 0700); err != nil {
		t.Fatal(err)
	}
	marker := filepath.Join(work, "video.aria.json")
	if err := os.WriteFile(marker, []byte(`{"GID":"0123456789abcdef"}`), 0600); err != nil {
		t.Fatal(err)
	}
	if err := q.Act(id, "cancel"); err == nil {
		t.Fatal("unexpected cancel")
	}
	q = Open(dir, nil)
	if _, err := os.Stat(marker); err != nil || q.Snapshot().Jobs[0].Status != cancelPending {
		t.Fatal("lost pending cancel or GID")
	}
	connected.Store(true)
	if err := q.Act(id, "cancel"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(work); !os.IsNotExist(err) || Open(dir, nil).Snapshot().Jobs[0].Status != Canceled {
		t.Fatal("cancel not confirmed")
	}
}
