//go:build windows

package main

import (
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows/registry"
)

const (
	dwmwaUseImmersiveDarkMode = 20
	dwmwaBorderColor          = 34
	dwmwaCaptionColor         = 35
	dwmwaTextColor            = 36
)

var (
	dwmapi                  = syscall.NewLazyDLL("dwmapi.dll")
	procDwmSetWindowAttr    = dwmapi.NewProc("DwmSetWindowAttribute")
)

func windowsSystemDarkMode() bool {
	key, err := registry.OpenKey(registry.CURRENT_USER, `Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`, registry.QUERY_VALUE)
	if err != nil {
		return false
	}
	defer key.Close()
	val, _, err := key.GetIntegerValue("AppsUseLightTheme")
	if err != nil {
		return false
	}
	return val == 0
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
		setDwmUint32(hwnd, dwmwaUseImmersiveDarkMode, darkFlag)
		setDwmUint32(hwnd, dwmwaCaptionColor, 0x0027292a)
		setDwmUint32(hwnd, dwmwaTextColor, 0x00eef0f1)
		setDwmUint32(hwnd, dwmwaBorderColor, 0x00363839)
	} else {
		setDwmUint32(hwnd, dwmwaUseImmersiveDarkMode, darkFlag)
		setDwmUint32(hwnd, dwmwaCaptionColor, 0x00ebedee)
		setDwmUint32(hwnd, dwmwaTextColor, 0x00212324)
		setDwmUint32(hwnd, dwmwaBorderColor, 0x00cfd2d4)
	}
	return false
}

func (*DesktopService) openQueueMenu(float64, float64, float64, []QueueMenuItem) int { return -2 }

func (*DesktopService) confirmAction(string, string, string, string) int { return -2 }
