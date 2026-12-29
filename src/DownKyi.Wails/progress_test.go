package main

import (
	"downkyinext.local/app/queue"
	"strings"
	"testing"
)

func TestDownloadProgress(t *testing.T) {
	a := queue.Job{Status: queue.Running, Stage: "downloading", Bytes: 10, Total: 100}
	b := queue.Job{Status: queue.Running, Stage: "downloading", Bytes: 190, Total: 300, Estimated: true}
	paused := queue.Job{Status: queue.Paused, Bytes: 50, Total: 100}
	for _, tc := range []struct {
		jobs []queue.Job
		want taskProgress
	}{
		{nil, taskProgress{}},
		{[]queue.Job{{Status: queue.Completed}, {Status: queue.Canceled}, {Status: queue.Failed}}, taskProgress{}},
		{[]queue.Job{a, b, paused, {Status: queue.Waiting}}, taskProgress{progressActive, 50}},
		{[]queue.Job{a, {Status: queue.Running, Stage: "downloading"}}, taskProgress{progressBusy, 0}},
		{[]queue.Job{{Status: queue.Running, Stage: "muxing", Total: 99}}, taskProgress{progressBusy, 0}},
		{[]queue.Job{{Status: queue.Running, Stage: "downloading", Bytes: 110, Total: 100}}, taskProgress{progressActive, 99}},
		{[]queue.Job{paused}, taskProgress{progressPaused, 50}},
		{[]queue.Job{{Status: queue.Paused}}, taskProgress{progressPaused, 0}},
	} {
		snap := queue.Snapshot{Jobs: tc.jobs}
		if got := downloadProgress(snap); got != (taskProgress{}) {
			t.Fatalf("disabled progress: %+v", got)
		}
		snap.Settings.ShowSystemProgress = true
		if got := downloadProgress(snap); got != tc.want {
			t.Fatalf("got %+v want %+v", got, tc.want)
		}
	}
}

func TestDownloadNotices(t *testing.T) {
	for _, tc := range []struct {
		result      queue.BatchResult
		title, part string
	}{
		{queue.BatchResult{Completed: 2}, "下载完成", "保存 2 项"},
		{queue.BatchResult{Failed: 1}, "下载失败", "1 项失败"},
		{queue.BatchResult{Completed: 3, Failed: 1}, "部分下载失败", "3 项，1 项失败"},
	} {
		n := downloadNotice(tc.result)
		if n.Title != tc.title || !strings.Contains(n.Body, tc.part) || n.Data != nil || n.ID != "downloads" {
			t.Fatalf("%+v", n)
		}
	}
}
