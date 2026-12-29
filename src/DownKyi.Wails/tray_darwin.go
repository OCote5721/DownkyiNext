package main

/*
#include <stdlib.h>
void installDownKyiTray(void);
void setDownKyiProgress(int state, int percent);
void updateDownKyiTray(int count, const char *tip);
*/
import "C"

import (
	"sync/atomic"
	"time"
	"unsafe"

	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/events"
)

// Assigned before app.Run, like the application's one process-wide status item.
var macTrayAction func(string)

func (s *DesktopService) installTray(show func()) {
	macTrayAction = s.trayAction(func() {
		s.window.UnMinimise()
		show()
	})
	var pending, stopped atomic.Bool
	var previous string // AppKit thread only
	var last taskProgress
	refresh := func() {
		if stopped.Load() {
			return
		}
		snap := s.jobs.Snapshot()
		state, tip := traySummary(snap)
		progress := downloadProgress(snap.Jobs)
		application.InvokeAsync(func() {
			if stopped.Load() {
				return
			}
			if progress != last {
				C.setDownKyiProgress(C.int(progress.state), C.int(progress.percent))
				last = progress
			}
			if tip == previous {
				return
			}
			previous = tip
			text := C.CString(tip)
			defer C.free(unsafe.Pointer(text))
			C.updateDownKyiTray(C.int(state.Count), text)
		})
	}
	s.app.Event.OnApplicationEvent(events.Mac.ApplicationDidFinishLaunching, func(*application.ApplicationEvent) {
		application.InvokeSync(func() { C.installDownKyiTray() })
		// Coalesce progress notifications even when the main window is hidden.
		s.app.Event.On("downloads:changed", func(*application.CustomEvent) {
			if stopped.Load() || pending.Swap(true) {
				return
			}
			time.AfterFunc(750*time.Millisecond, func() {
				pending.Store(false)
				refresh()
			})
		})
		refresh()
	})
	s.app.OnShutdown(func() { stopped.Store(true) })
}

//export downKyiTrayCommand
func downKyiTrayCommand(command *C.char) {
	// Leave AppKit's menu tracking loop before showing a window or quitting.
	go macTrayAction(C.GoString(command))
}
