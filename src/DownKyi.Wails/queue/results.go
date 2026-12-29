package queue

// BatchResult contains only outcomes from this run. Never derive notifications
// from saved jobs, which can be restored, removed or retried at any time.
type BatchResult struct {
	Completed, Failed int
}

func (q *Queue) SetOnResult(handler func(BatchResult)) {
	q.mu.Lock()
	defer q.mu.Unlock()
	q.onResult = handler
}

// The caller holds q.mu. A successful retry resolves only its own failure.
func (q *Queue) outcome(id, status string) {
	switch status {
	case Failed:
		if q.failures == nil {
			q.failures = make(map[string]bool)
		}
		q.failures[id] = true
	case Completed:
		delete(q.failures, id)
	default:
		return
	}
	if q.onResult != nil && q.state.Settings.DownloadNotifications && !q.closing {
		if q.results == nil {
			q.results = make(map[string]string)
		}
		q.results[id] = status
	}
}

// Called after a worker stops or the last runnable task is paused/cancelled.
// Dispatch off the scheduling lock. Shutdown waits for notification submission
// alongside worker cleanup, while the exit coordinator can already watch the toolbox.
func (q *Queue) finishBatch(completed bool) {
	auto := completed && !q.drainFailed && len(q.failures) == 0 && q.state.Settings.QuitWhenDone && q.onDrained != nil
	if q.closing || (len(q.results) == 0 && !auto) {
		return
	}
	for _, job := range q.state.Jobs {
		switch job.Status {
		case Waiting, Running, stopping:
			return
		case Paused, cancelPending:
			auto = false
		}
	}
	var result BatchResult
	for _, status := range q.results {
		if status == Completed {
			result.Completed++
		} else {
			result.Failed++
		}
	}
	q.results = nil
	if notify := q.onResult; notify != nil && result != (BatchResult{}) {
		q.finished.Go(func() { notify(result) })
	}
	if auto {
		q.drained = true
		go q.onDrained()
	}
}
