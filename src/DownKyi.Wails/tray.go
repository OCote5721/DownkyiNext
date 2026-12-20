package main

import (
	"fmt"

	"downkyinext.local/app/queue"
)

type trayState struct {
	Theme       string `json:"theme"`
	Font        string `json:"font"`
	Count       int    `json:"count"`
	Translucent bool   `json:"translucent"`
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

// Both platform menus restore the window before routing through the frontend's
// modal guard. Quitting must use the normal queue shutdown path.
func (s *DesktopService) trayAction(show func()) func(string) {
	app := s.app
	return func(command string) {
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
}
