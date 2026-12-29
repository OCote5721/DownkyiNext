package main

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"downkyinext.local/app/download"
	"downkyinext.local/app/queue"
)

type exitRunner struct {
	started chan struct{}
	release chan struct{}
}

func (r exitRunner) Run(ctx context.Context, _ download.Request, _ string, _ func(download.Progress)) (download.Result, error) {
	r.started <- struct{}{}
	select {
	case <-ctx.Done():
		return download.Result{}, ctx.Err()
	case <-r.release:
		return download.Result{}, nil
	}
}

func awaitExitEvent(t *testing.T, ch <-chan struct{}) {
	t.Helper()
	select {
	case <-ch:
	case <-time.After(4 * time.Second):
		t.Fatal("timed out waiting for exit event")
	}
}

func testExit(t *testing.T) (*exitCoordinator, exitRunner, string, chan struct{}) {
	t.Helper()
	dir := t.TempDir()
	r := exitRunner{make(chan struct{}, 4), make(chan struct{})}
	quit := make(chan struct{}, 1)
	c := &exitCoordinator{jobs: queue.Open(dir, r), tools: newToolQueue(nil), quit: func() { quit <- struct{}{} }}
	settings := c.jobs.Snapshot().Settings
	settings.QuitWhenDone = true
	if err := c.jobs.SaveSettings(settings); err != nil {
		t.Fatal(err)
	}
	return c, r, dir, quit
}

func startDownload(t *testing.T, c *exitCoordinator, r exitRunner, dir string) {
	t.Helper()
	video := download.Video{AID: 1, Parts: []download.Part{{Page: 1, CID: 1}}}
	if _, err := c.jobs.Enqueue(video, "av1", dir, []int{1}, nil, false); err != nil {
		t.Fatal(err)
	}
	awaitExitEvent(t, r.started)
}

func startMedia(t *testing.T, q *toolQueue, dir string) chan error {
	t.Helper()
	result := make(chan error, 1)
	started := make(chan struct{})
	q.runner = func(ctx context.Context, job queuedToolJob, _ func(float64)) error {
		if job.id == "tool-1" {
			close(started)
			select {
			case <-ctx.Done():
				return ctx.Err()
			case err := <-result:
				if err != nil {
					return err
				}
			}
		}
		return os.WriteFile(job.request.Target, []byte("done"), 0600)
	}
	req := ToolRequest{Action: "video", First: createTempFile(t, dir, "input.mkv"), Target: filepath.Join(dir, "one.mkv"), FFmpegPath: createFakeFFmpeg(t, dir)}
	if _, err := q.Enqueue(req); err != nil {
		t.Fatal(err)
	}
	awaitExitEvent(t, started)
	req.Target = filepath.Join(dir, "two.mkv")
	if _, err := q.Enqueue(req); err != nil {
		t.Fatal(err)
	}
	return result
}

func TestExitDualQueues(t *testing.T) {
	for _, mode := range []string{"hold", "confirm", "stay"} {
		t.Run(mode, func(t *testing.T) {
			c, r, dir, quit := testExit(t)
			startDownload(t, c, r, dir)
			startMedia(t, c.tools, dir)
			stayed := make(chan struct{})
			c.show = func() { close(stayed) }
			c.askCancel = func(confirm, stay func()) {
				if mode == "stay" {
					stay()
				} else if mode == "confirm" {
					confirm()
				} else {
					t.Error("long press asked twice")
				}
			}
			if mode == "hold" {
				c.request(confirmedExit)
			} else if c.shouldQuit() {
				t.Fatal("premature approval")
			}
			if mode == "stay" {
				awaitExitEvent(t, stayed)
				if !c.tools.HasActive() || c.jobs.Snapshot().Jobs[0].Status != queue.Running {
					t.Fatal("stay stopped work")
				}
				c.request(confirmedExit)
			}
			awaitExitEvent(t, quit)
			if !c.shouldQuit() || c.tools.HasActive() || c.tools.Snapshot().LastError != "" {
				t.Fatal("media not cleanly cancelled")
			}
			if c.jobs.Snapshot().Jobs[0].Status != queue.Paused {
				t.Fatal("did not pause downloading job")
			}
			restored := queue.Open(dir, nil).Snapshot()
			if len(restored.Jobs) != 1 || restored.Jobs[0].Status != queue.Paused {
				t.Fatalf("restore %+v", restored.Jobs)
			}
			if _, err := os.Stat(filepath.Join(dir, "two.mkv")); !os.IsNotExist(err) {
				t.Fatal("started queued task on close")
			}
		})
	}
}

func TestExitSaveFailure(t *testing.T) {
	for _, mode := range []string{"retry", "stay", "discard"} {
		t.Run(mode, func(t *testing.T) {
			c, r, dir, quit := testExit(t)
			startDownload(t, c, r, dir)
			path := filepath.Join(dir, "queue.json")
			if err := os.Remove(path); err != nil {
				t.Fatal(err)
			}
			if err := os.Mkdir(path, 0700); err != nil {
				t.Fatal(err)
			}
			stayed := make(chan struct{})
			c.show = func() { close(stayed) }
			c.saveFailed = func(err error, retry, stay, discard func()) {
				if err == nil || c.approved.Load() {
					t.Error("unexpected save state")
				}
				if mode == "discard" {
					discard()
					return
				}
				if err := os.Remove(path); err != nil {
					t.Error(err)
					return
				}
				if mode == "retry" {
					retry()
				} else {
					stay()
				}
			}
			c.request(confirmedExit)
			if mode == "stay" {
				awaitExitEvent(t, stayed)
				if c.busy.Load() || c.approved.Load() || c.tools.shuttingDwn {
					t.Fatal("did not reopen")
				}
				if err := c.jobs.SaveSettings(c.jobs.Snapshot().Settings); err != nil {
					t.Fatal(err)
				}
				return
			}
			awaitExitEvent(t, quit)
			if restored := queue.Open(dir, nil).Snapshot(); mode == "retry" && (!restored.Settings.QuitWhenDone || len(restored.Jobs) != 1 || restored.Jobs[0].Status != queue.Paused) {
				t.Fatal("retry not saved")
			}
		})
	}
}

func TestExitAfterDownloads(t *testing.T) {
	for _, mode := range []string{"success", "failure", "cancel", "clear", "disable", "new download"} {
		t.Run(mode, func(t *testing.T) {
			c, r, dir, quit := testExit(t)
			release := startMedia(t, c.tools, dir)
			armed := make(chan struct{})
			c.jobs.SetOnDrained(func() {
				c.request(automaticExit)
				for c.busy.Load() {
					time.Sleep(time.Millisecond)
				}
				close(armed)
			})
			startDownload(t, c, r, dir)
			r.release <- struct{}{}
			awaitExitEvent(t, armed)
			if !c.tools.HasActive() || c.approved.Load() {
				t.Fatal("premature quit")
			}
			switch mode {
			case "new download":
				startDownload(t, c, r, dir)
				defer c.jobs.Close()
			case "disable":
				settings := c.jobs.Snapshot().Settings
				settings.QuitWhenDone = false
				if err := c.jobs.SaveSettings(settings); err != nil {
					t.Fatal(err)
				}
			case "failure":
				release <- errors.New("sample error")
			case "cancel":
				c.tools.CancelCurrent()
			case "clear":
				c.tools.ClearQueued()
			}
			close(release)
			c.tools.workers.Wait()
			if mode == "success" {
				awaitExitEvent(t, quit)
				return
			}
			select {
			case <-quit:
				t.Fatal("unexpected automatic quit")
			case <-time.After(70 * time.Millisecond):
			}
			snap := c.tools.Snapshot()
			if mode == "failure" {
				if !strings.Contains(snap.LastError, "input.mkv") || !strings.Contains(snap.LastError, "sample error") || snap.LastCompleted == nil {
					t.Fatalf("missing result or failure: %+v", snap)
				}
				if c.tools.dismissError("old").LastError == "" {
					t.Fatal("stale dismissal cleared error")
				}
				if got := c.tools.dismissError(snap.LastError); got.LastError != "" || got.LastCompleted == nil {
					t.Fatal("bad dismissal")
				}
			} else if snap.LastError != "" {
				t.Fatal(snap.LastError)
			}
		})
	}
}

func TestNotificationDoesNotRaceAutomaticExit(t *testing.T) {
	for _, mode := range []string{"quit", "disable", "cancel media"} {
		t.Run(mode, func(t *testing.T) {
			c, r, dir, quit := testExit(t)
			s := c.jobs.Snapshot().Settings
			s.DownloadNotifications = true
			if err := c.jobs.SaveSettings(s); err != nil {
				t.Fatal(err)
			}
			started, release := make(chan struct{}), make(chan struct{})
			c.jobs.SetOnResult(func(result queue.BatchResult) {
				if result.Completed != 1 || result.Failed != 0 {
					t.Errorf("unexpected result %+v", result)
				}
				close(started)
				<-release
			})
			var media chan error
			if mode != "quit" {
				media = startMedia(t, c.tools, dir)
			}
			armed := make(chan struct{})
			c.jobs.SetOnDrained(func() {
				c.request(automaticExit)
				if mode != "quit" {
					for c.busy.Load() {
						time.Sleep(time.Millisecond)
					}
				}
				close(armed)
			})
			startDownload(t, c, r, dir)
			close(r.release)
			awaitExitEvent(t, started)
			awaitExitEvent(t, armed)
			select {
			case <-quit:
				t.Fatal("quit before notification submission")
			default:
			}
			switch mode {
			case "disable":
				s.QuitWhenDone = false
				if err := c.jobs.SaveSettings(s); err != nil {
					t.Fatal(err)
				}
			case "cancel media":
				c.tools.CancelCurrent()
			}
			close(release)
			if mode == "quit" {
				awaitExitEvent(t, quit)
				return
			}
			close(media)
			c.tools.workers.Wait()
			select {
			case <-quit:
				t.Fatal("unexpected automatic quit")
			case <-time.After(80 * time.Millisecond):
			}
			if err := c.jobs.Close(); err != nil {
				t.Fatal(err)
			}
		})
	}
}

func TestInstallationOwnsExitDuringDownload(t *testing.T) {
	c, r, dir, quit := testExit(t)
	observed := make(chan struct{})
	c.jobs.SetOnDrained(func() { c.request(automaticExit); close(observed) })
	startDownload(t, c, r, dir)
	ctx, cancel := context.WithTimeout(t.Context(), 4*time.Second)
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- c.install(ctx, func() error { return nil }) }()
	for !c.busy.Load() && ctx.Err() == nil {
		time.Sleep(time.Millisecond)
	}
	close(r.release)
	awaitExitEvent(t, observed)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	select {
	case <-quit:
		t.Fatal("auto-quit interrupted update")
	default:
	}
}
