package main

import (
	"testing"

	"downkyinext.local/app/queue"
)

func TestTraySummary(t *testing.T) {
	snap := queue.Snapshot{Settings: queue.Settings{Theme: "dark", UIFont: "family:Example"}, Jobs: []queue.Job{
		{Status: queue.Waiting}, {Status: queue.Paused, Speed: 9000}, {Status: queue.Completed},
	}}
	state, tip := traySummary(snap)
	if state.Count != 0 || tip != "DownKyi Next" {
		t.Fatalf("idle %v %q", state, tip)
	}
	snap.Jobs = append(snap.Jobs, queue.Job{Status: queue.Running, Speed: 1024 * 1024}, queue.Job{Status: queue.Running, Speed: 512 * 1024})
	state, tip = traySummary(snap)
	if state.Count != 2 || state.Font != snap.Settings.UIFont || state.Theme != "dark" || tip != "DownKyi Next · 正在下载 2 个任务 · 1.5 MB/s" {
		t.Fatalf("running %v %q", state, tip)
	}
}

func TestTraySummaryWithoutSpeed(t *testing.T) {
	state, tip := traySummary(queue.Snapshot{Jobs: []queue.Job{
		{Status: queue.Running, Speed: -1}, {Status: "stopping", Speed: 2048},
	}})
	if state.Count != 1 || tip != "DownKyi Next · 正在下载 1 个任务" {
		t.Fatalf("unknown speed %v %q", state, tip)
	}
}
