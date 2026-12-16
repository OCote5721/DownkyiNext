package download

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestMuxFailureKeepsInputs(t *testing.T) {
	if _, err := exec.LookPath("ffmpeg"); err != nil {
		t.Skip("requires FFmpeg")
	}
	work := t.TempDir()
	req := Request{Directory: t.TempDir(), Content: "video", Input: "av123"}
	source := filepath.Join(work, "video.m4s")
	if err := os.WriteFile(source, []byte("invalid video"), 0600); err != nil {
		t.Fatal(err)
	}
	plan := muxPlan{Name: "sample", RequestID: muxRequestID(req), Bytes: 13}
	if err := plan.save(work, []stream{{name: "video.m4s"}}); err != nil {
		t.Fatal(err)
	}
	ctx, stop := context.WithCancel(t.Context())
	stop()
	if _, err := New().Run(ctx, req, work, nil); !errors.Is(err, context.Canceled) {
		t.Fatalf("pause: %v", err)
	}
	if _, err := New().Run(t.Context(), req, work, nil); err == nil || !strings.Contains(err.Error(), "FFmpeg 混流失败") {
		t.Fatalf("bad input: %v", err)
	}
	if out, err := os.ReadDir(req.Directory); err != nil || len(out) != 0 {
		t.Fatalf("unexpected outputs: %v %v", out, err)
	}
	if contents, err := os.ReadFile(source); err != nil || string(contents) != "invalid video" {
		t.Fatal("lost source")
	}
	if err := os.WriteFile(source, []byte("replaced"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := New().Run(t.Context(), req, work, nil); err == nil || !strings.Contains(err.Error(), "已移动或修改") {
		t.Fatalf("accepted modified input: %v", err)
	}
}

func TestPublicationResumeAttachments(t *testing.T) {
	work, dir, other := t.TempDir(), t.TempDir(), t.TempDir()
	write := func(path, data string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	// Simulate a cross-volume workflow where the only ready file was moved.
	ready := filepath.Join(dir, ".downkyi-sample.mkv")
	write(ready, "media")
	state, err := prepareFrom(ready, "sample", ".mkv", 5, Result{})
	if err != nil {
		t.Fatal(err)
	}
	cover := filepath.Join(work, "attachment-0.jpg")
	subtitle := filepath.Join(work, "attachment-1.srt")
	write(cover, "cover")
	write(subtitle, "subtitle")
	state.Extra = []attachment{{Path: cover, Suffix: ".封面", Extension: ".jpg"}, {Path: subtitle, Suffix: ".zh", Extension: ".srt"}}
	for _, item := range state.Extra {
		id, err := fileID(item.Path)
		if err != nil {
			t.Fatal(err)
		}
		state.ExtraIDs = append(state.ExtraIDs, id)
	}
	if err := state.save(work); err != nil {
		t.Fatal(err)
	}
	// Interrupt the last attachment while keeping its file identity intact.
	if err := os.Rename(subtitle, subtitle+".held"); err != nil {
		t.Fatal(err)
	}
	if _, err := state.deliverAll(t.Context(), work, dir); err == nil {
		t.Fatal("completed with missing subtitle")
	}
	if err := os.Rename(subtitle+".held", subtitle); err != nil {
		t.Fatal(err)
	}
	req := Request{Directory: dir, FFmpegPath: "missing"}
	result, err := New().Run(t.Context(), req, work, nil)
	if err != nil || len(result.Attachments) != 2 {
		t.Fatalf("resume: %+v %v", result, err)
	}
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 3 {
		t.Fatalf("duplicates: %v %v", entries, err)
	}
	write(filepath.Join(other, "sample.mkv"), "other")
	req.Directory = other
	result, err = New().Run(t.Context(), req, work, nil)
	if err != nil || len(result.Attachments) != 2 {
		t.Fatalf("relocate: %+v %v", result, err)
	}
	Cleanup(work)
	for path, want := range map[string]string{
		filepath.Join(dir, "sample.mkv"): "media", filepath.Join(dir, "sample.封面.jpg"): "cover",
		filepath.Join(other, "sample.mkv"): "other", filepath.Join(other, "sample (2).mkv"): "media",
		filepath.Join(other, "sample (2).封面.jpg"): "cover", filepath.Join(other, "sample (2).zh.srt"): "subtitle",
	} {
		if got, err := os.ReadFile(path); err != nil || string(got) != want {
			t.Fatalf("%s = %q %v", path, got, err)
		}
	}
}
