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

func TestTrayBounds(t *testing.T) {
	for _, v := range []struct{ x, y, left, top, right, bottom, dpi int }{
		{1912, 1060, 0, 0, 1920, 1040, 96},
		{-1918, 12, -1920, 40, 0, 1080, 120},
		{-4, -45, -2560, -1440, 0, -80, 144},
		{2500, 1000, 1920, 0, 4480, 1360, 192},
	} {
		x, y, w, h := trayBounds(v.x, v.y, v.left, v.top, v.right, v.bottom, v.dpi)
		if x < v.left || x+w > v.right || y < v.top || y+h > v.bottom || w*96 != 216*v.dpi || h*96 != 148*v.dpi || (y < v.y && y+h > v.y) {
			t.Errorf("anchor %+v produced %d,%d %dx%d", v, x, y, w, h)
		}
	}
}
