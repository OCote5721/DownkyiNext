//go:build windows

package main

import (
	"os"
	"unsafe"

	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/w32"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const (
	dwmwaUseImmersiveDarkMode = 20
	dwmwaBorderColor          = 34
	dwmwaCaptionColor         = 35
	dwmwaTextColor            = 36
)

var windowsBuild = windows.RtlGetVersion().BuildNumber

// The decorated main window has no menu. Account for its non-client area
// before Wails applies the minimum on each monitor. The tray is frameless.
func includeWindowFrame(options *application.WebviewWindowOptions) {
	adjust := windows.NewLazySystemDLL("user32.dll").NewProc("AdjustWindowRectExForDpi")
	if adjust.Find() != nil {
		return
	}
	width, height := options.MinWidth, options.MinHeight
	// One logical minimum covers the standard 100–400% scales. Windows
	// rounds the caption and borders independently for each DPI.
	for dpi := 96; dpi <= 384; dpi += 24 {
		var r w32.RECT
		ok, _, _ := adjust.Call(uintptr(unsafe.Pointer(&r)), w32.WS_OVERLAPPEDWINDOW, 0, 0, uintptr(dpi))
		if ok != 0 {
			options.MinWidth = max(options.MinWidth, minOuterDIP(width, int(r.Right-r.Left), dpi))
			options.MinHeight = max(options.MinHeight, minOuterDIP(height, int(r.Bottom-r.Top), dpi))
		}
	}
}

func configureBackdrop(options *application.WebviewWindowOptions) bool {
	// Older Wails targets fall back to BlurBehind. Keep the solid surface instead.
	includeWindowFrame(options)
	if windowsBuild < 22000 {
		options.Windows.CustomTheme = application.ThemeSettings{}
	}
	if !allowBackdrop(windowsBuild, w32.SupportsBackdropTypes(), transparencyEnabled(), os.Getenv("DOWNKYI_DISABLE_MICA") == "1") {
		return false
	}
	options.BackgroundType = application.BackgroundTypeTranslucent
	options.Windows.BackdropType = application.Mica
	options.Windows.CustomTheme = application.ThemeSettings{}
	return true
}

// Wails requests the material without surfacing DWM failures. Only make
// the WebView transparent if this particular window got its requested type.
func activeBackdrop(window *application.WebviewWindow, expected application.BackdropType) bool {
	if window == nil || !transparencyEnabled() {
		return false
	}
	hwnd := w32.HWND(uintptr(window.NativeWindow()))
	if hwnd == 0 {
		return false
	}
	var actual application.BackdropType
	return w32.DwmGetWindowAttribute(hwnd, w32.DwmwaSystemBackdropType, unsafe.Pointer(&actual), unsafe.Sizeof(actual)) == 0 && actual == expected
}

func (s *DesktopService) trayTranslucent() bool {
	return s.mica && activeBackdrop(s.trayPopup, application.Acrylic)
}

func transparencyEnabled() bool   { return personalized("EnableTransparency", 1) }
func windowsSystemDarkMode() bool { return personalized("AppsUseLightTheme", 0) }

func personalized(name string, expected uint64) bool {
	key, err := registry.OpenKey(registry.CURRENT_USER, `Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`, registry.QUERY_VALUE)
	if err != nil {
		return false
	}
	defer key.Close()
	val, _, err := key.GetIntegerValue(name)
	return err == nil && val == expected
}

func setDwmUint32(hwnd uintptr, attr uint32, value uint32) {
	w32.DwmSetWindowAttribute(w32.HWND(hwnd), w32.DWMWINDOWATTRIBUTE(attr), unsafe.Pointer(&value), unsafe.Sizeof(value))
}

func resolveDarkTheme(theme string, systemDark bool) bool {
	return theme == "dark" || (theme != "light" && systemDark)
}

func isDarkTheme(theme string) bool {
	return resolveDarkTheme(theme, windowsSystemDarkMode())
}

func windowsBackgroundColour(dark bool) application.RGBA {
	if dark {
		return application.NewRGB(32, 32, 32)
	}
	return application.NewRGB(243, 243, 243)
}

func initialBackgroundColour(theme string) application.RGBA {
	return windowsBackgroundColour(isDarkTheme(theme))
}

func syncTrayDWM(popup *application.WebviewWindow, theme string, translucent bool) {
	if popup == nil || windowsBuild < 22000 {
		return
	}
	hwnd := uintptr(popup.NativeWindow())
	if hwnd == 0 {
		return
	}
	dark := isDarkTheme(theme)
	var darkFlag uint32
	if dark {
		darkFlag = 1
	}
	setDwmUint32(hwnd, dwmwaUseImmersiveDarkMode, darkFlag)
	if translucent {
		// Restore DWM default border color when Acrylic supplies the backdrop.
		setDwmUint32(hwnd, dwmwaBorderColor, 0xFFFFFFFF)
		return
	}
	if dark {
		setDwmUint32(hwnd, dwmwaBorderColor, 0x00454545)
	} else {
		setDwmUint32(hwnd, dwmwaBorderColor, 0x00d0d0d0)
	}
}

func (s *DesktopService) syncToolbar(_ int, _, _ bool, theme string) bool {
	syncTrayDWM(s.trayPopup, theme, s.trayTranslucent())
	if s.window == nil {
		return false
	}
	hwnd := uintptr(s.window.NativeWindow())
	if hwnd == 0 {
		return false
	}
	dark := isDarkTheme(theme)
	var darkFlag uint32
	if dark {
		darkFlag = 1
	}
	setDwmUint32(hwnd, dwmwaUseImmersiveDarkMode, darkFlag)
	if windowsBuild < 22000 || s.mica {
		// DWM supplies caption, border and text colours for the active material.
		return false
	}
	if dark {
		setDwmUint32(hwnd, dwmwaCaptionColor, 0x0027292a)
		setDwmUint32(hwnd, dwmwaTextColor, 0x00eef0f1)
		setDwmUint32(hwnd, dwmwaBorderColor, 0x00363839)
	} else {
		setDwmUint32(hwnd, dwmwaCaptionColor, 0x00ebedee)
		setDwmUint32(hwnd, dwmwaTextColor, 0x00212324)
		setDwmUint32(hwnd, dwmwaBorderColor, 0x00cfd2d4)
	}
	return false
}

func (*DesktopService) openQueueMenu(int, float64, float64, float64, []QueueMenuItem) int { return -2 }

func (*DesktopService) confirmAction(string, string, string, string, string, bool) int { return -2 }
