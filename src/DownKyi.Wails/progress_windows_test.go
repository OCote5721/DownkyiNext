package main

import (
	"os"
	"runtime"
	"syscall"
	"testing"

	"github.com/wailsapp/wails/v3/pkg/w32"
)

// An interactive Explorer session is required. The test owns its hidden HWND.
func TestWindowsTaskbarProgress(t *testing.T) {
	if os.Getenv("DOWNKYI_TEST_TASKBAR") != "1" {
		t.Skip("requires Explorer")
	}
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	class, _ := syscall.UTF16PtrFromString("STATIC")
	window := w32.CreateWindowEx(0, class, nil, 0, 0, 0, 100, 100, 0, 0, w32.GetModuleHandle(""), nil)
	if window == 0 {
		t.Fatal("window creation failed")
	}
	defer w32.DestroyWindow(window)
	for _, p := range []taskProgress{{progressBusy, 0}, {progressActive, 42}, {progressPaused, 42}, {}} {
		if !setTaskProgress(uintptr(window), p) {
			t.Fatalf("ITaskbarList3 failed for %+v", p)
		}
	}
}
