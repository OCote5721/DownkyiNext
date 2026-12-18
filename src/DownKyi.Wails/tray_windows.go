package main

import (
	"fmt"
	"os"
	"sync/atomic"
	"syscall"
	"time"
	"unsafe"

	"downkyinext.local/app/queue"
	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/events"
	"github.com/wailsapp/wails/v3/pkg/w32"
)

const trayName = "tray-menu"

var procFindWindowExW = syscall.NewLazyDLL("user32.dll").NewProc("FindWindowExW")

type trayRect struct {
	left, top, right, bottom int
}

func (r trayRect) valid() bool {
	return r.right > r.left && r.bottom > r.top
}

func (r trayRect) contains(x, y int) bool {
	return r.valid() && x >= r.left && x < r.right && y >= r.top && y < r.bottom
}

type trayIconLocator struct {
	hwnd w32.HWND
	uid  uint32
}

func (l *trayIconLocator) rect() trayRect {
	if l.hwnd != 0 {
		if r, err := w32.GetSystrayBounds(l.hwnd, l.uid); err == nil && r != nil {
			return trayRect{left: int(r.Left), top: int(r.Top), right: int(r.Right), bottom: int(r.Bottom)}
		}
		l.hwnd, l.uid = 0, 0
	}
	selfPID := os.Getpid()
	var prev w32.HWND
	for {
		next, _, _ := procFindWindowExW.Call(uintptr(w32.HWND_MESSAGE), uintptr(prev), 0, 0)
		if next == 0 {
			return trayRect{}
		}
		hwnd := w32.HWND(next)
		prev = hwnd
		if _, pid := w32.GetWindowThreadProcessId(hwnd); pid != selfPID {
			continue
		}
		for uid := uint32(1); uid <= 4; uid++ {
			if r, err := w32.GetSystrayBounds(hwnd, uid); err == nil && r != nil {
				l.hwnd, l.uid = hwnd, uid
				return trayRect{left: int(r.Left), top: int(r.Top), right: int(r.Right), bottom: int(r.Bottom)}
			}
		}
	}
}

type trayState struct {
	Theme string `json:"theme"`
	Font  string `json:"font"`
	Count int    `json:"count"`
}

func traySummary(snapshot queue.Snapshot) (trayState, string) {
	state := trayState{Theme: snapshot.Settings.Theme, Font: snapshot.Settings.UIFont}
	var speed int64
	for _, job := range snapshot.Jobs {
		if job.Status == queue.Running {
			state.Count++
			speed += max(job.Speed, 0)
		}
	}
	tip := "DownKyi Next"
	if state.Count > 0 {
		tip += fmt.Sprintf(" · 正在下载 %d 个任务", state.Count)
		if speed > 0 {
			rate := float64(speed)
			for _, unit := range []string{"B", "KB", "MB", "GB"} {
				if rate < 1024 || unit == "GB" {
					tip += fmt.Sprintf(" · %.1f %s/s", rate, unit)
					break
				}
				rate /= 1024
			}
		}
	}
	return state, tip
}

func (s *DesktopService) installTray(show func()) {
	app := s.app
	action := func(command string) {
		switch command {
		case "queue", "settings":
			show()
			app.Event.Emit("navigation:open", command)
		case "show":
			show()
		case "quit":
			app.Quit()
		}
	}
	menu := app.NewMenu()
	for _, item := range []struct{ label, id string }{{"显示主窗口", "show"}, {"下载队列", "queue"}, {"设置", "settings"}, {"退出 DownKyi Next", "quit"}} {
		if item.id == "quit" {
			menu.AddSeparator()
		}
		menu.Add(item.label).OnClick(func(*application.Context) { action(item.id) })
	}
	var popup *application.WebviewWindow
	var ready bool
	tray := app.SystemTray.New().SetIcon(appIcon).SetMenu(menu).OnClick(func() {
		if popup != nil && popup.IsVisible() {
			popup.Hide()
		}
		show()
	})
	state, tip := traySummary(s.jobs.Snapshot())
	tray.SetTooltip(tip)
	// Progress events can arrive many times per second. Coalesce them off the UI thread.
	var pending atomic.Bool
	app.Event.On("downloads:changed", func(*application.CustomEvent) {
		if pending.Swap(true) {
			return
		}
		time.AfterFunc(750*time.Millisecond, func() {
			pending.Store(false)
			next, tooltip := traySummary(s.jobs.Snapshot())
			application.InvokeAsync(func() {
				if tip != tooltip {
					tip = tooltip
					tray.SetTooltip(tip)
				}
				if state != next {
					state = next
					if ready {
						popup.EmitEvent("tray:state", state)
					}
				}
			})
		})
	})
	if os.Getenv("DOWNKYI_NATIVE_TRAY") == "1" {
		return
	}
	options := application.WebviewWindowOptions{
		Name: trayName, Title: "DownKyi Next 托盘菜单", URL: "/?tray",
		Width: 216, Height: 148, Hidden: true, Frameless: true, DisableResize: true, AlwaysOnTop: true,
		// DWM can paint caption buttons behind the translucent WebView even when frameless.
		MinimiseButtonState: application.ButtonHidden, MaximiseButtonState: application.ButtonHidden,
		CloseButtonState: application.ButtonHidden,
		Windows:          application.WindowsWindow{HiddenOnTaskbar: true, DisableMenu: true, Theme: windowsTheme(state.Theme)},
	}
	if s.mica {
		options.BackgroundType = application.BackgroundTypeTranslucent
		options.Windows.BackdropType = application.Acrylic
	}
	popup = app.Window.NewWithOptions(options)
	popup.RegisterHook(events.Common.WindowClosing, func(event *application.WindowEvent) {
		event.Cancel()
		popup.Hide()
	})
	popup.OnWindowEvent(events.Common.WindowLostFocus, func(*application.WindowEvent) {
		application.InvokeAsync(func() {
			if !popup.IsFocused() {
				popup.Hide()
			}
		})
	})
	app.Event.On("tray:ready", func(e *application.CustomEvent) {
		if e.Sender != trayName {
			return
		}
		application.InvokeAsync(func() {
			ready = true
			popup.EmitEvent("tray:state", state)
		})
	})
	app.Event.On("tray:action", func(e *application.CustomEvent) {
		if e.Sender != trayName {
			return
		}
		command, _ := e.Data.(string)
		application.InvokeAsync(func() {
			if !popup.IsVisible() {
				return
			}
			popup.Hide()
			action(command)
		})
	})
	var locator trayIconLocator
	var openedAt time.Time
	tray.OnRightClick(func() {
		// Under NOTIFYICON_VERSION_4, Wails v3 dispatches both WM_RBUTTONUP and
		// WM_CONTEXTMENU to OnRightClick for a single right-click (#6710). Keep
		// the just-opened menu open instead of toggling it closed immediately.
		if popup.IsVisible() && time.Since(openedAt) < 250*time.Millisecond {
			popup.Focus()
			return
		}
		if !ready || w32.GetKeyState(w32.VK_SHIFT) < 0 || !positionTray(popup, &locator) {
			if popup.IsVisible() {
				popup.Hide()
			}
			tray.ShowMenu()
			return
		}
		openedAt = time.Now()
		popup.EmitEvent("tray:open", state)
		popup.Show().Focus()
		if !popup.IsFocused() {
			popup.Hide()
			tray.ShowMenu()
		}
	})
}

// Use physical coordinates throughout, including on monitors left of the primary
// screen. When the icon is pinned in the taskbar (outside the work area), align
// the menu's bottom-left corner directly to the tray icon; in the overflow panel,
// anchor a corner to the cursor like native Windows context menus.
func trayBounds(x, y int, work, icon trayRect, dpi int, rightAlign bool) (int, int, int, int) {
	scale := func(v int) int { return (v*dpi + 48) / 96 }
	w, h := scale(216), scale(148)
	clampX := func(v int) int { return max(work.left, min(v, max(work.left, work.right-w))) }
	clampY := func(v int) int { return max(work.top, min(v, max(work.top, work.bottom-h))) }

	// Taskbar-pinned icon (removed from overflow panel): cursor is outside the work
	// area or directly over the taskbar icon rect on this monitor.
	onBottomBar := icon.valid() && icon.top >= work.bottom && icon.right > work.left && icon.left < work.right
	onTopBar := icon.valid() && icon.bottom <= work.top && icon.right > work.left && icon.left < work.right
	onLeftBar := icon.valid() && icon.right <= work.left && icon.bottom > work.top && icon.top < work.bottom
	onRightBar := icon.valid() && icon.left >= work.right && icon.bottom > work.top && icon.top < work.bottom
	cursorInWork := work.contains(x, y)
	if (onBottomBar || onTopBar || onLeftBar || onRightBar) && (icon.contains(x, y) || !cursorInWork) {
		switch {
		case onBottomBar:
			return clampX(icon.left), clampY(min(icon.top, work.bottom) - h), w, h
		case onTopBar:
			return clampX(icon.left), clampY(max(icon.bottom, work.top)), w, h
		case onLeftBar:
			return clampX(max(icon.right, work.left)), clampY(icon.bottom - h), w, h
		case onRightBar:
			return clampX(min(icon.left, work.right) - w), clampY(icon.bottom - h), w, h
		}
	}

	// Fallback when clicking directly on the bottom taskbar without icon bounds.
	if !cursorInWork && y >= work.bottom {
		return clampX(x), clampY(work.bottom - h), w, h
	}

	var px int
	if rightAlign {
		if x-w >= work.left {
			px = x - w
		} else {
			px = x
		}
	} else {
		if x+w <= work.right {
			px = x
		} else {
			px = x - w
		}
	}
	px = clampX(px)

	var py int
	if y-h >= work.top {
		py = y - h
	} else {
		py = y + 1
	}
	py = clampY(py)
	return px, py, w, h
}

func positionTray(popup *application.WebviewWindow, locator *trayIconLocator) bool {
	x, y, ok := w32.GetCursorPos()
	if !ok || !w32.HasGetDPIForMonitorFunc() {
		return false
	}
	monitor := w32.MonitorFromPoint(x, y, w32.MONITOR_DEFAULTTONEAREST)
	var info w32.MONITORINFO
	info.CbSize = uint32(unsafe.Sizeof(info))
	var dx, dy w32.UINT
	if monitor == 0 || !w32.GetMonitorInfo(monitor, &info) || w32.GetDPIForMonitor(monitor, w32.MDT_EFFECTIVE_DPI, &dx, &dy) != 0 || dx == 0 {
		return false
	}
	r := info.RcWork
	work := trayRect{left: int(r.Left), top: int(r.Top), right: int(r.Right), bottom: int(r.Bottom)}
	var icon trayRect
	if locator != nil {
		icon = locator.rect()
	}
	rightAlign := w32.GetSystemMetrics(w32.SM_MENUDROPALIGNMENT) != 0
	px, py, w, h := trayBounds(x, y, work, icon, int(dx), rightAlign)
	hwnd := w32.HWND(uintptr(popup.NativeWindow()))
	if hwnd == 0 || !w32.SetWindowPos(hwnd, w32.HWND_TOPMOST, px, py, w, h, w32.SWP_NOACTIVATE) {
		return false
	}
	// Moving across monitors with different DPI triggers WM_DPICHANGED inside
	// Wails's WndProc, which can overwrite the requested rect with the OS
	// suggested rect. Re-apply once settled on the target monitor.
	if got := w32.GetWindowRect(hwnd); got == nil || int(got.Left) != px || int(got.Top) != py || int(got.Right-got.Left) != w || int(got.Bottom-got.Top) != h {
		return w32.SetWindowPos(hwnd, w32.HWND_TOPMOST, px, py, w, h, w32.SWP_NOACTIVATE|w32.SWP_FRAMECHANGED)
	}
	return true
}
