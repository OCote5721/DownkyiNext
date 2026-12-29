package main

import (
	"os"
	"sync/atomic"
	"time"
	"unsafe"

	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/events"
	"github.com/wailsapp/wails/v3/pkg/w32"
)

const trayName = "tray-menu"

func (s *DesktopService) installTray(show func()) {
	app := s.app
	action := s.trayAction(show)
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
	var taskbar taskbarProgress
	restore := func(*application.WindowEvent) {
		application.InvokeAsync(func() {
			taskbar.update(s.window, downloadProgress(s.jobs.Snapshot().Jobs), true)
		})
	}
	s.window.OnWindowEvent(events.Common.WindowShow, restore)
	s.window.OnWindowEvent(events.Common.WindowRestore, restore)
	s.window.OnWindowEvent(events.Common.WindowFocus, restore)
	tray.SetTooltip(tip)
	// Progress events can arrive many times per second. Coalesce them off the UI thread.
	var pending atomic.Bool
	app.Event.On("downloads:changed", func(*application.CustomEvent) {
		if pending.Swap(true) {
			return
		}
		time.AfterFunc(750*time.Millisecond, func() {
			pending.Store(false)
			snap := s.jobs.Snapshot()
			next, tooltip := traySummary(snap)
			progress := downloadProgress(snap.Jobs)
			application.InvokeAsync(func() {
				taskbar.update(s.window, progress, false)
				next.Translucent = s.trayTranslucent()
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
		Width: trayWidth, Height: trayHeight, Hidden: true, Frameless: true, DisableResize: true, AlwaysOnTop: true,
		// DWM can paint caption buttons behind the translucent WebView even when frameless.
		MinimiseButtonState: application.ButtonHidden, MaximiseButtonState: application.ButtonHidden,
		CloseButtonState: application.ButtonHidden,
		BackgroundColour: initialBackgroundColour(state.Theme),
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
			state.Translucent = s.trayTranslucent()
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
		next.Translucent = s.trayTranslucent()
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
	if !bounds.contains(x, y) {
		return false
	}
	rightAlign := w32.GetSystemMetrics(w32.SM_MENUDROPALIGNMENT) != 0
	px, py, w, h := trayBounds(x, y, bounds, int(dx), rightAlign)
	if w > bounds.right-bounds.left || h > bounds.bottom-bounds.top {
		return false
	}
	hwnd := w32.HWND(uintptr(popup.NativeWindow()))
	if hwnd == 0 || !w32.SetWindowPos(hwnd, w32.HWND_TOPMOST, px, py, w, h, w32.SWP_NOACTIVATE) {
		return false
	}
	// Moving across monitors with different DPI triggers WM_DPICHANGED inside
	// Wails's WndProc, which can overwrite the requested rect with the OS
	// suggested rect. Re-apply once settled on the target monitor.
	matches := func() bool {
		got := w32.GetWindowRect(hwnd)
		return got != nil && int(got.Left) == px && int(got.Top) == py &&
			int(got.Right-got.Left) == w && int(got.Bottom-got.Top) == h
	}
	return matches() || (w32.SetWindowPos(hwnd, w32.HWND_TOPMOST, px, py, w, h,
		w32.SWP_NOACTIVATE|w32.SWP_FRAMECHANGED) && matches())
}
