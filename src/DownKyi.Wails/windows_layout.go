package main

// Pure layout and compatibility rules, also exercised by non-Windows builds.
const (
	trayWidth  = 216
	trayHeight = 148
)

func allowBackdrop(build uint32, supported, enabled, disabled bool) bool {
	return build >= 22621 && supported && enabled && !disabled
}

// Wails scales the minimum OUTER size with integer division. Round up in
// both directions so fractional scale factors cannot trim the client area.
func minOuterDIP(client, frame, dpi int) int {
	physical := (client*dpi+95)/96 + frame
	return (physical*96 + dpi - 1) / dpi
}

type trayRect struct {
	left, top, right, bottom int
}

func (r trayRect) valid() bool {
	return r.right > r.left && r.bottom > r.top
}

func (r trayRect) contains(x, y int) bool {
	return r.valid() && x >= r.left && x < r.right && y >= r.top && y < r.bottom
}

// Use physical coordinates throughout, including on monitors left of the primary
// screen. Anchor the menu corner directly to the right-click pointer within the
// monitor bounds (including over the taskbar, matching Win32 TrackPopupMenuEx).
func trayBounds(x, y int, monitor trayRect, dpi int, rightAlign bool) (int, int, int, int) {
	scale := func(v int) int { return (v*dpi + 48) / 96 }
	w, h := scale(trayWidth), scale(trayHeight)
	clampX := func(v int) int { return max(monitor.left, min(v, max(monitor.left, monitor.right-w))) }
	clampY := func(v int) int { return max(monitor.top, min(v, max(monitor.top, monitor.bottom-h))) }

	var px int
	if rightAlign {
		if x-w >= monitor.left {
			px = x - w
		} else {
			px = x
		}
	} else {
		if x+w <= monitor.right {
			px = x
		} else {
			px = x - w
		}
	}
	px = clampX(px)

	var py int
	if y-h >= monitor.top {
		py = y - h
	} else {
		py = y + 1
	}
	py = clampY(py)
	return px, py, w, h
}
