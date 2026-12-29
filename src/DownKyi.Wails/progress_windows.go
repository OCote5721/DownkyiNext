package main

import (
	"syscall"
	"unsafe"

	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/w32"
)

// ITaskbarList3 extends ITaskbarList2's nine slots. Wails exposes creation,
// HrInit and Release but has no Go wrappers for these two methods.
type taskbarVTable struct {
	base               [9]uintptr
	setValue, setState uintptr
}

type taskbarProgress struct {
	last taskProgress
}

// Called on the WebView STA. Reapply after restoring a hidden taskbar button.
func (t *taskbarProgress) update(window *application.WebviewWindow, p taskProgress, force bool) {
	if p == t.last && (!force || p.state == progressIdle) {
		return
	}
	hwnd := uintptr(window.NativeWindow())
	if hwnd == 0 {
		return
	}
	if setTaskProgress(hwnd, p) {
		t.last = p
	}
}

func setTaskProgress(hwnd uintptr, p taskProgress) bool {
	bar, err := w32.NewTaskbarList3()
	if err != nil {
		return false
	}
	defer bar.Release()
	table := *(**taskbarVTable)(unsafe.Pointer(bar))
	const (
		noProgress    = 0
		indeterminate = 1
		normal        = 2
		paused        = 8
	)
	state := uintptr(noProgress)
	switch p.state {
	case progressBusy:
		state = indeterminate
	case progressActive:
		state = normal
	case progressPaused:
		state = paused
	}
	// Both supported Windows targets pass ULONGLONG in a single register.
	if state == normal || state == paused {
		hr, _, _ := syscall.SyscallN(table.setValue, uintptr(unsafe.Pointer(bar)), hwnd, uintptr(max(1, p.percent)), 100)
		if int32(hr) < 0 {
			return false
		}
	}
	hr, _, _ := syscall.SyscallN(table.setState, uintptr(unsafe.Pointer(bar)), hwnd, state)
	return int32(hr) >= 0
}
