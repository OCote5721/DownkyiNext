package main

import (
	"fmt"
	"os"
	"sync/atomic"
	"time"
	"unsafe"

	"downkyinext.local/app/queue"
	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/events"
	"github.com/wailsapp/wails/v3/pkg/w32"
)

const trayName = "tray-menu"

type trayRect struct {
	left, top, right, bottom int
}

func (r trayRect) valid() bool {
	return r.right > r.left && r.bottom > r.top
}

func (r trayRect) contains(x, y int) bool {
	return r.valid() && x >= r.left && x < r.right && y >= r.top && y < r.bottom
}

type trayState struct {
	Theme       string `json:"theme"`
	Font        string `json:"font"`
	Count       int    `json:"count"`
	Translucent bool   `json:"translucent"`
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
	state.Translucent = s.MicaEnabled()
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
			next.Translucent = s.MicaEnabled()
			application.InvokeAsync(func() {
				if tip != tooltip {
					tip = tooltip
					tray.SetTooltip(tip)
				}
				if state != next {
					state = next
					syncTrayDWM(popup, state.Theme, state.Translucent)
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
	s.trayPopup = popup
	syncTrayDWM(popup, state.Theme, state.Translucent)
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
			state.Translucent = s.MicaEnabled()
			syncTrayDWM(popup, state.Theme, state.Translucent)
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
	var openedAt time.Time
	tray.OnRightClick(func() {
		// Under NOTIFYICON_VERSION_4, Wails v3 dispatches both WM_RBUTTONUP and
		// WM_CONTEXTMENU to OnRightClick for a single right-click (#6710). Keep
		// the just-opened menu open instead of toggling it closed immediately.
		if popup.IsVisible() && time.Since(openedAt) < 250*time.Millisecond {
			popup.Focus()
			return
		}
		if !ready || w32.GetKeyState(w32.VK_SHIFT) < 0 || !positionTray(popup) {
			if popup.IsVisible() {
				popup.Hide()
			}
			tray.ShowMenu()
			return
		}
		next, tooltip := traySummary(s.jobs.Snapshot())
		next.Translucent = s.MicaEnabled()
		if tip != tooltip {
			tip = tooltip
			tray.SetTooltip(tip)
		}
		state = next
		syncTrayDWM(popup, state.Theme, state.Translucent)
		openedAt = time.Now()
		popup.EmitEvent("tray:open", state)
		popup.Show().Focus()
		if !popup.IsFocused() {
			popup.Hide()
			tray.ShowMenu()
			return
		}
		if hwnd := w32.HWND(uintptr(popup.NativeWindow())); hwnd != 0 {
			w32.SetWindowPos(hwnd, w32.HWND_TOPMOST, 0, 0, 0, 0, w32.SWP_NOMOVE|w32.SWP_NOSIZE|w32.SWP_NOACTIVATE)
		}
	})
}

// Use physical coordinates throughout, including on monitors left of the primary
// screen. Anchor the menu corner directly to the right-click pointer within the
// monitor bounds (including over the taskbar, matching Win32 TrackPopupMenuEx).
func trayBounds(x, y int, monitor trayRect, dpi int, rightAlign bool) (int, int, int, int) {
	scale := func(v int) int { return (v*dpi + 48) / 96 }
	w, h := scale(216), scale(148)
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

func positionTray(popup *application.WebviewWindow) bool {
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
	r := info.RcMonitor
	bounds := trayRect{left: int(r.Left), top: int(r.Top), right: int(r.Right), bottom: int(r.Bottom)}
	rightAlign := w32.GetSystemMetrics(w32.SM_MENUDROPALIGNMENT) != 0
	px, py, w, h := trayBounds(x, y, bounds, int(dx), rightAlign)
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
