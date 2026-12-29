package queue

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"sync"
	"time"

	"downkyinext.local/app/download"
)

func (q *Queue) Act(id, action string) error {
	return q.apply(map[string]bool{id: true}, action, false)
}

func (q *Queue) ActAll(action string) error {
	if !slices.Contains([]string{"pause", "resume", "cancel"}, action) {
		return errors.New("不支持该批量操作")
	}
	return q.apply(nil, action, true)
}

// A nil filter means all jobs internally. An empty confirmation must select none.
func selectedIDs(ids []string) map[string]bool {
	selected := make(map[string]bool, len(ids))
	for _, id := range ids {
		selected[id] = true
	}
	return selected
}

func (q *Queue) CancelSelected(ids []string) error {
	return q.apply(selectedIDs(ids), "cancel", true)
}

func eligible(status, action string, batch bool) bool {
	switch action {
	case "pause":
		return status == Running || status == Waiting
	case "resume", "retry":
		return status == Paused || !batch && status == Failed
	case "cancel":
		return status == Running || status == Waiting || status == Paused || status == cancelPending || !batch && status == Failed
	case "remove":
		return status == Failed || status == Canceled || status == Completed
	}
	return false
}

// Persist the whole selection before stopping workers. A stalled RPC must not
// prevent other entries from receiving the action, or block queue snapshots.
func (q *Queue) apply(selected map[string]bool, action string, batch bool) error {
	q.mu.Lock()
	defer q.mu.Unlock()
	defer q.finishBatch(false)
	if q.closing {
		return errors.New("队列正在关闭")
	}
	next := q.state
	next.Jobs = slices.Clone(next.Jobs)
	after := Paused
	if action == "cancel" {
		after = Canceled
	}
	var stop []*worker
	var resume []chan<- struct{}
	var confirm, cleanup []Job
	changed := false
	for i := range next.Jobs {
		job := &next.Jobs[i]
		if selected != nil && !selected[job.ID] {
			continue
		}
		if !eligible(job.Status, action, batch) {
			if batch {
				continue
			}
			return errors.New("任务当前无法执行该操作")
		}
		changed = true
		job.Stage, job.Error, job.StopAs, job.Speed = "", "", "", 0
		switch action {
		case "resume", "retry":
			if w := q.workers[job.ID]; w != nil && w.resumeAria != nil {
				resume = append(resume, w.resumeAria)
			} else {
				job.Status = Waiting
			}
			job.Request.FFmpegPath = next.Settings.FFmpegPath
		case "pause", "cancel", "remove":
			if w := q.workers[job.ID]; w != nil {
				job.Status, job.StopAs = stopping, after
				stop = append(stop, w)
			} else if action == "pause" {
				job.Status = Paused
			} else if job.Request.External.Endpoint != "" && (action == "cancel" || job.Status == Failed) {
				job.Status, job.StopAs = stopping, Canceled
				confirm = append(confirm, *job)
			} else {
				cleanup = append(cleanup, *job)
				if action == "remove" {
					next.Jobs = slices.Delete(next.Jobs, i, i+1)
				} else {
					job.Status = Canceled
				}
			}
		}
		if !batch {
			break
		}
	}
	if !changed {
		if batch {
			return nil
		}
		return errors.New("任务不存在")
	}
	if err := q.commit(next); err != nil {
		return err
	}
	if action == "cancel" {
		q.drainFailed = true
	}
	for _, ch := range resume {
		select {
		case ch <- struct{}{}:
		default:
		}
	}
	for _, w := range stop {
		w.after = after
		w.cancel()
	}
	q.schedule()
	if len(confirm) == 0 && len(cleanup) == 0 {
		return nil
	}
	q.finished.Add(1)
	defer q.finished.Done()
	q.mu.Unlock()
	for _, job := range cleanup {
		download.Cleanup(q.work(job))
	}
	results := q.confirmStops(confirm)
	q.mu.Lock()
	if len(confirm) == 0 {
		return nil
	}

	return q.mergeStops(results, action == "remove")
}

// mergeStops runs with q.mu held. Jobs can move while a batch waits for RPC.
func (q *Queue) mergeStops(results map[string]error, remove bool) error {
	next := q.state
	next.Jobs = slices.Clone(next.Jobs)
	var failures []error
	var confirmed []Job
	for i := range next.Jobs {
		job := &next.Jobs[i]
		err, found := results[job.ID]
		if !found {
			continue
		}
		job.StopAs = ""
		if err != nil {
			job.Status, job.Error = cancelPending, err.Error()
			failures = append(failures, fmt.Errorf("%s: %w", job.Title, err))
			continue
		}
		job.Status = Canceled
		confirmed = append(confirmed, *job)
		if remove {
			next.Jobs = slices.Delete(next.Jobs, i, i+1)
			break
		}
	}
	if err := q.commit(next); err != nil {
		// The durable stop intent will also restore as pending after restart.
		for i := range q.state.Jobs {
			job := &q.state.Jobs[i]
			if _, found := results[job.ID]; found {
				job.Status, job.StopAs, job.Error = cancelPending, "", err.Error()
			}
		}
		q.changed()
		return err
	}
	q.mu.Unlock()
	for _, job := range confirmed {
		download.Cleanup(q.work(job))
	}
	q.mu.Lock()
	return errors.Join(failures...)
}

// Limit both parallelism and the entire batch's wait for an unavailable engine.
func (q *Queue) confirmStops(jobs []Job) map[string]error {
	if len(jobs) == 0 {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	results := make([]error, len(jobs))
	limit := make(chan struct{}, 3)
	var group sync.WaitGroup
	for i, job := range jobs {
		limit <- struct{}{}
		group.Go(func() {
			defer func() { <-limit }()
			if ctx.Err() != nil {
				results[i] = ctx.Err()
				return
			}
			results[i] = download.CancelExternal(ctx, job.Request.External, q.work(job))
		})
	}
	group.Wait()
	byID := make(map[string]error, len(jobs))
	for i, job := range jobs {
		byID[job.ID] = results[i]
	}
	return byID
}
