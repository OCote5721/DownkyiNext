package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"

	"downkyinext.local/app/download"
	"downkyinext.local/app/internal/mediatool"
)

type ToolFFmpegStatus struct {
	Available bool   `json:"available"`
	Path      string `json:"path,omitempty"`
	Error     string `json:"error,omitempty"`
}

type ToolRequest struct {
	Action     string   `json:"action"`
	First      string   `json:"first"`
	Second     string   `json:"second"`
	Subtitles  []string `json:"subtitles"`
	Target     string   `json:"target"`
	FFmpegPath string   `json:"ffmpegPath"`
	Track      int      `json:"track"`
	TrackCodec string   `json:"trackCodec"`
	Format     string   `json:"format"`
	Container  string   `json:"container"`
}

type ToolTaskView struct {
	ID       string  `json:"id"`
	Action   string  `json:"action"`
	Label    string  `json:"label"`
	Source   string  `json:"source"`
	Target   string  `json:"target"`
	Progress float64 `json:"progress"`
}

type ToolCompletion struct {
	Label     string `json:"label"`
	Target    string `json:"target"`
	Available bool   `json:"available"`
}

type ToolQueueSnapshot struct {
	Active        bool            `json:"active"`
	Index         int             `json:"index"`
	Total         int             `json:"total"`
	Queued        int             `json:"queued"`
	Current       *ToolTaskView   `json:"current,omitempty"`
	LastCompleted *ToolCompletion `json:"lastCompleted,omitempty"`
	LastError     string          `json:"lastError,omitempty"`
}

type SubtitleTrack struct {
	Number   int    `json:"number"`
	Codec    string `json:"codec"`
	Language string `json:"language"`
	Title    string `json:"title"`
	Kind     string `json:"kind"`
}

func (*DesktopService) ConvertID(input string) (string, error) { return download.ConvertID(input) }

func (*DesktopService) FindSenders(ctx context.Context, input string) ([]uint64, error) {
	return download.FindSenders(ctx, input)
}

func (*DesktopService) CheckToolFFmpeg(ffmpegPath string) ToolFFmpegStatus {
	path, err := download.FFmpeg(ffmpegPath)
	if err != nil {
		return ToolFFmpegStatus{Available: false, Error: err.Error()}
	}
	return ToolFFmpegStatus{Available: true, Path: path}
}

func (s *DesktopService) ChooseMedia(kind string) (string, error) {
	dialog := s.app.Dialog.OpenFile().AttachToWindow(s.window)
	switch kind {
	case "video":
		dialog.SetTitle("选择视频文件").
			AddFilter("视频文件", "*.mp4;*.mkv;*.mov;*.webm;*.flv;*.m4v;*.avi;*.ts").
			AddFilter("所有文件", "*.*")
	case "audio":
		dialog.SetTitle("选择音频文件").
			AddFilter("音频文件", "*.m4a;*.flac;*.mp3;*.opus;*.ogg;*.wav;*.aac;*.mka;*.ac3;*.eac3").
			AddFilter("所有文件", "*.*")
	default:
		dialog.SetTitle("选择媒体文件").
			AddFilter("媒体文件", "*.mp4;*.mkv;*.mov;*.webm;*.flv;*.m4v;*.avi;*.ts;*.m4a;*.flac;*.mp3;*.opus;*.ogg;*.wav;*.mka").
			AddFilter("所有文件", "*.*")
	}
	return dialog.PromptForSingleSelection()
}

func (s *DesktopService) ChooseSubtitles() ([]string, error) {
	return s.app.Dialog.OpenFile().AttachToWindow(s.window).
		SetTitle("选择字幕文件").
		AddFilter("字幕文件", "*.srt;*.ass;*.ssa").
		AddFilter("所有文件", "*.*").
		PromptForMultipleSelection()
}

func (s *DesktopService) ChooseToolTarget(ctx context.Context, action, source, option, ffmpegPath string) (string, error) {
	extension, label, err := toolTargetSuggestion(ctx, action, source, option, ffmpegPath)
	if err != nil {
		return "", err
	}
	name := strings.TrimSuffix(filepath.Base(source), filepath.Ext(source))
	suffix := action
	if action == "subtitle" && (option == "ass" || option == "srt") {
		suffix = option
	}
	return s.app.Dialog.SaveFile().AttachToWindow(s.window).
		SetDirectory(filepath.Dir(source)).
		SetFilename(name+"-"+suffix+extension).
		AddFilter(label, "*"+extension).
		AddFilter("所有文件", "*.*").
		PromptForSingleSelection()
}

func toolTargetSuggestion(ctx context.Context, action, source, option, ffmpegPath string) (extension, label string, err error) {
	switch action {
	case "audio":
		codec := probeAudioCodec(ctx, source, ffmpegPath)
		ext := audioExtensionForCodec(codec)
		return ext, "音频文件", nil
	case "video":
		if strings.EqualFold(option, "mp4") {
			return ".mp4", "MP4 视频", nil
		}
		return ".mkv", "Matroska 视频", nil
	case "subtitle":
		if strings.EqualFold(option, "ass") {
			return ".ass", "ASS 字幕", nil
		}
		return ".srt", "SRT 字幕", nil
	case "mux":
		if strings.EqualFold(option, "mp4") {
			return ".mp4", "MP4 视频", nil
		}
		return ".mkv", "Matroska 视频", nil
	default:
		return "", "", errors.New("未知的媒体操作")
	}
}

func audioExtensionForCodec(codec string) string {
	switch strings.ToLower(strings.TrimSpace(codec)) {
	case "aac":
		return ".m4a"
	case "flac":
		return ".flac"
	case "mp3":
		return ".mp3"
	case "opus":
		return ".opus"
	case "vorbis":
		return ".ogg"
	default:
		return ".mka"
	}
}

func validAudioExtension(ext string) bool {
	switch strings.ToLower(ext) {
	case ".m4a", ".flac", ".mp3", ".opus", ".ogg", ".mka", ".aac", ".wav", ".ac3", ".eac3":
		return true
	default:
		return false
	}
}

func subtitleTrackKind(codec string) string {
	lower := strings.ToLower(strings.TrimSpace(codec))
	switch lower {
	case "ass", "ssa":
		return "ass"
	case "":
		return ""
	}
	for _, token := range []string{"pgs", "dvd", "dvb", "xsub", "bitmap", "vobsub"} {
		if strings.Contains(lower, token) {
			return "bitmap"
		}
	}
	return "text"
}

func toolActionLabel(request ToolRequest) string {
	switch request.Action {
	case "audio":
		return "提取音频"
	case "video":
		if strings.EqualFold(request.Container, "mp4") {
			return "提取视频（MP4）"
		}
		return "提取视频（MKV）"
	case "subtitle":
		if strings.EqualFold(request.Format, "ass") {
			return "提取字幕（ASS）"
		}
		return "提取字幕（SRT）"
	case "mux":
		if strings.EqualFold(request.Container, "mp4") {
			return "混流（MP4）"
		}
		return "混流（MKV）"
	default:
		return "媒体处理"
	}
}

func prepareToolExecution(request ToolRequest) (program string, args []string, err error) {
	if !regularFile(request.First) || !filepath.IsAbs(request.Target) {
		return "", nil, errors.New("请选择源文件和输出位置")
	}
	targetExt := strings.ToLower(filepath.Ext(request.Target))
	switch request.Action {
	case "audio":
		if !validAudioExtension(targetExt) {
			return "", nil, errors.New("输出音频扩展名不受支持")
		}
	case "video":
		container := strings.ToLower(strings.TrimSpace(request.Container))
		if container == "" {
			container = "mkv"
		}
		if container != "mkv" && container != "mp4" {
			return "", nil, errors.New("未知的视频输出格式")
		}
		if targetExt != "."+container {
			return "", nil, errors.New("输出扩展名与封装格式不匹配")
		}
	case "subtitle":
		format := strings.ToLower(strings.TrimSpace(request.Format))
		if format == "" {
			format = "srt"
		}
		if format != "srt" && format != "ass" {
			return "", nil, errors.New("未知的字幕输出格式")
		}
		if targetExt != "."+format {
			return "", nil, errors.New("输出扩展名与字幕格式不匹配")
		}
		if request.Track < 0 {
			return "", nil, errors.New("字幕轨编号无效")
		}
		kind := subtitleTrackKind(request.TrackCodec)
		if kind == "bitmap" {
			return "", nil, errors.New("图形字幕不支持导出为 SRT/ASS")
		}
		if format == "ass" && kind == "text" {
			return "", nil, errors.New("源字幕为纯文本格式，仅支持导出 SRT")
		}
	case "mux":
		container := strings.ToLower(strings.TrimSpace(request.Container))
		if container == "" {
			container = "mkv"
		}
		if container != "mkv" && container != "mp4" {
			return "", nil, errors.New("未知的混流输出格式")
		}
		if targetExt != "."+container {
			return "", nil, errors.New("输出扩展名与封装格式不匹配")
		}
		hasAudio := strings.TrimSpace(request.Second) != ""
		if hasAudio && !regularFile(request.Second) {
			return "", nil, errors.New("所选音频文件不可用")
		}
		cleanSubs := cleanPaths(request.Subtitles)
		if !hasAudio && len(cleanSubs) == 0 {
			return "", nil, errors.New("请至少选择一个音频文件或字幕文件")
		}
		for _, sub := range cleanSubs {
			if !regularFile(sub) {
				return "", nil, fmt.Errorf("所选字幕文件不可用：%s", filepath.Base(sub))
			}
		}
	default:
		return "", nil, errors.New("未知的媒体操作")
	}
	if _, err := os.Lstat(request.Target); err == nil {
		return "", nil, errors.New("输出文件已存在，请选择其他名称")
	}
	program, err = download.FFmpeg(request.FFmpegPath)
	if err != nil {
		return "", nil, err
	}
	args = []string{"-nostdin", "-loglevel", "error", "-n", "-progress", "pipe:1", "-nostats", "-protocol_whitelist", "file", "-i", request.First}
	switch request.Action {
	case "audio":
		args = append(args, "-map", "0:a:0", "-c:a", "copy")
	case "video":
		args = append(args, "-map", "0:v:0", "-c:v", "copy")
	case "subtitle":
		format := strings.ToLower(strings.TrimSpace(request.Format))
		if format == "" {
			format = "srt"
		}
		args = append(args, "-map", fmt.Sprintf("0:s:%d", request.Track))
		codecLower := strings.ToLower(strings.TrimSpace(request.TrackCodec))
		if (format == "ass" && (codecLower == "ass" || codecLower == "ssa")) ||
			(format == "srt" && (codecLower == "subrip" || codecLower == "srt")) {
			args = append(args, "-c:s", "copy")
		}
	case "mux":
		container := strings.ToLower(strings.TrimSpace(request.Container))
		if container == "" {
			container = "mkv"
		}
		hasAudio := strings.TrimSpace(request.Second) != ""
		cleanSubs := cleanPaths(request.Subtitles)
		nextInput := 1
		if hasAudio {
			args = append(args, "-protocol_whitelist", "file", "-i", request.Second)
			nextInput = 2
		}
		for _, sub := range cleanSubs {
			args = append(args, "-protocol_whitelist", "file", "-i", sub)
		}
		if hasAudio {
			args = append(args, "-map", "0:v:0", "-map", "1:a:0")
		} else {
			args = append(args, "-map", "0:v:0", "-map", "0:a?")
		}
		for idx := range cleanSubs {
			args = append(args, "-map", fmt.Sprintf("%d:s:0", nextInput+idx))
		}
		args = append(args, "-c:v", "copy", "-c:a", "copy")
		if len(cleanSubs) > 0 {
			if container == "mp4" {
				args = append(args, "-c:s", "mov_text")
			} else {
				args = append(args, "-c:s", "copy")
			}
		}
	}
	return program, args, nil
}

func cleanPaths(paths []string) []string {
	if len(paths) == 0 {
		return nil
	}
	seen := make(map[string]struct{}, len(paths))
	out := make([]string, 0, len(paths))
	for _, item := range paths {
		trimmed := strings.TrimSpace(item)
		if trimmed == "" {
			continue
		}
		cleaned := filepath.Clean(trimmed)
		if _, exists := seen[cleaned]; exists {
			continue
		}
		seen[cleaned] = struct{}{}
		out = append(out, cleaned)
	}
	return out
}

func (s *DesktopService) ToolQueueSnapshot() ToolQueueSnapshot {
	return s.toolQueue().Snapshot()
}

func (s *DesktopService) EnqueueToolMedia(request ToolRequest) (ToolQueueSnapshot, error) {
	return s.toolQueue().Enqueue(request)
}

func (s *DesktopService) CancelToolCurrent() ToolQueueSnapshot {
	return s.toolQueue().CancelCurrent()
}

func (s *DesktopService) ClearToolQueue() ToolQueueSnapshot {
	return s.toolQueue().ClearQueued()
}

func (s *DesktopService) DismissToolError(message string) ToolQueueSnapshot {
	return s.toolQueue().dismissError(message)
}

func (s *DesktopService) OpenToolResult(path string, reveal bool) error {
	cleaned := filepath.Clean(path)
	if !s.toolQueue().OwnsTarget(cleaned) {
		return errors.New("没有可打开的成品")
	}
	return s.openResultPath(cleaned, reveal)
}

func (s *DesktopService) toolQueue() *toolQueue {
	if s.tools == nil {
		s.tools = newToolQueue(nil)
	}
	return s.tools
}

type queuedToolJob struct {
	id      string
	request ToolRequest
	program string
	args    []string
	label   string
}

type toolRunner func(ctx context.Context, job queuedToolJob, onProgress func(float64)) error

type toolQueue struct {
	mu           sync.Mutex
	onChange     func()
	runner       toolRunner
	nextID       int
	running      bool
	index        int
	total        int
	current      *ToolTaskView
	cancelCurr   context.CancelFunc
	pending      []queuedToolJob
	lastDone     *ToolCompletion
	lastError    string
	completed    map[string]struct{}
	shuttingDwn  bool
	workers      sync.WaitGroup
	afterSuccess func()
	interrupted  bool
}

func newToolQueue(onChange func()) *toolQueue {
	return &toolQueue{
		onChange:  onChange,
		runner:    runFFmpegToolJob,
		completed: make(map[string]struct{}),
	}
}

func (q *toolQueue) HasActive() bool {
	q.mu.Lock()
	defer q.mu.Unlock()
	return q.running || len(q.pending) > 0
}

func (q *toolQueue) OwnsTarget(path string) bool {
	q.mu.Lock()
	defer q.mu.Unlock()
	_, ok := q.completed[filepath.Clean(path)]
	return ok
}

func (q *toolQueue) Snapshot() ToolQueueSnapshot {
	q.mu.Lock()
	defer q.mu.Unlock()
	return q.snapshotLocked()
}

func (q *toolQueue) snapshotLocked() ToolQueueSnapshot {
	snap := ToolQueueSnapshot{
		Active:    q.running || len(q.pending) > 0,
		Index:     q.index,
		Total:     q.total,
		Queued:    len(q.pending),
		LastError: q.lastError,
	}
	if q.current != nil {
		copied := *q.current
		snap.Current = &copied
	}
	if q.lastDone != nil {
		copied := *q.lastDone
		copied.Available = resultExists(copied.Target)
		snap.LastCompleted = &copied
	}
	return snap
}

func (q *toolQueue) emit() {
	if q.onChange != nil {
		q.onChange()
	}
}

func (q *toolQueue) Enqueue(request ToolRequest) (ToolQueueSnapshot, error) {
	request.Subtitles = cleanPaths(request.Subtitles)
	program, args, err := prepareToolExecution(request)
	if err != nil {
		return q.Snapshot(), err
	}
	targetClean := filepath.Clean(request.Target)
	q.mu.Lock()
	if q.shuttingDwn {
		snap := q.snapshotLocked()
		q.mu.Unlock()
		return snap, errors.New("应用正在退出")
	}
	if q.current != nil && filepath.Clean(q.current.Target) == targetClean {
		snap := q.snapshotLocked()
		q.mu.Unlock()
		return snap, errors.New("输出文件已在处理队列中，请选择其他名称")
	}
	for _, item := range q.pending {
		if filepath.Clean(item.request.Target) == targetClean {
			snap := q.snapshotLocked()
			q.mu.Unlock()
			return snap, errors.New("输出文件已在处理队列中，请选择其他名称")
		}
	}
	q.nextID++
	job := queuedToolJob{
		id:      fmt.Sprintf("tool-%d", q.nextID),
		request: request,
		program: program,
		args:    args,
		label:   toolActionLabel(request),
	}
	if !q.running && len(q.pending) == 0 {
		q.index = 0
		q.total = 0
		q.interrupted = false
	}
	q.total++
	q.pending = append(q.pending, job)
	startWorker := !q.running
	if startWorker {
		q.workers.Add(1)
		q.running = true
	}
	snap := q.snapshotLocked()
	q.mu.Unlock()
	q.emit()
	if startWorker {
		go q.worker()
	}
	return snap, nil
}

func (q *toolQueue) CancelCurrent() ToolQueueSnapshot {
	q.mu.Lock()
	cancel := q.cancelCurr
	if cancel != nil {
		q.interrupted = true
	}
	snap := q.snapshotLocked()
	q.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	return snap
}

func (q *toolQueue) ClearQueued() ToolQueueSnapshot {
	q.mu.Lock()
	dropped := len(q.pending)
	if dropped > 0 {
		q.interrupted = true
		q.pending = nil
		q.total -= dropped
		if q.total < q.index {
			q.total = q.index
		}
	}
	snap := q.snapshotLocked()
	q.mu.Unlock()
	if dropped > 0 {
		q.emit()
	}
	return snap
}

func (q *toolQueue) dismissError(message string) ToolQueueSnapshot {
	q.mu.Lock()
	changed := message != "" && q.lastError == message
	if changed {
		q.lastError = ""
	}
	snap := q.snapshotLocked()
	q.mu.Unlock()
	if changed {
		q.emit()
	}
	return snap
}

func (q *toolQueue) worker() {
	defer q.workers.Done()
	for {
		q.mu.Lock()
		if q.shuttingDwn || len(q.pending) == 0 {
			q.running = false
			q.current = nil
			q.cancelCurr = nil
			q.index = 0
			q.total = 0
			after := q.afterSuccess
			q.afterSuccess = nil
			ok := !q.shuttingDwn && !q.interrupted
			q.mu.Unlock()
			if ok && after != nil {
				go after()
			}
			q.emit()
			return
		}
		job := q.pending[0]
		q.pending = q.pending[1:]
		q.index++
		ctx, cancel := context.WithCancel(context.Background())
		q.cancelCurr = cancel
		q.current = &ToolTaskView{
			ID:       job.id,
			Action:   job.request.Action,
			Label:    job.label,
			Source:   job.request.First,
			Target:   job.request.Target,
			Progress: -1,
		}
		runner := q.runner
		q.mu.Unlock()
		q.emit()

		var lastEmit time.Time
		lastPct := -1.0
		err := runner(ctx, job, func(progress float64) {
			now := time.Now()
			if progress >= 0 && lastPct >= 0 && math.Abs(progress-lastPct) < 0.01 && now.Sub(lastEmit) < 120*time.Millisecond {
				return
			}
			lastEmit = now
			lastPct = progress
			q.mu.Lock()
			if q.current != nil && q.current.ID == job.id {
				q.current.Progress = progress
			}
			q.mu.Unlock()
			q.emit()
		})
		wasCancelled := ctx.Err() != nil
		cancel()

		q.mu.Lock()
		q.cancelCurr = nil
		if err == nil {
			target := filepath.Clean(job.request.Target)
			q.completed[target] = struct{}{}
			q.lastDone = &ToolCompletion{
				Label:     job.label,
				Target:    target,
				Available: resultExists(target),
			}
		} else {
			q.interrupted = true
			if !wasCancelled && !errors.Is(err, context.Canceled) {
				message := fmt.Sprintf("%s「%s」失败：%v", job.label, filepath.Base(job.request.First), err)
				if q.lastError != "" {
					message = q.lastError + "\n" + message
				}
				q.lastError = message
			}
		}
		q.mu.Unlock()
		q.emit()
	}
}

func runFFmpegToolJob(ctx context.Context, job queuedToolJob, onProgress func(float64)) error {
	duration := probeMediaDuration(ctx, job.request.First, job.request.FFmpegPath)
	temporary, err := os.MkdirTemp(filepath.Dir(job.request.Target), ".downkyi-tool-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(temporary)
	result := filepath.Join(temporary, filepath.Base(job.request.Target))
	cmd := mediatool.CommandContext(ctx, job.program, append(append([]string{}, job.args...), result)...)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("无法启动 FFmpeg：%w", err)
	}
	if duration > 0 {
		onProgress(0)
	}
	scanner := bufio.NewScanner(stdout)
	for scanner.Scan() {
		if duration <= 0 {
			continue
		}
		if progress, ok := parseFFmpegProgressLine(scanner.Text(), duration); ok {
			onProgress(progress)
		}
	}
	if err := cmd.Wait(); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		detail := strings.TrimSpace(stderr.String())
		if detail == "" {
			detail = err.Error()
		}
		if strings.Contains(detail, "matches no streams") {
			switch job.request.Action {
			case "audio":
				return errors.New("文件中没有可提取的音轨")
			case "video":
				return errors.New("文件中没有可提取的视频轨")
			case "subtitle":
				return errors.New("未找到所选字幕轨，请检查字幕轨编号")
			case "mux":
				return errors.New("未找到混流所需的视频、音频或字幕轨，请检查输入文件")
			}
		}
		if strings.Contains(detail, "Invalid data found when processing input") || strings.Contains(detail, "moov atom not found") {
			return errors.New("无法读取媒体文件，文件可能损坏或格式不受支持")
		}
		return fmt.Errorf("FFmpeg 处理失败：%s", detail)
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if duration > 0 {
		onProgress(1)
	}
	return download.MoveOutput(result, job.request.Target)
}

func parseFFmpegProgressLine(line string, durationSec float64) (float64, bool) {
	if durationSec <= 0 {
		return -1, false
	}
	key, value, ok := strings.Cut(strings.TrimSpace(line), "=")
	if !ok {
		return -1, false
	}
	switch key {
	case "out_time_us", "out_time_ms":
		micros, err := strconv.ParseInt(strings.TrimSpace(value), 10, 64)
		if err != nil || micros < 0 {
			return -1, false
		}
		ratio := (float64(micros) / 1_000_000) / durationSec
		return math.Min(math.Max(ratio, 0), 0.99), true
	case "progress":
		if strings.TrimSpace(value) == "end" {
			return 1, true
		}
	}
	return -1, false
}

func findFFprobe(ffmpegPath string) (string, error) {
	name := "ffprobe"
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	if ffmpeg, err := download.FFmpeg(ffmpegPath); err == nil {
		if candidate, err := exec.LookPath(filepath.Join(filepath.Dir(ffmpeg), name)); err == nil {
			return candidate, nil
		}
	}
	if candidate, err := exec.LookPath(name); err == nil {
		return candidate, nil
	}
	return "", errors.New("找不到 FFprobe")
}

func probeMediaDuration(ctx context.Context, input, ffmpegPath string) float64 {
	if !regularFile(input) {
		return 0
	}
	probe, err := findFFprobe(ffmpegPath)
	if err != nil {
		return 0
	}
	probeCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	output, err := mediatool.CommandContext(probeCtx, probe, "-v", "error", "-protocol_whitelist", "file",
		"-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", input).Output()
	if err != nil {
		return 0
	}
	seconds, err := strconv.ParseFloat(strings.TrimSpace(string(output)), 64)
	if err != nil || math.IsNaN(seconds) || math.IsInf(seconds, 0) || seconds <= 0 {
		return 0
	}
	return seconds
}

func probeAudioCodec(ctx context.Context, input, ffmpegPath string) string {
	if !regularFile(input) {
		return ""
	}
	probe, err := findFFprobe(ffmpegPath)
	if err != nil {
		return ""
	}
	probeCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	output, err := mediatool.CommandContext(probeCtx, probe, "-v", "error", "-protocol_whitelist", "file",
		"-select_streams", "a:0", "-show_entries", "stream=codec_name", "-of", "default=noprint_wrappers=1:nokey=1", input).Output()
	if err != nil {
		return ""
	}
	lines := strings.Fields(string(output))
	if len(lines) == 0 {
		return ""
	}
	return lines[0]
}

func regularFile(path string) bool {
	if !filepath.IsAbs(path) {
		return false
	}
	info, err := os.Stat(path)
	return err == nil && info.Mode().IsRegular()
}

func (*DesktopService) SubtitleTracks(ctx context.Context, input, ffmpegPath string) ([]SubtitleTrack, error) {
	if !regularFile(input) {
		return nil, errors.New("请选择媒体文件")
	}
	candidate, err := findFFprobe(ffmpegPath)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	output, err := mediatool.CommandContext(ctx, candidate, "-v", "error", "-protocol_whitelist", "file", "-select_streams", "s",
		"-show_entries", "stream=codec_name:stream_tags=language,title", "-of", "json", input).Output()
	if err != nil {
		return nil, fmt.Errorf("读取字幕轨: %w", err)
	}
	var response struct {
		Streams []struct {
			Codec string                           `json:"codec_name"`
			Tags  struct{ Language, Title string } `json:"tags"`
		} `json:"streams"`
	}
	if err := json.Unmarshal(output, &response); err != nil {
		return nil, err
	}
	tracks := make([]SubtitleTrack, 0, len(response.Streams))
	for index, stream := range response.Streams {
		tracks = append(tracks, SubtitleTrack{
			Number:   index,
			Codec:    stream.Codec,
			Language: stream.Tags.Language,
			Title:    stream.Tags.Title,
			Kind:     subtitleTrackKind(stream.Codec),
		})
	}
	return tracks, nil
}
