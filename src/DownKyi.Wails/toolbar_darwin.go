package main

/*
#include <stdbool.h>
bool updateDownKyiToolbar(void*, int, bool, bool, int, int);
*/
import "C"

import "github.com/wailsapp/wails/v3/pkg/application"

func (s *DesktopService) syncToolbar(tab int, loggedIn, modal bool, theme string, transfers int) bool {
	appearance := map[string]int{"light": 1, "dark": 2}[theme]
	return application.InvokeSyncWithResult(func() bool {
		return bool(C.updateDownKyiToolbar(s.window.NativeWindow(), C.int(tab), C.bool(loggedIn), C.bool(modal), C.int(appearance), C.int(transfers)))
	})
}

//export downKyiNavigate
func downKyiNavigate(index C.int) {
	pages := [...]string{"download", "queue", "settings", "login", "account", "tools"}
	if index >= 0 && int(index) < len(pages) {
		go application.Get().Event.Emit("navigation:open", pages[index])
	}
}
