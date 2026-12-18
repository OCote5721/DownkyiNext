package main

import (
	"errors"
	"runtime"
	"slices"
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
)

// LOGFONTW is also the first field of ENUMLOGFONTEXW.
type logFont struct {
	metrics                               [5]int32
	italic, underline, strikeOut, charset byte
	output, clip, quality, pitch          byte
	face                                  [32]uint16
}

var (
	fontUser32      = windows.NewLazySystemDLL("user32.dll")
	getScreenDC     = fontUser32.NewProc("GetDC")
	releaseScreenDC = fontUser32.NewProc("ReleaseDC")
	enumFamilies    = windows.NewLazySystemDLL("gdi32.dll").NewProc("EnumFontFamiliesExW")
	fontCallback    = windows.NewCallback(collectFamily)
)

func collectFamily(font *logFont, _ uintptr, _ uintptr, names *map[string]string) uintptr {
	name := strings.TrimSpace(windows.UTF16ToString(font.face[:]))
	key := strings.ToLower(name)
	if font.charset != 2 && name != "" && !strings.HasPrefix(name, "@") &&
		!strings.ContainsAny(name, ",\r\n") && !strings.HasPrefix(key, "wingdings") &&
		key != "webdings" && key != "symbol" && key != "segoe mdl2 assets" && key != "segoe fluent icons" {
		(*names)[key] = name
	}
	return 1
}

func installedFonts() ([]string, error) {
	// ReleaseDC must run on the thread that acquired this screen DC.
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	dc, _, _ := getScreenDC.Call(0)
	if dc == 0 {
		return nil, errors.New("无法获取屏幕设备上下文")
	}
	defer releaseScreenDC.Call(0, dc)
	filter := logFont{charset: 1} // DEFAULT_CHARSET, all families
	names := make(map[string]string)
	enumFamilies.Call(dc, uintptr(unsafe.Pointer(&filter)), fontCallback, uintptr(unsafe.Pointer(&names)), 0)
	if len(names) == 0 {
		return nil, errors.New("未能读取本机字体")
	}
	list := make([]string, 0, len(names))
	for _, name := range names {
		list = append(list, name)
	}
	slices.Sort(list)
	return list, nil
}
