package main

import (
	"sync/atomic"

	"downkyinext.local/app/queue"
	"github.com/wailsapp/wails/v3/pkg/application"
)

type exitMode int

const (
	normalExit exitMode = iota
	confirmedExit
	automaticExit
)

// Only a completed shutdown or the explicit save-error override approves
// termination. A long press merely confirms cancelling media work.
type exitCoordinator struct {
	jobs           *queue.Queue
	tools          *toolQueue
	busy, approved atomic.Bool
	quit, show     func()
	askCancel      func(confirm, stay func())
	saveFailed     func(err error, retry, stay, discard func())
}

func (c *exitCoordinator) installDialogs(app *application.App) {
	c.askCancel = func(confirm, stay func()) {
		dialog := app.Dialog.Warning().SetTitle("退出 DownKyi Next？").
			SetMessage("当前媒体处理将取消，等待中的媒体任务将清空。下载任务会暂停并保存进度。")
		dialog.AddButton("留在应用").SetAsDefault().SetAsCancel().OnClick(stay)
		dialog.AddButton("取消任务并退出").OnClick(confirm)
		dialog.Show()
	}
	c.saveFailed = func(err error, retry, stay, discard func()) {
		dialog := app.Dialog.Warning().SetTitle("无法保存下载队列").SetMessage(err.Error())
		dialog.AddButton("重试").SetAsDefault().OnClick(retry)
		dialog.AddButton("留在应用").SetAsCancel().OnClick(stay)
		dialog.AddButton("仍然退出").OnClick(discard)
		dialog.Show()
	}
}

func (c *exitCoordinator) shouldQuit() bool {
	if c.approved.Load() {
		return true
	}
	c.request(normalExit)
	return false
}

func (c *exitCoordinator) request(mode exitMode) {
	if c.busy.CompareAndSwap(false, true) {
		go c.prepare(mode)
	}
}

func (c *exitCoordinator) prepare(mode exitMode) {
	q := c.tools
	q.mu.Lock()
	active := q.running || len(q.pending) > 0
	if mode == automaticExit && (active || q.lastError != "") {
		// Arming the callback and releasing busy must be atomic with respect
		// to worker completion. Never interrupt a media batch on auto-exit.
		if active && !q.interrupted && q.lastError == "" {
			q.afterSuccess = func() { c.request(automaticExit) }
		}
		c.busy.Store(false)
		q.mu.Unlock()
		return
	}
	q.afterSuccess = nil
	if active && mode == normalExit {
		q.mu.Unlock()
		c.askCancel(func() { go c.prepare(confirmedExit) }, func() { c.busy.Store(false); c.show() })
		return
	}
	q.shuttingDwn = true
	q.pending = nil
	cancel := q.cancelCurr
	q.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	var err error
	if mode == automaticExit {
		var ready bool
		ready, err = c.jobs.CloseIfDrained()
		if !ready {
			c.resumeTools()
			return
		}
	} else {
		err = c.jobs.Close()
	}
	q.workers.Wait()
	c.finish(err)
}

func (c *exitCoordinator) resumeTools() {
	c.tools.mu.Lock()
	c.tools.shuttingDwn = false
	c.tools.mu.Unlock()
	c.busy.Store(false)
}

func (c *exitCoordinator) finish(err error) {
	approve := func() { c.approved.Store(true); go c.quit() }
	if err == nil {
		approve()
		return
	}
	c.saveFailed(err, func() { go func() { c.finish(c.jobs.Close()) }() }, func() {
		c.jobs.Reopen()
		c.resumeTools()
		c.show()
	}, approve)
}
