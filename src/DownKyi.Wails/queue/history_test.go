package queue

import (
	"strings"
	"testing"

	"downkyinext.local/app/download"
)

func TestDuplicateSettingsAfterRestart(t *testing.T) {
	dir := t.TempDir()
	q := Open(dir, nil)
	custom := true
	a := download.DefaultDanmakuStyle()
	a.CustomResolution = &custom
	req := download.Request{Input: "av1", Directory: dir, Content: "both", Container: "mkv", Attachments: download.AttachmentOptions{Danmaku: "ass", Style: a}}
	q.state.Jobs = []Job{{ID: strings.Repeat("A", 26), Source: "av1", CID: 123, Status: Paused, Request: req}}
	if err := q.Close(); err != nil {
		t.Fatal(err)
	}
	next := Open(dir, nil)
	if !next.duplicateConfig(123, "av1", req) {
		t.Fatal("same resolution lost across restart")
	}
	if next.duplicateConfig(123, "ss1", req) {
		t.Fatal("different media type")
	}
	req.Attachments.Style.Width++
	if next.duplicateConfig(123, "av1", req) {
		t.Fatal("different output settings")
	}
	req.Attachments.Style.Width--
	req.Attachments.EmbedSubtitle = true
	if !next.duplicateConfig(123, "av1", req) {
		t.Fatal("disabled subtitle option changed output")
	}
}

func TestExternalResumeReusesWorker(t *testing.T) {
	q := Open(t.TempDir(), nil)
	id := strings.Repeat("A", 26)
	q.state.Jobs = []Job{{ID: id, Status: Running}}
	q.workers[id] = &worker{}
	resume := make(chan struct{}, 1)
	q.progress(id, download.Progress{Stage: "downloading", Bytes: 3, Total: 10, ResumeAria: resume})
	if q.Snapshot().Jobs[0].Status != Paused {
		t.Fatal("pause not reflected")
	}
	if err := q.ActAll("resume"); err != nil {
		t.Fatal(err)
	}
	select {
	case <-resume:
	default:
		t.Fatal("existing worker not notified")
	}
	q.progress(id, download.Progress{Stage: "downloading", Bytes: 5, Total: 10})
	if j := q.Snapshot().Jobs[0]; j.Status != Running || j.Total != 10 || j.Bytes != 5 {
		t.Fatalf("resume: %+v", j)
	}
}
