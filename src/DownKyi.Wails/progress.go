package main

import "downkyinext.local/app/queue"

type taskProgress struct {
	state   int
	percent int
}

const (
	progressIdle = iota
	progressBusy
	progressActive
	progressPaused
)

// Report the byte-weighted progress of current transfers, not the size of
// download history. Unknown totals and final processing have no honest ratio.
func downloadProgress(snap queue.Snapshot) taskProgress {
	if !snap.Settings.ShowSystemProgress {
		return taskProgress{}
	}
	var transferred, total, pausedBytes, pausedTotal float64
	var paused, waiting bool
	for _, j := range snap.Jobs {
		switch j.Status {
		case queue.Running:
			if j.Stage != "downloading" || j.Total <= 0 {
				return taskProgress{state: progressBusy}
			}
			transferred += float64(min(max(0, j.Bytes), j.Total))
			total += float64(j.Total)
		case queue.Paused:
			paused = true
			if j.Total > 0 {
				pausedBytes += float64(min(max(0, j.Bytes), j.Total))
				pausedTotal += float64(j.Total)
			}
		case queue.Waiting:
			waiting = true
		}
	}
	switch {
	case total > 0:
		return taskProgress{progressActive, min(99, int(100*transferred/total))}
	case waiting:
		return taskProgress{state: progressBusy}
	case paused:
		return taskProgress{progressPaused, min(99, int(100*pausedBytes/max(1, pausedTotal)))}
	default:
		return taskProgress{}
	}
}
