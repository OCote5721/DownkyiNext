package main

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

func createTempFile(t *testing.T, dir, name string) string {
	t.Helper()
	path := filepath.Join(dir, name)
	if err := os.WriteFile(path, []byte("sample"), 0600); err != nil {
		t.Fatal(err)
	}
	return path
}

func createFakeFFmpeg(t *testing.T, dir string) string {
	t.Helper()
	path := filepath.Join(dir, "ffmpeg")
	// These tests stub the runner, but exec.LookPath still checks PATHEXT.
	if runtime.GOOS == "windows" {
		path += ".exe"
	}
	if err := os.WriteFile(path, []byte("#!/bin/sh\nexit 0\n"), 0700); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestAudioExtensionForCodec(t *testing.T) {
	cases := map[string]string{
		"aac":    ".m4a",
		"FLAC":   ".flac",
		"mp3":    ".mp3",
		"opus":   ".opus",
		"vorbis": ".ogg",
		"eac3":   ".mka",
		"":       ".mka",
	}
	for codec, want := range cases {
		if got := audioExtensionForCodec(codec); got != want {
			t.Errorf("audioExtensionForCodec(%q) = %q, want %q", codec, got, want)
		}
	}
}

func TestSubtitleTrackKind(t *testing.T) {
	cases := map[string]string{
		"ass":               "ass",
		"SSA":               "ass",
		"subrip":            "text",
		"webvtt":            "text",
		"mov_text":          "text",
		"hdmv_pgs_subtitle": "bitmap",
		"dvd_subtitle":      "bitmap",
		"":                  "",
	}
	for codec, want := range cases {
		if got := subtitleTrackKind(codec); got != want {
			t.Errorf("subtitleTrackKind(%q) = %q, want %q", codec, got, want)
		}
	}
}

func TestPrepareToolExecution(t *testing.T) {
	dir := t.TempDir()
	ffmpeg := createFakeFFmpeg(t, dir)
	video := createTempFile(t, dir, "clip.mkv")
	audio := createTempFile(t, dir, "audio.m4a")
	sub1 := createTempFile(t, dir, "zh.ass")
	sub2 := createTempFile(t, dir, "en.srt")

	t.Run("audio uses lossless stream copy", func(t *testing.T) {
		_, args, err := prepareToolExecution(ToolRequest{
			Action: "audio", First: video, Target: filepath.Join(dir, "out.flac"), FFmpegPath: ffmpeg,
		})
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if !slices.Contains(args, "-c:a") || !slices.Contains(args, "copy") {
			t.Fatalf("expected lossless copy in args: %v", args)
		}
		if slices.Contains(args, "aac") {
			t.Fatalf("unexpected aac re-encoding in args: %v", args)
		}
	})

	t.Run("video supports mkv and mp4 stream copy", func(t *testing.T) {
		_, args, err := prepareToolExecution(ToolRequest{
			Action: "video", First: video, Target: filepath.Join(dir, "out.mp4"), FFmpegPath: ffmpeg, Container: "mp4",
		})
		if err != nil {
			t.Fatalf("video mp4 failed: %v", err)
		}
		if !slices.Contains(args, "-c:v") || !slices.Contains(args, "copy") {
			t.Fatalf("expected lossless video copy in args: %v", args)
		}
		if _, _, err := prepareToolExecution(ToolRequest{
			Action: "video", First: video, Target: filepath.Join(dir, "out.mkv"), FFmpegPath: ffmpeg, Container: "mp4",
		}); err == nil {
			t.Fatal("expected extension mismatch error for video container")
		}
	})

	t.Run("delogo is rejected", func(t *testing.T) {
		if _, _, err := prepareToolExecution(ToolRequest{
			Action: "delogo", First: video, Target: filepath.Join(dir, "out.mkv"), FFmpegPath: ffmpeg,
		}); err == nil {
			t.Fatal("expected delogo action to be rejected")
		}
	})

	t.Run("subtitle codec constraints and stream copy", func(t *testing.T) {
		_, args, err := prepareToolExecution(ToolRequest{
			Action: "subtitle", First: video, Target: filepath.Join(dir, "out.ass"), FFmpegPath: ffmpeg,
			Track: 1, TrackCodec: "ass", Format: "ass",
		})
		if err != nil {
			t.Fatalf("ass->ass failed: %v", err)
		}
		if !slices.Contains(args, "-c:s") || !slices.Contains(args, "copy") {
			t.Fatalf("expected -c:s copy for ass->ass: %v", args)
		}

		_, args, err = prepareToolExecution(ToolRequest{
			Action: "subtitle", First: video, Target: filepath.Join(dir, "out.srt"), FFmpegPath: ffmpeg,
			Track: 0, TrackCodec: "ass", Format: "srt",
		})
		if err != nil {
			t.Fatalf("ass->srt failed: %v", err)
		}
		if slices.Contains(args, "-c:s") {
			t.Fatalf("expected transcode without -c:s copy for ass->srt: %v", args)
		}

		if _, _, err := prepareToolExecution(ToolRequest{
			Action: "subtitle", First: video, Target: filepath.Join(dir, "out.ass"), FFmpegPath: ffmpeg,
			Track: 0, TrackCodec: "subrip", Format: "ass",
		}); err == nil || !strings.Contains(err.Error(), "仅支持导出 SRT") {
			t.Fatalf("expected srt->ass rejection, got %v", err)
		}

		if _, _, err := prepareToolExecution(ToolRequest{
			Action: "subtitle", First: video, Target: filepath.Join(dir, "out.srt"), FFmpegPath: ffmpeg,
			Track: 0, TrackCodec: "hdmv_pgs_subtitle", Format: "srt",
		}); err == nil || !strings.Contains(err.Error(), "图形字幕") {
			t.Fatalf("expected bitmap subtitle rejection, got %v", err)
		}
	})

	t.Run("mux mkv and mp4 with optional audio and multiple subtitles", func(t *testing.T) {
		if _, _, err := prepareToolExecution(ToolRequest{
			Action: "mux", First: video, Target: filepath.Join(dir, "out.mkv"), FFmpegPath: ffmpeg, Container: "mkv",
		}); err == nil {
			t.Fatal("expected mux without audio and subtitles to fail")
		}

		_, args, err := prepareToolExecution(ToolRequest{
			Action: "mux", First: video, Subtitles: []string{sub1, sub2}, Target: filepath.Join(dir, "out.mkv"),
			FFmpegPath: ffmpeg, Container: "mkv",
		})
		if err != nil {
			t.Fatalf("mux mkv video+subs failed: %v", err)
		}
		if !slices.Contains(args, "0:a?") || !slices.Contains(args, "1:s:0") || !slices.Contains(args, "2:s:0") || !slices.Contains(args, "copy") {
			t.Fatalf("unexpected mkv mux args: %v", args)
		}

		_, args, err = prepareToolExecution(ToolRequest{
			Action: "mux", First: video, Second: audio, Subtitles: []string{sub1, sub2}, Target: filepath.Join(dir, "out.mp4"),
			FFmpegPath: ffmpeg, Container: "mp4",
		})
		if err != nil {
			t.Fatalf("mux mp4 video+audio+subs failed: %v", err)
		}
		if !slices.Contains(args, "1:a:0") || !slices.Contains(args, "2:s:0") || !slices.Contains(args, "3:s:0") || !slices.Contains(args, "mov_text") {
			t.Fatalf("unexpected mp4 mux args: %v", args)
		}
	})
}

func TestParseFFmpegProgressLine(t *testing.T) {
	if p, ok := parseFFmpegProgressLine("out_time_us=5000000", 10); !ok || p < 0.49 || p > 0.51 {
		t.Fatalf("got (%v, %v), want ~0.5", p, ok)
	}
	if p, ok := parseFFmpegProgressLine("out_time_us=12000000", 10); !ok || p != 0.99 {
		t.Fatalf("got (%v, %v), want capped 0.99", p, ok)
	}
	if p, ok := parseFFmpegProgressLine("progress=end", 10); !ok || p != 1 {
		t.Fatalf("got (%v, %v), want 1", p, ok)
	}
	if _, ok := parseFFmpegProgressLine("out_time_us=N/A", 10); ok {
		t.Fatal("expected N/A to be ignored")
	}
}

func TestToolQueueSerialCancelAndClear(t *testing.T) {
	dir := t.TempDir()
	ffmpeg := createFakeFFmpeg(t, dir)
	src := createTempFile(t, dir, "src.mkv")

	started := make(chan string, 4)
	releaseFirst := make(chan struct{})
	var mu sync.Mutex
	var completedTargets []string

	q := newToolQueue(nil)
	q.runner = func(ctx context.Context, job queuedToolJob, onProgress func(float64)) error {
		started <- job.request.Target
		onProgress(0.4)
		if filepath.Base(job.request.Target) == "first.mkv" {
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-releaseFirst:
			}
		}
		if err := os.WriteFile(job.request.Target, []byte("done"), 0600); err != nil {
			return err
		}
		mu.Lock()
		completedTargets = append(completedTargets, filepath.Base(job.request.Target))
		mu.Unlock()
		return nil
	}

	first := filepath.Join(dir, "first.mkv")
	second := filepath.Join(dir, "second.mkv")
	third := filepath.Join(dir, "third.mkv")

	if _, err := q.Enqueue(ToolRequest{Action: "video", First: src, Target: first, FFmpegPath: ffmpeg}); err != nil {
		t.Fatal(err)
	}
	<-started
	if _, err := q.Enqueue(ToolRequest{Action: "video", First: src, Target: first, FFmpegPath: ffmpeg}); err == nil {
		t.Fatal("expected duplicate target to be rejected")
	}
	if _, err := q.Enqueue(ToolRequest{Action: "video", First: src, Target: second, FFmpegPath: ffmpeg}); err != nil {
		t.Fatal(err)
	}
	snap, err := q.Enqueue(ToolRequest{Action: "video", First: src, Target: third, FFmpegPath: ffmpeg})
	if err != nil {
		t.Fatal(err)
	}
	if snap.Index != 1 || snap.Total != 3 || snap.Queued != 2 {
		t.Fatalf("unexpected queue counts: %+v", snap)
	}

	// Cancel first job; second should run next and third after it.
	q.CancelCurrent()
	if got := <-started; got != second {
		t.Fatalf("expected second job next, got %s", got)
	}
	if got := <-started; got != third {
		t.Fatalf("expected third job next, got %s", got)
	}

	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if !q.HasActive() {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if q.HasActive() {
		t.Fatal("queue did not drain")
	}
	final := q.Snapshot()
	if final.LastCompleted == nil || final.LastCompleted.Target != third || !final.LastCompleted.Available {
		t.Fatalf("unexpected final completion: %+v", final)
	}
	if !q.OwnsTarget(second) || !q.OwnsTarget(third) || q.OwnsTarget(first) {
		t.Fatalf("unexpected ownership state")
	}
	mu.Lock()
	defer mu.Unlock()
	if !slices.Equal(completedTargets, []string{"second.mkv", "third.mkv"}) {
		t.Fatalf("unexpected completed order: %v", completedTargets)
	}
}

func TestToolQueueFFmpeg(t *testing.T) {
	ff, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Skip("ffmpeg unavailable")
	}
	dir := t.TempDir()
	src := filepath.Join(dir, "silent.mp4")
	if out, err := exec.Command(ff, "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=blue:s=64x64:d=0.25", "-an", "-c:v", "mpeg4", src).CombinedOutput(); err != nil {
		t.Fatalf("generate sample: %v %s", err, out)
	}
	for _, tc := range []struct{ action, source, target, want string }{
		{"video", src, "video.mkv", ""},
		{"audio", src, "audio.m4a", "没有可提取的音轨"},
		{"subtitle", src, "subtitle.srt", "未找到所选字幕轨"},
		{"video", createTempFile(t, dir, "broken.mp4"), "broken.mkv", "无法读取媒体文件"},
	} {
		t.Run(tc.target, func(t *testing.T) {
			q := newToolQueue(nil)
			target := filepath.Join(dir, tc.target)
			if _, err := q.Enqueue(ToolRequest{Action: tc.action, First: tc.source, Target: target, FFmpegPath: ff}); err != nil {
				t.Fatal(err)
			}
			q.workers.Wait()
			s := q.Snapshot()
			fi, err := os.Stat(target)
			if tc.want == "" {
				if err != nil || fi.Size() == 0 || s.LastCompleted == nil || s.LastError != "" {
					t.Fatalf("output %v, snapshot %+v", err, s)
				}
			} else if !os.IsNotExist(err) || s.LastCompleted != nil || !strings.Contains(s.LastError, tc.want) {
				t.Fatalf("output %v, snapshot %+v", err, s)
			}
			if paths, _ := filepath.Glob(filepath.Join(dir, ".downkyi-tool-*")); len(paths) > 0 {
				t.Fatalf("temporary output %v", paths)
			}
		})
	}
}
