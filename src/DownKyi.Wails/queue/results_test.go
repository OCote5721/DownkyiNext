package queue

import (
	"context"
	"errors"
	"testing"
	"time"

	"downkyinext.local/app/download"
)

func nextResult(t *testing.T, ch <-chan BatchResult, want BatchResult) {
	t.Helper()
	select {
	case got := <-ch:
		if got != want {
			t.Fatalf("batch %+v, want %+v", got, want)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("missing batch result")
	}
}

func TestBatchResultsAndRetry(t *testing.T) {
	dir := t.TempDir()
	fail := true
	q := Open(dir, testRunner(func(_ context.Context, r download.Request, _ string, _ func(download.Progress)) (download.Result, error) {
		if fail && r.Page == 2 {
			return download.Result{}, errors.New("private title")
		}
		return download.Result{}, nil
	}))
	defer q.Close()
	settings := q.Snapshot().Settings
	if settings.DownloadNotifications {
		t.Fatal("notifications must be opt-in")
	}
	settings.DownloadNotifications = true
	settings.QuitWhenDone = true
	settings.Parallel = 2
	if err := q.SaveSettings(settings); err != nil {
		t.Fatal(err)
	}
	results := make(chan BatchResult, 4)
	q.SetOnResult(func(r BatchResult) { _ = q.Snapshot(); results <- r })
	drained := make(chan BatchResult, 1)
	q.SetOnDrained(func() { drained <- BatchResult{} })
	video := download.Video{AID: 1, Parts: []download.Part{{Page: 1, CID: 11}, {Page: 2, CID: 12}, {Page: 3, CID: 13}}}
	if _, err := q.Enqueue(video, "av1", dir, []int{1, 2, 3}, nil, false); err != nil {
		t.Fatal(err)
	}
	q.finished.Wait()
	nextResult(t, results, BatchResult{Completed: 2, Failed: 1})
	if q.drained {
		t.Fatal("exit on partial failure")
	}
	restored := Open(dir, nil)
	if !restored.Snapshot().Settings.DownloadNotifications || len(restored.results) > 0 || restored.drained {
		t.Fatal("restored previous batch")
	}
	fail = false
	for _, j := range q.Snapshot().Jobs {
		if j.Status == Failed {
			if err := q.Act(j.ID, "retry"); err != nil {
				t.Fatal(err)
			}
		}
	}
	q.finished.Wait()
	nextResult(t, results, BatchResult{Completed: 1})
	nextResult(t, drained, BatchResult{})
	if !q.drained || len(results) != 0 {
		t.Fatal("retry should drain exactly once")
	}
}

func TestResultsDoNotReplayOrExitAfterDisable(t *testing.T) {
	q := Open(t.TempDir(), nil)
	q.state.Settings.DownloadNotifications = true
	q.state.Settings.QuitWhenDone = true
	q.onResult = func(BatchResult) { t.Error("unexpected notification") }
	q.onDrained = func() { t.Error("unexpected exit") }
	q.outcome("1", Failed)
	q.outcome("2", Failed)
	q.outcome("1", Completed)
	if len(q.failures) != 1 || !q.failures["2"] || q.results["1"] != Completed {
		t.Fatal("retry cleared another failure or counted twice")
	}
	settings := q.state.Settings
	settings.DownloadNotifications = false
	if err := q.SaveSettings(settings); err != nil {
		t.Fatal(err)
	}
	if len(q.results) > 0 {
		t.Fatal("stale outcome after disabling")
	}
	q.finishBatch(true)
	if q.drained {
		t.Fatal("unresolved failure allowed quit")
	}
	q.outcome("2", Completed)
	q.state.Jobs = []Job{{Status: Paused}}
	q.finishBatch(true)
	if q.drained {
		t.Fatal("paused queue allowed quit")
	}
}

func TestCancelAndPauseAreSilent(t *testing.T) {
	for _, action := range []string{"pause", "cancel"} {
		t.Run(action, func(t *testing.T) {
			started := make(chan struct{})
			q := Open(t.TempDir(), testRunner(func(ctx context.Context, _ download.Request, _ string, _ func(download.Progress)) (download.Result, error) {
				close(started)
				<-ctx.Done()
				return download.Result{}, ctx.Err()
			}))
			defer q.Close()
			q.state.Settings.DownloadNotifications = true
			q.state.Settings.QuitWhenDone = true
			q.SetOnResult(func(BatchResult) { t.Error("unexpected notification") })
			q.SetOnDrained(func() { t.Error("unexpected exit") })
			video := download.Video{AID: 1, Parts: []download.Part{{Page: 1, CID: 1}}}
			if _, err := q.Enqueue(video, "av1", t.TempDir(), []int{1}, nil, false); err != nil {
				t.Fatal(err)
			}
			<-started
			if err := q.ActAll(action); err != nil {
				t.Fatal(err)
			}
			q.finished.Wait()
			if len(q.results) != 0 || q.drained {
				t.Fatal("pause or cancel armed exit")
			}
		})
	}
}
