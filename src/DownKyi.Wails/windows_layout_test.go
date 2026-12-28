package main

import "testing"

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

func TestWindowsBackdropPolicy(t *testing.T) {
	for _, build := range []uint32{17763, 19045, 22000, 22621, 26100} {
		for flags := 0; flags < 8; flags++ {
			got := allowBackdrop(build, flags&1 != 0, flags&2 != 0, flags&4 != 0)
			want := (build == 22621 || build == 26100) && flags == 3
			if got != want {
				t.Errorf("build=%d flags=%03b: got %t, want %t", build, flags, got, want)
			}
		}
	}
}

func TestMinOuterDIP(t *testing.T) {
	for dpi := 96; dpi <= 384; dpi++ {
		for _, client := range []int{610, 420} {
			for _, frame := range []int{0, 16, 20, 32, 39, 48, 59, 78, 157} {
				got := minOuterDIP(client, frame, dpi)
				if (got*dpi/96-frame)*96 < client*dpi || ((got-1)*dpi/96-frame)*96 >= client*dpi {
					t.Fatalf("minimum %d for %d DIP, frame %d px, DPI %d", got, client, frame, dpi)
				}
			}
		}
	}
}
