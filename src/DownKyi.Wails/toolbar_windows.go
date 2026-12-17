//go:build windows

package main

import (
	"os"
	"syscall"
	"unsafe"

	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/w32"
	"golang.org/x/sys/windows/registry"
)

const (
	dwmwaUseImmersiveDarkMode = 20
	dwmwaBorderColor          = 34
	dwmwaCaptionColor         = 35
	dwmwaTextColor            = 36
)

var (
	dwmapi               = syscall.NewLazyDLL("dwmapi.dll")
	procDwmSetWindowAttr = dwmapi.NewProc("DwmSetWindowAttribute")
)

func configureBackdrop(options *application.WebviewWindowOptions) bool {
	// Older Wails targets fall back to BlurBehind. Keep the solid surface instead.
	if !w32.SupportsBackdropTypes() || os.Getenv("DOWNKYI_DISABLE_MICA") == "1" || !transparencyEnabled() {
		return false
	}
	options.BackgroundType = application.BackgroundTypeTranslucent
	options.Windows.BackdropType = application.Mica
	options.Windows.CustomTheme = application.ThemeSettings{}
	return true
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
	_, _, _ = procDwmSetWindowAttr.Call(hwnd, uintptr(attr), uintptr(unsafe.Pointer(&value)), unsafe.Sizeof(value))
}

func (s *DesktopService) syncToolbar(_ int, _, _ bool, theme string) bool {
	if s.window == nil {
		return false
	}
	hwnd := uintptr(s.window.NativeWindow())
	if hwnd == 0 {
		return false
	}
	dark := theme == "dark" || (theme != "light" && windowsSystemDarkMode())
	var darkFlag uint32
	if dark {
		darkFlag = 1
	}
	setDwmUint32(hwnd, dwmwaUseImmersiveDarkMode, darkFlag)
	if s.mica {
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

func (*DesktopService) openQueueMenu(float64, float64, float64, []QueueMenuItem) int { return -2 }

func (*DesktopService) confirmAction(string, string, string, string) int { return -2 }
