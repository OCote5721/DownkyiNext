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
	for _, v := range []struct {
		name                             string
		x, y, left, top, right, bottom   int
		dpi                              int
		rightAlign                       bool
		wantX, wantY, wantW, wantH       int
	}{
		// 4K 200% overflow panel: bottom-left corner anchors to pointer.
		{"overflow-4k-200", 2858, 1804, 0, 0, 3840, 2064, 192, false, 2858, 1508, 432, 296},
		// 4K 200% taskbar near right edge: flips to right-aligned at pointer, clears taskbar by 4 DIP.
		{"taskbar-right-flip", 3650, 2112, 0, 0, 3840, 2064, 192, false, 3218, 1760, 432, 296},
		// 4K 200% taskbar mid-tray: left-aligned at pointer, clears taskbar by 4 DIP.
		{"taskbar-mid", 3132, 2112, 0, 0, 3840, 2064, 192, false, 3132, 1760, 432, 296},
		// 1080p 100% near bottom-right edge: flips left and clamps inside work area.
		{"edge-bottom-right", 1912, 1060, 0, 0, 1920, 1040, 96, false, 1696, 888, 216, 148},
		// Left monitor with top taskbar at 125%: opens below top taskbar.
		{"top-taskbar-125", -1918, 12, -1920, 40, 0, 1080, 120, false, -1915, 45, 270, 185},
		// Negative-coordinate monitor at 150% near bottom-right corner.
		{"negative-150", -4, -45, -2560, -1440, 0, -80, 144, false, -330, -308, 324, 222},
		// Near top inside work area: opens downward just below pointer without covering it.
		{"near-top-inside", 100, 50, 0, 0, 1920, 1040, 96, false, 100, 51, 216, 148},
		// Right-aligned system menu drop preference (SM_MENUDROPALIGNMENT != 0).
		{"right-drop-pref", 2858, 1804, 0, 0, 3840, 2064, 192, true, 2426, 1508, 432, 296},
		// Right-aligned preference near left edge flips back to left-aligned.
		{"right-drop-left-edge", 50, 900, 0, 0, 1920, 1040, 96, true, 50, 752, 216, 148},
	} {
		x, y, w, h := trayBounds(v.x, v.y, v.left, v.top, v.right, v.bottom, v.dpi, v.rightAlign)
		if x != v.wantX || y != v.wantY || w != v.wantW || h != v.wantH {
			t.Errorf("%s: got (%d,%d %dx%d), want (%d,%d %dx%d)", v.name, x, y, w, h, v.wantX, v.wantY, v.wantW, v.wantH)
		}
		if x < v.left || x+w > v.right || y < v.top || y+h > v.bottom || (y < v.y && y+h > v.y) {
			t.Errorf("%s: invariant failed for (%d,%d %dx%d)", v.name, x, y, w, h)
		}
	}
}
