package queue

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"downkyinext.local/app/download"
)

func TestClearCanceledPreservesOtherQueueEntries(t *testing.T) {
	profile := t.TempDir()
	savedFile := filepath.Join(profile, "saved.mkv")
	if err := os.WriteFile(savedFile, []byte("example"), 0600); err != nil {
		t.Fatal(err)
	}
	q := Open(profile, nil)
	canceledID := "AAAAAAAAAAAAAAAAAAAAAAAAAA"
	completedID := "BBBBBBBBBBBBBBBBBBBBBBBBBB"
	pausedID := "CCCCCCCCCCCCCCCCCCCCCCCCCC"
	failedID := "DDDDDDDDDDDDDDDDDDDDDDDDDD"
	q.state.Jobs = []Job{
		{ID: canceledID, Status: Canceled},
		{ID: completedID, Status: Completed, Result: download.Result{Path: savedFile}},
		{ID: pausedID, Status: Paused},
		{ID: failedID, Status: Failed},
	}
	if err := q.ClearCanceled(); err != nil {
		t.Fatal(err)
	}
	var ids []string
	reopened := Open(profile, nil).Snapshot()
	if reopened.Error != "" {
		t.Fatal(reopened.Error)
	}
	for _, job := range reopened.Jobs {
		ids = append(ids, job.ID)
	}
	if !slices.Equal(ids, []string{completedID, pausedID, failedID}) {
		t.Fatalf("remaining jobs: %v", ids)
	}
	if _, err := os.Stat(savedFile); err != nil {
		t.Fatal(err)
	}
}

type testRunner func(context.Context, download.Request, string, func(download.Progress)) (download.Result, error)

func (f testRunner) Run(ctx context.Context, request download.Request, work string, report func(download.Progress)) (download.Result, error) {
	return f(ctx, request, work, report)
}

func TestEnqueueCountsOnlyNewJobs(t *testing.T) {
	q := Open(t.TempDir(), testRunner(func(ctx context.Context, _ download.Request, _ string, _ func(download.Progress)) (download.Result, error) {
		<-ctx.Done()
		return download.Result{}, ctx.Err()
	}))
	defer q.Close()
	dir := t.TempDir()
	video := download.Video{AID: 1, Parts: []download.Part{{CID: 11, Page: 1}, {CID: 12, Page: 2}}}
	for _, tc := range []struct {
		pages []int
		auto  bool
		want  int
	}{
		{[]int{1, 1}, false, 1},
		{[]int{1}, true, 0},
		{[]int{1, 2}, true, 1},
		{[]int{1, 2}, false, 2},
	} {
		got, err := q.Enqueue(video, "av1", dir, tc.pages, nil, tc.auto)
		if err != nil || got != tc.want {
			t.Fatalf("pages %v, automatic %v: added %d, want %d, err %v", tc.pages, tc.auto, got, tc.want, err)
		}
	}
	if n, err := q.Enqueue(video, "av1", dir, []int{1, 3}, nil, false); err == nil || n != 0 || len(q.Snapshot().Jobs) != 4 {
		t.Fatalf("invalid batch should add nothing: added %d, err %v", n, err)
	}
}

func TestQueueSavesBeforeStartAndResumesPersistedPause(t *testing.T) {
	profile, dest := t.TempDir(), t.TempDir()
	started := make(chan string, 1)
	runner := testRunner(func(ctx context.Context, _ download.Request, path string, report func(download.Progress)) (download.Result, error) {
		data, err := os.ReadFile(filepath.Join(profile, "queue.json"))
		var persisted Snapshot
		if err != nil || json.Unmarshal(data, &persisted) != nil || len(persisted.Jobs) != 1 || persisted.Jobs[0].Status != Running {
			t.Error("worker started without a durable queue record")
		}
		report(download.Progress{Stage: "resolving", Playback: &download.PlaybackDetails{Quality: 64, Codec: 7, AudioQuality: 30280}})
		report(download.Progress{Stage: "downloading", Bytes: 17, Total: 60})
		started <- path
		<-ctx.Done()
		return download.Result{}, ctx.Err()
	})
	queue := Open(profile, runner)
	video := download.Video{AID: 170001, Title: "测试", Parts: []download.Part{{CID: 5, Page: 1}}, SelectedPage: 1}
	if _, err := queue.Enqueue(video, "av170001", dest, []int{1}, nil, false); err != nil {
		t.Fatal(err)
	}
	path := awaitStart(t, started)
	if err := queue.Close(); err != nil {
		t.Fatal(err)
	}
	next := Open(profile, runner)
	jobs := next.Snapshot().Jobs
	if len(jobs) != 1 || jobs[0].Status != Paused || jobs[0].Total != 60 || jobs[0].Bytes != 17 {
		t.Fatalf("unexpected recovered queue: %+v", jobs)
	}
	if jobs[0].Playback == nil || jobs[0].Playback.AudioQuality != 30280 {
		t.Fatalf("paused job lost selected playback: %+v", jobs[0].Playback)
	}
	if err := next.Act(jobs[0].ID, "resume"); err != nil {
		t.Fatal(err)
	}
	if path != awaitStart(t, started) {
		t.Fatal("resuming changed the work directory")
	}
	if err := next.Close(); err != nil {
		t.Fatal(err)
	}
}

func awaitStart(t *testing.T, started <-chan string) string {
	t.Helper()
	select {
	case path := <-started:
		return path
	case <-time.After(3 * time.Second):
		t.Fatal("worker did not start")
		return ""
	}
}

func TestNativeImportIsRepeatableAndLeavesOriginal(t *testing.T) {
	profile, native, destination := t.TempDir(), t.TempDir(), t.TempDir()
	legacyID := "a4ab9b37-87df-477c-b455-a168f19ca075"
	data, err := json.Marshal(map[string]any{
		"history": []any{map[string]any{"path": filepath.Join(destination, "saved.mkv"), "date": "2026-01-02T03:04:05Z"}},
		"rows": []any{map[string]any{"state": 3, "job": map[string]any{
			"id": legacyID, "directory": destination, "item": map[string]any{"title": "Native"},
			"part": map[string]any{"cid": 42, "bvid": "BV17x411w7KC", "number": 1, "kind": 0},
		}}},
	})
	if err != nil {
		t.Fatal(err)
	}
	snapshot := filepath.Join(native, "queue.json")
	if err := os.WriteFile(snapshot, data, 0o600); err != nil {
		t.Fatal(err)
	}
	queue := Open(profile, nil)
	first, err := queue.ImportNative(native, "windows")
	if err != nil || first.Jobs != 1 || first.History != 1 {
		t.Fatalf("import = %+v, %v", first, err)
	}
	second, err := Open(profile, nil).ImportNative(native, "windows")
	if err != nil || second.Jobs+second.History != 0 {
		t.Fatalf("repeat import = %+v, %v", second, err)
	}
	var paused Job
	for _, job := range queue.Snapshot().Jobs {
		if job.Status == Paused {
			paused = job
		}
	}
	if filepath.Base(paused.Request.LegacyTransfer) != "a4ab9b3787df477cb455a168f19ca075" || paused.CID != 42 {
		t.Fatalf("unexpected imported job: %+v", paused)
	}
	if after, err := os.ReadFile(snapshot); err != nil || string(after) != string(data) {
		t.Fatal("original queue changed")
	}
}

func TestHTTPResumeSpeed(t *testing.T) {
	q := Open(t.TempDir(), nil)
	const id = "AAAAAAAAAAAAAAAAAAAAAAAAAA"
	q.state.Jobs = []Job{{ID: id, Status: Running, Stage: "downloading"}}
	q.workers[id] = &worker{lastAt: time.Now().Add(-time.Second)}
	q.progress(id, download.Progress{Stage: "downloading", Bytes: 1 << 20, ResetSpeed: true})
	if q.Snapshot().Jobs[0].Speed != 0 {
		t.Fatal("counted checkpoint as network traffic")
	}
	q.workers[id].lastAt = time.Now().Add(-time.Second)
	q.progress(id, download.Progress{Stage: "downloading", Bytes: (1 << 20) + 1024})
	if speed := q.Snapshot().Jobs[0].Speed; speed <= 0 || speed > 1024 {
		t.Fatalf("unexpected speed %d", speed)
	}
}

func TestSpeedAcrossBurst(t *testing.T) {
	now := time.Unix(100, 0)
	w := worker{lastAt: now, lastBytes: 100}
	job := Job{Stage: "downloading", Bytes: 100, Speed: 500}
	report := func(ms, n int64, stage string) {
		p := download.Progress{Stage: stage, Bytes: n}
		w.updateSpeed(&job, p, now.Add(time.Duration(ms)*time.Millisecond))
		job.Stage, job.Bytes = stage, n
	}
	report(40, 150, "downloading")
	report(80, 180, "downloading")
	if job.Speed != 500 {
		t.Fatal("short intervals cleared the previous sample")
	}
	report(120, 220, "downloading")
	if job.Speed != 1000 {
		t.Fatalf("lost bytes between samples: %d", job.Speed)
	}
	report(150, 100, "downloading")
	if job.Speed != 0 {
		t.Fatal("rewind kept stale speed")
	}
	report(350, 200, "downloading")
	if job.Speed != 500 {
		t.Fatal("rewind did not reset the baseline")
	}
	report(360, 200, "muxing")
	if job.Speed != 0 {
		t.Fatal("muxing kept transfer speed")
	}
}

func TestConfirmedQueueSelection(t *testing.T) {
	dir := t.TempDir()
	q := Open(dir, nil)
	a, b, c := strings.Repeat("A", 26), strings.Repeat("B", 26), strings.Repeat("C", 26)
	// A and B were paused when the prompt opened. B has since finished,
	// and C joined the queue after the prompt opened.
	q.state.Jobs = []Job{{ID: c, Status: Paused}, {ID: a, Status: Paused}, {ID: b, Status: Completed}}
	for _, job := range q.state.Jobs {
		if err := os.MkdirAll(q.work(job), 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err := q.CancelSelected(nil); err != nil {
		t.Fatal(err)
	}
	if q.Snapshot().Jobs[1].Status != Paused {
		t.Fatal("empty selection canceled jobs")
	}
	if err := q.CancelSelected([]string{a, b, a, "gone"}); err != nil {
		t.Fatal(err)
	}
	jobs := Open(dir, nil).Snapshot().Jobs
	if len(jobs) != 3 || jobs[0].Status != Paused || jobs[1].Status != Canceled || jobs[2].Status != Completed {
		t.Fatalf("unexpected statuses after cancel: %+v", jobs)
	}
	if _, err := os.Stat(q.work(jobs[1])); !os.IsNotExist(err) {
		t.Fatal("selected transfer was not cleaned")
	}
	for _, job := range []Job{jobs[0], jobs[2]} {
		if _, err := os.Stat(q.work(job)); err != nil {
			t.Fatal("unexpected cleanup", err)
		}
	}
}

func TestClearSelectedRechecksStatusAndIDs(t *testing.T) {
	for _, status := range []string{Canceled, Completed} {
		t.Run(status, func(t *testing.T) {
			dir := t.TempDir()
			q := Open(dir, nil)
			a, b, c := strings.Repeat("A", 26), strings.Repeat("B", 26), strings.Repeat("C", 26)
			q.state.Jobs = []Job{{ID: a, Status: status}, {ID: b, Status: Paused}, {ID: c, Status: status}}
			if err := q.ClearSelected(status, nil); err != nil {
				t.Fatal(err)
			}
			if len(q.Snapshot().Jobs) != 3 {
				t.Fatal("empty selection cleared jobs")
			}
			if err := q.ClearSelected(Paused, []string{b}); err == nil {
				t.Fatal("cleared active job")
			}
			if err := q.ClearSelected(status, []string{a, b}); err != nil {
				t.Fatal(err)
			}
			jobs := Open(dir, nil).Snapshot().Jobs
			if len(jobs) != 2 || jobs[0].ID != b || jobs[1].ID != c {
				t.Fatalf("wrong survivors: %+v", jobs)
			}
		})
	}
}
