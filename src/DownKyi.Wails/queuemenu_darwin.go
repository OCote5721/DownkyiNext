package main

/*
#include <stdlib.h>
#include <stdint.h>
void showDownKyiAlert(void*, const char*, const char*, const char*, const char*, const char*, int, uintptr_t);
int showDownKyiQueueMenu(void*, double, double, double, const char*);
*/
import "C"

import (
	"encoding/json"
	"runtime/cgo"
	"unsafe"

	"github.com/wailsapp/wails/v3/pkg/application"
)

func (s *DesktopService) openQueueMenu(right, top, bottom float64, items []QueueMenuItem) int {
	data, err := json.Marshal(items)
	if err != nil || len(items) == 0 {
		return -2
	}
	payload := C.CString(string(data))
	defer C.free(unsafe.Pointer(payload))
	return application.InvokeSyncWithResult(func() int {
		return int(C.showDownKyiQueueMenu(s.window.NativeWindow(), C.double(right), C.double(top), C.double(bottom), payload))
	})
}

func (s *DesktopService) confirmAction(title, message, confirm, cancel, alternative string, informational bool) int {
	result := make(chan int, 1)
	handle := cgo.NewHandle(result)
	defer handle.Delete()
	application.InvokeSync(func() {
		t, m, yes, no, alt := C.CString(title), C.CString(message), C.CString(confirm), C.CString(cancel), C.CString(alternative)
		defer C.free(unsafe.Pointer(t))
		defer C.free(unsafe.Pointer(m))
		defer C.free(unsafe.Pointer(yes))
		defer C.free(unsafe.Pointer(no))
		defer C.free(unsafe.Pointer(alt))
		var info C.int
		if informational {
			info = 1
		}
		C.showDownKyiAlert(s.window.NativeWindow(), t, m, yes, no, alt, info, C.uintptr_t(handle))
	})
	// Wait on the binding goroutine, leaving the AppKit event loop responsive.
	return <-result
}

//export downKyiAlertResult
func downKyiAlertResult(handle C.uintptr_t, confirmed C.int) {
	cgo.Handle(handle).Value().(chan int) <- int(confirmed)
}
