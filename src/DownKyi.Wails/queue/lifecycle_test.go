package queue

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"downkyinext.local/app/download"
)

func TestBatchCancelDuringRPCFailure(t *testing.T) {
	entered, release := make(chan struct{}, 1), make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		entered <- struct{}{}
		<-release
		w.WriteHeader(503)
	}))
	defer server.Close()
	unblock := func() {
		select {
		case <-release:
		default:
			close(release)
		}
	}
	defer unblock()
	dir := t.TempDir()
	q := Open(dir, nil)
	ext := Job{ID: strings.Repeat("A", 26), Status: Paused, Request: download.Request{External: download.External{Endpoint: server.URL}}}
	local := Job{ID: strings.Repeat("B", 26), Status: Paused}
	q.state.Jobs = []Job{ext, local}
	path := q.work(ext)
	if err := os.MkdirAll(path, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(path, "track.aria.json"), []byte(`{"GID":"0123456789abcdef"}`), 0600); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- q.ActAll("cancel") }()
	select {
	case <-entered:
	case <-time.After(2 * time.Second):
		t.Fatal("no RPC")
	}
	// Recovery must see the whole batch even before external confirmation.
	disk := Open(dir, nil).Snapshot()
	if len(disk.Jobs) != 2 || disk.Jobs[0].Status != cancelPending || disk.Jobs[1].Status != Canceled {
		t.Errorf("incomplete batch: %+v", disk.Jobs)
	}
	live := make(chan Snapshot, 1)
	go func() { live <- q.Snapshot() }()
	select {
	case state := <-live:
		if state.Jobs[1].Status != Canceled {
			t.Error("local job still active")
		}
	case <-time.After(time.Second):
		t.Error("RPC blocks the queue")
	}
	unblock()
	if err := <-done; err == nil {
		t.Fatal("missing RPC error")
	}
	after := Open(dir, nil).Snapshot().Jobs
	if after[0].Status != cancelPending || after[1].Status != Canceled {
		t.Fatal("lost cancellation")
	}
	if _, err := os.Stat(path); err != nil {
		t.Fatal("lost unconfirmed files")
	}
}

func TestQueueAbruptExit(t *testing.T) {
	const key = "DOWNKYI_TEST_EXIT_PROFILE"
	if dir := os.Getenv(key); dir != "" {
		q := Open(dir, testRunner(func(ctx context.Context, _ download.Request, path string, report func(download.Progress)) (download.Result, error) {
			report(download.Progress{Stage: "downloading", Bytes: 1, Total: 100})
			report(download.Progress{Stage: "downloading", Bytes: 85, Total: 100})
			report(download.Progress{Stage: "muxing", Bytes: 100, Total: 100})
			os.Exit(23) // No Close or deferred cleanup.
			return download.Result{}, nil
		}))
		q.state.Settings.Parallel = 1
		video := download.Video{AID: 1, Parts: []download.Part{{Page: 1, CID: 1}, {Page: 2, CID: 2}}}
		if _, err := q.Enqueue(video, "av1", dir, []int{1, 2}, nil, false); err != nil {
			t.Fatal(err)
		}
		q.finished.Wait()
		t.Fatal("expected abrupt exit")
	}
	dir := t.TempDir()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestQueueAbruptExit$")
	cmd.Env = append(os.Environ(), key+"="+dir)
	output, err := cmd.CombinedOutput()
	var exit *exec.ExitError
	if !errors.As(err, &exit) || exit.ExitCode() != 23 {
		t.Fatalf("worker exit: %v %s", err, output)
	}
	jobs := Open(dir, nil).Snapshot().Jobs
	if len(jobs) != 2 || jobs[1].Bytes != 100 || jobs[1].Total != 100 {
		t.Fatalf("lost progress: %+v", jobs)
	}
	for _, j := range jobs {
		if j.Status != Paused || j.Stage != "" || j.Speed != 0 {
			t.Fatalf("stale activity: %+v", j)
		}
	}
}

func TestQueueParallelActions(t *testing.T) {
	dir := t.TempDir()
	started := make(chan string, 6)
	runner := testRunner(func(ctx context.Context, _ download.Request, path string, report func(download.Progress)) (download.Result, error) {
		started <- filepath.Base(path)
		<-ctx.Done()
		report(download.Progress{Stage: "downloading", Bytes: 999, Total: 999})
		return download.Result{}, ctx.Err()
	})
	q := Open(dir, runner)
	defer q.Close()
	q.state.Settings.Parallel = 2
	video := download.Video{AID: 1, Parts: []download.Part{{Page: 1, CID: 1}, {Page: 2, CID: 2}, {Page: 3, CID: 3}}}
	if _, err := q.Enqueue(video, "av1", dir, []int{1, 2, 3}, nil, false); err != nil {
		t.Fatal(err)
	}
	first, second := awaitStart(t, started), awaitStart(t, started)
	jobs := q.Snapshot().Jobs
	if first == second || jobs[0].Status != Waiting || jobs[1].Status != Running || jobs[2].Status != Running {
		t.Fatal("incorrect parallelism")
	}
	if err := q.Act(first, "pause"); err != nil {
		t.Fatal(err)
	}
	if id := awaitStart(t, started); id != jobs[0].ID {
		t.Fatal("wrong waiting task started")
	}
	if err := q.ActAll("pause"); err != nil {
		t.Fatal(err)
	}
	q.finished.Wait()
	for _, j := range q.Snapshot().Jobs {
		if j.Status != Paused || j.Bytes != 0 {
			t.Fatalf("late progress changed paused job: %+v", j)
		}
	}
	if err := q.ActAll("resume"); err != nil {
		t.Fatal(err)
	}
	awaitStart(t, started)
	awaitStart(t, started)
	if err := q.ActAll("cancel"); err != nil {
		t.Fatal(err)
	}
	q.finished.Wait()
	for _, j := range Open(dir, nil).Snapshot().Jobs {
		if j.Status != Canceled || j.Stage != "" || j.Speed != 0 {
			t.Fatalf("bad cancel: %+v", j)
		}
	}
	if len(started) != 0 {
		t.Fatal("waiting task started during cancellation")
	}
}

func TestPausedWaitingJobKeepsItsPlaceUntilResume(t *testing.T) {
	profile := t.TempDir()
	first, waiting := strings.Repeat("A", 26), strings.Repeat("B", 26)
	started := make(chan string, 3)
	q := Open(profile, testRunner(func(ctx context.Context, _ download.Request, work string, _ func(download.Progress)) (download.Result, error) {
		started <- filepath.Base(work)
		if filepath.Base(work) == first {
			<-ctx.Done()
			return download.Result{}, ctx.Err()
		}
		return download.Result{}, nil
	}))
	defer q.Close()
	q.state.Settings.Parallel = 1
	q.state.Jobs = []Job{{ID: waiting, Status: Waiting}, {ID: first, Status: Waiting}}
	if err := q.Act(waiting, "pause"); err != nil {
		t.Fatal(err)
	}
	if awaitStart(t, started) != first {
		t.Fatal("paused waiting job started")
	}
	if err := q.Act(first, "pause"); err != nil {
		t.Fatal(err)
	}
	q.finished.Wait()
	if len(started) != 0 || q.Snapshot().Jobs[0].Status != Paused {
		t.Fatal("freeing a slot started a paused job")
	}
	if err := q.Act(waiting, "resume"); err != nil {
		t.Fatal(err)
	}
	q.finished.Wait()
	if awaitStart(t, started) != waiting || len(started) != 0 {
		t.Fatal("resume did not start the selected job exactly once")
	}
	jobs := Open(profile, nil).Snapshot().Jobs
	if len(jobs) != 2 || jobs[0].Status != Completed || jobs[1].Status != Paused {
		t.Fatalf("wrong persisted states: %+v", jobs)
	}
}

func TestChangeDirectoryRetriesOnlyFailedJob(t *testing.T) {
	profile, oldDir, newDir := t.TempDir(), t.TempDir(), t.TempDir()
	id, other := strings.Repeat("A", 26), strings.Repeat("B", 26)
	work := filepath.Join(profile, "custom", id)
	q := Open(profile, testRunner(func(_ context.Context, req download.Request, path string, _ func(download.Progress)) (download.Result, error) {
		if path != work || req.Directory != newDir || req.ExpectedCID != 42 {
			t.Errorf("unexpected retry: %q %+v", path, req)
		}
		output := filepath.Join(req.Directory, "成品.mp4")
		return download.Result{Path: output}, os.WriteFile(output, []byte("new"), 0600)
	}))
	defer q.Close()
	q.state.Jobs = []Job{
		{ID: id, Title: "同名", CID: 42, Work: work, Status: Failed, Error: "save failed", Request: download.Request{Directory: oldDir}},
		{ID: other, Title: "同名", Status: Paused, Request: download.Request{Directory: oldDir}},
	}
	if err := q.ChangeDirectory(other, newDir); err == nil {
		t.Fatal("paused job accepted a retry")
	}
	if err := q.ChangeDirectory(id, newDir); err != nil {
		t.Fatal(err)
	}
	q.finished.Wait()
	jobs := Open(profile, nil).Snapshot().Jobs
	if len(jobs) != 2 || jobs[0].ID != id || jobs[0].Status != Completed || jobs[0].Error != "" ||
		jobs[0].Request.Directory != newDir || jobs[1].Status != Paused || jobs[1].Request.Directory != oldDir {
		t.Fatalf("unexpected jobs after retry: %+v", jobs)
	}
	if data, err := os.ReadFile(jobs[0].Result.Path); err != nil || string(data) != "new" {
		t.Fatalf("missing output: %v", err)
	}
}

func TestQueueProgressCheckpoint(t *testing.T) {
	dir := t.TempDir()
	id := strings.Repeat("A", 26)
	q := Open(dir, nil)
	q.state.Jobs = []Job{{ID: id, Status: Running}}
	q.workers[id] = &worker{}
	for _, n := range []int64{2, 20, 60} {
		if n == 60 {
			q.lastSave = time.Now().Add(-6 * time.Second)
		}
		q.progress(id, download.Progress{Stage: "downloading", Bytes: n, Total: 100})
		want := n
		if n == 20 {
			want = 2
		}
		if got := Open(dir, nil).Snapshot().Jobs[0].Bytes; got != want {
			t.Fatalf("stored %d, want %d", got, want)
		}
	}
}

func TestQueueRejectsInvalidSnapshot(t *testing.T) {
	for _, raw := range []string{"null", "{}", `{"jobs":[`} {
		dir := t.TempDir()
		path := filepath.Join(dir, "queue.json")
		if err := os.WriteFile(path, []byte(raw), 0600); err != nil {
			t.Fatal(err)
		}
		q := Open(dir, nil)
		if q.Snapshot().Error == "" || q.SaveSettings(DefaultSettings()) == nil {
			t.Fatal("corrupt queue was writable")
		}
		if err := q.Close(); err != nil {
			t.Fatal(err)
		}
		if data, err := os.ReadFile(path); err != nil || string(data) != raw {
			t.Fatal("overwrote damaged queue")
		}
	}
}

func TestBatchSaveFailureDoesNotStopWorker(t *testing.T) {
	dir := t.TempDir()
	q := Open(dir, nil)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	id := strings.Repeat("A", 26)
	q.state.Jobs = []Job{{ID: id, Status: Running}, {ID: strings.Repeat("B", 26), Status: Waiting}}
	q.workers[id] = &worker{cancel: cancel}
	path := filepath.Join(dir, "queue.json")
	if err := os.Mkdir(path, 0700); err != nil {
		t.Fatal(err)
	}
	if err := q.ActAll("cancel"); err == nil {
		t.Fatal("expected save failure")
	}
	jobs := q.Snapshot().Jobs
	if ctx.Err() != nil || jobs[0].Status != Running || jobs[1].Status != Waiting {
		t.Fatal("uncommitted cancel changed the queue")
	}
}

func TestQueueCloseWithWaitingJob(t *testing.T) {
	dir := t.TempDir()
	started := make(chan string, 2)
	q := Open(dir, testRunner(func(ctx context.Context, _ download.Request, path string, _ func(download.Progress)) (download.Result, error) {
		started <- path
		<-ctx.Done()
		return download.Result{}, ctx.Err()
	}))
	q.state.Settings.Parallel = 1
	video := download.Video{AID: 1, Parts: []download.Part{{Page: 1, CID: 1}, {Page: 2, CID: 2}}}
	if _, err := q.Enqueue(video, "av1", dir, []int{1, 2}, nil, false); err != nil {
		t.Fatal(err)
	}
	awaitStart(t, started)
	if err := q.Close(); err != nil {
		t.Fatal(err)
	}
	if err := q.ActAll("resume"); err == nil {
		t.Fatal("started work during shutdown")
	}
	q.Reopen()
	for _, job := range q.Snapshot().Jobs {
		if job.Status != Paused {
			t.Fatalf("stranded job: %s", job.Status)
		}
	}
	if len(started) > 0 {
		t.Fatal("waiting job started during shutdown")
	}
}

func TestClearInterruptedCancel(t *testing.T) {
	dir := t.TempDir()
	state := Snapshot{Settings: DefaultSettings(), Jobs: []Job{
		{ID: strings.Repeat("A", 26), Status: stopping, StopAs: Canceled},
		{ID: strings.Repeat("B", 26), Status: stopping, StopAs: Canceled, Request: download.Request{External: download.External{Endpoint: "http://127.0.0.1:6800/jsonrpc"}}},
	}}
	if err := save(dir, state); err != nil {
		t.Fatal(err)
	}
	q := Open(dir, nil)
	for _, job := range state.Jobs {
		if err := os.MkdirAll(q.work(job), 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err := q.ClearCanceled(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(q.work(state.Jobs[0])); !os.IsNotExist(err) {
		t.Fatal("orphaned canceled transfer")
	}
	if _, err := os.Stat(q.work(state.Jobs[1])); err != nil {
		t.Fatal("removed unconfirmed transfer")
	}
}
