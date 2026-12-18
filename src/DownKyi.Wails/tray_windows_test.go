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
	work4K := trayRect{0, 0, 3840, 2064}
	work1080 := trayRect{0, 0, 1920, 1040}
	chevron4K := trayRect{3006, 2064, 3070, 2160}
	pinned4K := trayRect{3070, 2064, 3134, 2160}
	for _, v := range []struct {
		name                       string
		x, y                       int
		work, icon                 trayRect
		dpi                        int
		rightAlign                 bool
		wantX, wantY, wantW, wantH int
	}{
		// 4K 200% pinned in taskbar (removed from overflow): bottom-left corner aligns to icon top-left.
		{"taskbar-pinned-4k", 3110, 2110, work4K, pinned4K, 192, false, 3070, 1768, 432, 296},
		// 4K 200% pinned near far-right edge: clamps inside work area while flush above taskbar.
		{"taskbar-pinned-right-clamp", 3620, 2110, work4K, trayRect{3600, 2064, 3664, 2160}, 192, false, 3408, 1768, 432, 296},
		// 4K 200% overflow panel (icon rect reports chevron on taskbar, cursor is inside work area): bottom-left anchors to cursor.
		{"overflow-4k-200", 2858, 1804, work4K, chevron4K, 192, false, 2858, 1508, 432, 296},
		// 4K 200% taskbar click without icon rect: falls back to cursor X flush above taskbar.
		{"taskbar-fallback-no-icon", 3132, 2112, work4K, trayRect{}, 192, false, 3132, 1768, 432, 296},
		// 1080p 100% pinned near bottom-right edge: clamps inside work area.
		{"taskbar-pinned-1080-clamp", 1810, 1060, work1080, trayRect{1800, 1040, 1832, 1080}, 96, false, 1704, 892, 216, 148},
		// Left monitor with top taskbar at 125%: top-left aligns to icon bottom-left.
		{"top-taskbar-pinned-125", -1890, 20, trayRect{-1920, 40, 0, 1080}, trayRect{-1900, 0, -1860, 40}, 120, false, -1900, 40, 270, 185},
		// Left taskbar at 100%: aligns flush to right of taskbar, bottom aligned with icon bottom.
		{"left-taskbar-pinned", 20, 900, trayRect{60, 0, 1920, 1080}, trayRect{0, 880, 60, 920}, 96, false, 60, 772, 216, 148},
		// Right taskbar at 100%: aligns flush to left of taskbar, bottom aligned with icon bottom.
		{"right-taskbar-pinned", 1890, 900, trayRect{0, 0, 1860, 1080}, trayRect{1860, 880, 1920, 920}, 96, false, 1644, 772, 216, 148},
		// Cross-monitor icon rect is ignored when right-clicking on a different monitor.
		{"cross-monitor-icon-ignored", -4, -45, trayRect{-2560, -1440, 0, -80}, pinned4K, 144, false, -324, -302, 324, 222},
		// Near top inside work area: opens downward just below pointer without covering it.
		{"near-top-inside", 100, 50, work1080, trayRect{}, 96, false, 100, 51, 216, 148},
		// Right-aligned system menu drop preference (SM_MENUDROPALIGNMENT != 0) inside overflow panel.
		{"right-drop-pref", 2858, 1804, work4K, chevron4K, 192, true, 2426, 1508, 432, 296},
		// Right-aligned preference near left edge flips back to left-aligned.
		{"right-drop-left-edge", 50, 900, work1080, trayRect{}, 96, true, 50, 752, 216, 148},
	} {
		x, y, w, h := trayBounds(v.x, v.y, v.work, v.icon, v.dpi, v.rightAlign)
		if x != v.wantX || y != v.wantY || w != v.wantW || h != v.wantH {
			t.Errorf("%s: got (%d,%d %dx%d), want (%d,%d %dx%d)", v.name, x, y, w, h, v.wantX, v.wantY, v.wantW, v.wantH)
		}
		got := trayRect{x, y, x + w, y + h}
		if x < v.work.left || x+w > v.work.right || y < v.work.top || y+h > v.work.bottom || got.contains(v.x, v.y) {
			t.Errorf("%s: invariant failed for (%d,%d %dx%d)", v.name, x, y, w, h)
		}
	}
}
