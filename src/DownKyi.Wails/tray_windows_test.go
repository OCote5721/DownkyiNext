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

func TestResolveDarkTheme(t *testing.T) {
	for _, tc := range []struct {
		theme      string
		systemDark bool
		want       bool
	}{
		{"dark", false, true},
		{"dark", true, true},
		{"light", false, false},
		{"light", true, false},
		{"system", false, false},
		{"system", true, true},
		{"", true, true},
	} {
		if got := resolveDarkTheme(tc.theme, tc.systemDark); got != tc.want {
			t.Errorf("resolveDarkTheme(%q, %v) = %v, want %v", tc.theme, tc.systemDark, got, tc.want)
		}
	}
}

func TestWindowsBackgroundColour(t *testing.T) {
	light := windowsBackgroundColour(false)
	if light.Red != 243 || light.Green != 243 || light.Blue != 243 {
		t.Fatalf("light = %+v, want #f3f3f3", light)
	}
	dark := windowsBackgroundColour(true)
	if dark.Red != 32 || dark.Green != 32 || dark.Blue != 32 {
		t.Fatalf("dark = %+v, want #202020", dark)
	}
}

func TestTrayBounds(t *testing.T) {
	mon4K := trayRect{0, 0, 3840, 2160}
	mon1080 := trayRect{0, 0, 1920, 1080}
	for _, v := range []struct {
		name                       string
		x, y                       int
		monitor                    trayRect
		dpi                        int
		rightAlign                 bool
		wantX, wantY, wantW, wantH int
	}{
		// 4K 200% pinned in taskbar: bottom-left corner touches right-click point inside taskbar.
		{"taskbar-pinned-4k", 3039, 2112, mon4K, 192, false, 3039, 1816, 432, 296},
		// 4K 200% taskbar near right edge: flips so bottom-right corner touches right-click point.
		{"taskbar-right-flip-4k", 3650, 2112, mon4K, 192, false, 3218, 1816, 432, 296},
		// 4K 200% overflow panel: bottom-left corner touches right-click point.
		{"overflow-4k-200", 2858, 1804, mon4K, 192, false, 2858, 1508, 432, 296},
		// 1080p 100% near bottom-right taskbar edge: flips left, bottom-right touches pointer.
		{"taskbar-1080-right-flip", 1850, 1060, mon1080, 96, false, 1634, 912, 216, 148},
		// Left monitor with top taskbar at 125%: opens downward just below pointer.
		{"top-taskbar-125", -1890, 20, trayRect{-1920, 0, 0, 1080}, 120, false, -1890, 21, 270, 185},
		// Negative-coordinate monitor at 150% near bottom-right corner.
		{"negative-150", -20, -24, trayRect{-2560, -1440, 0, 0}, 144, false, -344, -246, 324, 222},
		// Left taskbar at 100%: bottom-left touches pointer.
		{"left-taskbar", 24, 900, mon1080, 96, false, 24, 752, 216, 148},
		// Right taskbar at 100%: flips left, bottom-right touches pointer.
		{"right-taskbar", 1896, 900, mon1080, 96, false, 1680, 752, 216, 148},
		// Right-aligned system menu drop preference (SM_MENUDROPALIGNMENT != 0).
		{"right-drop-pref", 3039, 2112, mon4K, 192, true, 2607, 1816, 432, 296},
		// Right-aligned preference near left edge flips back to left-aligned.
		{"right-drop-left-edge", 50, 900, mon1080, 96, true, 50, 752, 216, 148},
	} {
		x, y, w, h := trayBounds(v.x, v.y, v.monitor, v.dpi, v.rightAlign)
		if x != v.wantX || y != v.wantY || w != v.wantW || h != v.wantH {
			t.Errorf("%s: got (%d,%d %dx%d), want (%d,%d %dx%d)", v.name, x, y, w, h, v.wantX, v.wantY, v.wantW, v.wantH)
		}
		got := trayRect{x, y, x + w, y + h}
		if x < v.monitor.left || x+w > v.monitor.right || y < v.monitor.top || y+h > v.monitor.bottom || got.contains(v.x, v.y) {
			t.Errorf("%s: invariant failed for (%d,%d %dx%d)", v.name, x, y, w, h)
		}
	}
}
