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
	tray := app.SystemTray.New().SetIcon(appIcon).SetMenu(menu).OnClick(show)
	state, tip := traySummary(s.jobs.Snapshot())
	tray.SetTooltip(tip)
	var popup *application.WebviewWindow
	var ready bool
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
	tray.OnRightClick(func() {
		if popup.IsVisible() {
			popup.Hide()
			return
		}
		if !ready || w32.GetKeyState(w32.VK_SHIFT) < 0 || !positionTray(popup) {
			tray.ShowMenu()
			return
		}
		popup.EmitEvent("tray:open", state)
		popup.Show().Focus()
		if !popup.IsFocused() {
			popup.Hide()
			tray.ShowMenu()
		}
	})
}

// Use physical coordinates throughout, including on monitors left of the primary
// screen. Anchor a corner to the cursor like native Windows context menus,
// flipping at work-area edges instead of centering on the pointer.
func trayBounds(x, y, left, top, right, bottom, dpi int, rightAlign bool) (int, int, int, int) {
	scale := func(v int) int { return (v*dpi + 48) / 96 }
	w, h, edge := scale(216), scale(148), scale(4)
	minX, maxX := left+edge, right-w-edge
	if minX > maxX {
		minX, maxX = left, max(left, right-w)
	}
	minY, maxY := top+edge, bottom-h-edge
	if minY > maxY {
		minY, maxY = top, max(top, bottom-h)
	}

	var px int
	if rightAlign {
		if x-w >= minX {
			px = x - w
		} else {
			px = x
		}
	} else {
		if x+w <= right-edge {
			px = x
		} else {
			px = x - w
		}
	}
	px = max(minX, min(px, maxX))

	var py int
	if y-h >= minY {
		py = y - h
	} else {
		py = y + 1
	}
	py = max(minY, min(py, maxY))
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
	r := info.RcWork
	rightAlign := w32.GetSystemMetrics(w32.SM_MENUDROPALIGNMENT) != 0
	px, py, w, h := trayBounds(x, y, int(r.Left), int(r.Top), int(r.Right), int(r.Bottom), int(dx), rightAlign)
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
