// Package queue manages persistent desktop downloads independently of Wails.
package queue

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"downkyinext.local/app/download"
)

const (
	Waiting       = "waiting"
	Running       = "running"
	Paused        = "paused"
	Failed        = "failed"
	Canceled      = "canceled"
	Completed     = "completed"
	stopping      = "stopping"
	cancelPending = "cancel-pending"
)

type Settings struct {
	AutoUpdateCheck bool                       `json:"autoUpdateCheck"`
	Directory       string                     `json:"directory"`
	FFmpegPath      string                     `json:"ffmpegPath"`
	Container       string                     `json:"container"`
	Content         string                     `json:"content"`
	Theme           string                     `json:"theme"`
	UIFont          string                     `json:"uiFont"`
	Parallel        int                        `json:"parallel"`
	Quality         int                        `json:"quality"`
	Codec           int                        `json:"codec"`
	Audio           int                        `json:"audio"`
	NamePattern     string                     `json:"namePattern"`
	Clipboard       string                     `json:"clipboard"`
	TransferDir     string                     `json:"transferDir"`
	Engine          string                     `json:"engine"`
	External        download.External          `json:"external"`
	Attachments     download.AttachmentOptions `json:"attachments"`
	DirectFolder    bool                       `json:"directFolder"`
	AutoParse       bool                       `json:"autoParse"`
	AutoDownload    bool                       `json:"autoDownload"`
	ParseScope      string                     `json:"parseScope"`
	Network         download.Network           `json:"network"`
	QuitWhenDone    bool                       `json:"quitWhenDone"`

	ShowSystemProgress    bool `json:"showSystemProgress"`
	DownloadNotifications bool `json:"downloadNotifications"`
}

type Job struct {
	Estimated   bool                      `json:"estimated,omitempty"`
	ID          string                    `json:"id"`
	Title       string                    `json:"title"`
	CID         int64                     `json:"cid"`
	Source      string                    `json:"source"`
	Request     download.Request          `json:"request"`
	Created     time.Time                 `json:"created"`
	CompletedAt *time.Time                `json:"completedAt,omitempty"`
	Status      string                    `json:"status"`
	Stage       string                    `json:"stage"`
	Bytes       int64                     `json:"bytes"`
	Total       int64                     `json:"total"`
	Speed       int64                     `json:"speed"`
	Error       string                    `json:"error"`
	Work        string                    `json:"work,omitempty"`
	StopAs      string                    `json:"stopAs,omitempty"`
	Result      download.Result           `json:"result"`
	Playback    *download.PlaybackDetails `json:"playback,omitempty"`
}

type Snapshot struct {
	Settings Settings `json:"settings"`
	Jobs     []Job    `json:"jobs"`
	Revision uint64   `json:"revision"`
	Error    string   `json:"error"`
}

type Runner interface {
	Run(context.Context, download.Request, string, func(download.Progress)) (download.Result, error)
}

type worker struct {
	run        int
	resumeAria chan<- struct{}
	cancel     context.CancelFunc
	after      string
	lastAt     time.Time
	lastBytes  int64
}

type Queue struct {
	runs        int
	events      []DiagnosticEvent
	mu          sync.Mutex
	directory   string
	runner      Runner
	state       Snapshot
	readOnly    bool
	hasSaved    bool
	lastSave    time.Time
	closing     bool
	workers     map[string]*worker
	finished    sync.WaitGroup
	onChange    func()
	onDrained   func()
	onResult    func(BatchResult)
	results     map[string]string
	failures    map[string]bool
	drainFailed bool
	drained     bool // A successful batch may be waiting for the toolbox to finish.
}

func DefaultSettings() Settings {
	return Settings{
		Directory: DefaultDownloadsDirectory(), AutoUpdateCheck: true, ShowSystemProgress: true, DirectFolder: true, Container: "mkv",
		Content: "both", Theme: "system", UIFont: "system", Parallel: 3, Quality: 120, Codec: 7, Audio: 30280,
		Engine: "built-in", Clipboard: "off", ParseScope: "selected",
		Attachments: download.AttachmentOptions{Style: download.DefaultDanmakuStyle()},
		NamePattern: download.DefaultNamePattern,
	}
}

func (s *Settings) normalizeUIFont() {
	if s.UIFont == "noto-sans-sc" {
		return // Build 36 also accepts Noto Sans CJK SC.
	}
	name, custom := strings.CutPrefix(s.UIFont, "family:")
	if !custom || strings.TrimSpace(name) == "" || len(name) > 128 || strings.ContainsAny(name, "\x00\r\n") {
		s.UIFont = "system"
	}
}

func Open(directory string, runner Runner) *Queue {
	q := &Queue{directory: directory, runner: runner, workers: make(map[string]*worker)}
	q.state = Snapshot{Settings: DefaultSettings(), Jobs: []Job{}}
	data, err := os.ReadFile(filepath.Join(directory, "queue.json"))
	if errors.Is(err, os.ErrNotExist) {
		return q
	}
	if err == nil {
		settings := q.state.Settings
		loaded := Snapshot{Settings: settings}
		err = json.Unmarshal(data, &loaded)
		loaded.Settings.normalizeUIFont()
		if err == nil && loaded.Jobs == nil {
			// A legacy empty queue may encode jobs as null. A missing field can
			// indicate an unrelated or malformed file and must not be overwritten.
			var fields struct {
				Jobs json.RawMessage `json:"jobs"`
			}
			if json.Unmarshal(data, &fields) != nil || len(fields.Jobs) == 0 {
				err = errors.New("缺少任务列表")
			}
			loaded.Jobs = []Job{}
		}
		if err == nil {
			err = transformSecrets(&loaded, download.DecodeRPCSecret)
		}
		if err == nil {
			err = validate(loaded.Settings)
		}
		if err == nil {
			seen := make(map[string]bool)
			for i := range loaded.Jobs {
				job := &loaded.Jobs[i]
				if !safeID(job.ID) || seen[job.ID] || job.Work != "" && (!filepath.IsAbs(job.Work) || filepath.Base(job.Work) != job.ID) {
					err = errors.New("队列包含无效或重复的任务编号")
					break
				}
				seen[job.ID] = true
				switch job.Status {
				case Running, Waiting:
					job.Status, job.Stage = Paused, ""
				case stopping:
					job.Status, job.Stage = Paused, ""
					if job.StopAs == Canceled {
						job.Status = Canceled
						if job.Request.External.Endpoint != "" {
							job.Status = cancelPending
						}
					}
				case Failed, Paused, Completed, Canceled, cancelPending:
				default:
					err = errors.New("队列包含未知的任务状态")
				}
				job.Speed = 0
				job.StopAs = ""
			}
		}
		if err == nil {
			q.state = loaded
			q.hasSaved = true
			return q
		}
	}
	q.readOnly = true
	q.state.Error = "无法读取已有队列，原文件已保留：" + err.Error()
	return q
}

func safeID(id string) bool {
	return len(id) == 26 && !strings.ContainsFunc(id, func(r rune) bool {
		return !(r >= 'A' && r <= 'Z' || r >= '2' && r <= '7')
	})
}

func (q *Queue) SetOnChange(handler func()) {
	q.mu.Lock()
	defer q.mu.Unlock()
	q.onChange = handler
}

func (q *Queue) SetOnDrained(handler func()) {
	q.mu.Lock()
	defer q.mu.Unlock()
	q.onDrained = handler
}

func (q *Queue) Snapshot() Snapshot {
	q.mu.Lock()
	defer q.mu.Unlock()
	state := q.state
	state.Jobs = slices.Clone(state.Jobs)
	for i := range state.Jobs {
		state.Jobs[i].Request.External.Secret = ""
	}
	return state
}

func validate(settings Settings) error {
	if err := settings.Network.Validate(); err != nil {
		return err
	}
	if !filepath.IsAbs(settings.Directory) || settings.Parallel < 1 || settings.Parallel > 6 {
		return errors.New("请选择有效的下载目录，并将并发数设置为 1 到 6")
	}
	if !slices.Contains([]string{"mkv", "mp4"}, settings.Container) ||
		!slices.Contains([]string{"both", "audio", "video", "attachments"}, settings.Content) ||
		!slices.Contains([]string{"system", "light", "dark"}, settings.Theme) {
		return errors.New("封装、下载内容或外观设置无效")
	}
	if settings.FFmpegPath != "" && !filepath.IsAbs(settings.FFmpegPath) {
		return errors.New("FFmpeg 路径应为绝对路径")
	}
	if settings.TransferDir != "" && !filepath.IsAbs(settings.TransferDir) {
		return errors.New("中转目录应为绝对路径")
	}
	if !slices.Contains([]string{"", "none", "ass", "srt"}, settings.Attachments.Subtitle) || !slices.Contains([]string{"", "none", "ass", "srt"}, settings.Attachments.Danmaku) {
		return errors.New("字幕或弹幕格式无效")
	}
	if !slices.Contains([]string{"selected", "all"}, settings.ParseScope) {
		return errors.New("默认解析范围无效")
	}
	if !slices.Contains([]string{"built-in", "aria2"}, settings.Engine) || !slices.Contains([]string{"off", "fill", "parse"}, settings.Clipboard) {
		return errors.New("下载器或剪贴板设置无效")
	}
	if settings.Engine == "aria2" && !download.ValidRPC(settings.External) {
		return errors.New("请检查 Aria2 RPC 地址和服务器共享目录")
	}
	return nil
}

func (q *Queue) SaveSettings(settings Settings) error {
	settings.normalizeUIFont()
	if err := validate(settings); err != nil {
		return err
	}
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.closing {
		return errors.New("队列正在关闭")
	}
	next := q.state
	next.Settings = settings
	if err := q.commit(next); err != nil {
		return err
	}
	q.schedule()
	return nil
}

// Enqueue returns the number of new jobs persisted after deduplication.
func (q *Queue) Enqueue(video download.Video, input, directory string, pages []int, options map[int]download.Choice, automatic bool) (int, error) {
	if len(pages) == 0 {
		return 0, errors.New("请至少选择一个分集")
	}
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.closing {
		return 0, errors.New("队列正在关闭")
	}
	settings := q.state.Settings
	if settings.Content == "attachments" && !settings.Attachments.Cover && !slices.Contains([]string{"ass", "srt"}, settings.Attachments.Subtitle) && !slices.Contains([]string{"ass", "srt"}, settings.Attachments.Danmaku) {
		return 0, errors.New("请在设置中选择要下载的附件")
	}
	var external download.External
	if settings.Engine == "aria2" {
		external = settings.External
	}
	if directory == "" {
		directory = settings.Directory
	}
	if !filepath.IsAbs(directory) {
		return 0, errors.New("请选择有效的成品目录")
	}
	if stat, err := os.Stat(directory); err != nil || !stat.IsDir() {
		return 0, errors.New("成品目录不可用，请重新选择")
	}
	parts := make(map[int]download.Part, len(video.Parts))
	for _, part := range video.Parts {
		parts[part.Page] = part
	}
	next := q.state
	jobs := make([]Job, 0, len(pages))
	seen := make(map[int]bool)
	for _, page := range pages {
		if seen[page] {
			continue
		}
		seen[page] = true
		part, ok := parts[page]
		if !ok {
			return 0, fmt.Errorf("视频没有第 %d 个分集", page)
		}
		title := video.Title
		if len(video.Parts) > 1 {
			title = fmt.Sprintf("%s · P%d %s", title, page, part.Title)
		}
		choice := download.Choice{Quality: settings.Quality, Codec: settings.Codec, Audio: settings.Audio}
		if selected, ok := options[page]; ok {
			choice = selected
		}
		id := rand.Text()
		work := ""
		if settings.TransferDir != "" {
			work = filepath.Join(settings.TransferDir, id)
		}
		request := download.Request{Input: input, Page: page, Directory: directory, FFmpegPath: settings.FFmpegPath,
			Container: settings.Container, Content: settings.Content, Choice: choice, NamePattern: settings.NamePattern, Attachments: settings.Attachments, External: external}
		if automatic && q.duplicateConfig(part.CID, video.Source(), request) {
			continue
		}
		jobs = append(jobs, Job{ID: id, Work: work, Title: title, CID: part.CID, Source: video.Source(), Request: request, Created: time.Now(), Status: Waiting})
	}
	if len(jobs) == 0 {
		return 0, nil
	}
	fresh := len(q.workers) == 0 && !slices.ContainsFunc(q.state.Jobs, func(job Job) bool {
		return job.Status == Waiting || job.Status == Paused || job.Status == stopping || job.Status == cancelPending
	})
	slices.Reverse(jobs)
	next.Jobs = append(jobs, q.state.Jobs...)
	if err := q.commit(next); err != nil {
		return 0, err
	}
	if fresh {
		q.drainFailed = false
		q.failures = nil
	}
	q.schedule()
	return len(jobs), nil
}

func (q *Queue) ClearCompleted() error { return q.clear(Completed, nil) }
func (q *Queue) ClearCanceled() error  { return q.clear(Canceled, nil) }

func (q *Queue) ClearSelected(status string, ids []string) error {
	if status != Completed && status != Canceled {
		return errors.New("只能清除已完成或已取消的任务")
	}
	return q.clear(status, selectedIDs(ids))
}

func (q *Queue) clear(status string, selected map[string]bool) error {
	q.mu.Lock()
	if q.closing {
		q.mu.Unlock()
		return errors.New("队列正在关闭")
	}
	next := q.state
	var work []string
	next.Jobs = slices.DeleteFunc(slices.Clone(next.Jobs), func(job Job) bool {
		if job.Status != status || selected != nil && !selected[job.ID] {
			return false
		}
		if status == Canceled {
			work = append(work, q.work(job))
		}
		return true
	})
	if len(next.Jobs) == len(q.state.Jobs) {
		q.mu.Unlock()
		return nil
	}
	if err := q.commit(next); err != nil {
		q.mu.Unlock()
		return err
	}
	if len(work) == 0 {
		q.mu.Unlock()
		return nil
	}
	q.finished.Add(1)
	q.mu.Unlock()
	defer q.finished.Done()
	// A crash after recording cancellation can leave a private transfer directory.
	for _, path := range work {
		download.Cleanup(path)
	}
	return nil
}

func (q *Queue) schedule() {
	if q.closing || q.readOnly {
		return
	}
	for i := len(q.state.Jobs) - 1; i >= 0 && len(q.workers) < q.state.Settings.Parallel; i-- {
		job := q.state.Jobs[i]
		if job.Status != Waiting {
			continue
		}
		next := q.state
		next.Jobs = slices.Clone(next.Jobs)
		next.Jobs[i].Status, next.Jobs[i].Stage = Running, "resolving"
		if q.commit(next) != nil {
			return
		}
		ctx, cancel := context.WithCancel(context.Background())
		q.runs++
		action := "start-built-in"
		if job.Request.External.Endpoint != "" {
			action = "start-aria2"
		}
		q.record(q.runs, action, nil)
		q.workers[job.ID] = &worker{run: q.runs, cancel: cancel, lastAt: time.Now(), lastBytes: job.Bytes}
		q.finished.Go(func() { q.run(ctx, job) })
	}
}

func (q *Queue) run(ctx context.Context, job Job) {
	job.Request.ExpectedCID = job.CID
	result, err := q.runner.Run(ctx, job.Request, q.work(job), func(p download.Progress) { q.progress(job.ID, p) })
	cleanup := false
	defer func() {
		if cleanup {
			download.Cleanup(q.work(job))
		}
	}()
	q.mu.Lock()
	defer q.mu.Unlock()
	completed := false
	defer func() { q.finishBatch(completed) }()
	defer q.schedule()
	worker := q.workers[job.ID]
	worker.cancel()
	var cancelErr error
	if err != nil && worker.after == Canceled && job.Request.External.Endpoint != "" {
		// Keep the worker reserved until the engine confirms its stop.
		q.mu.Unlock()
		cancelErr = q.stopExternal(job)
		q.mu.Lock()
	}
	delete(q.workers, job.ID)
	next := q.state
	next.Jobs = slices.Clone(next.Jobs)
	for i := range next.Jobs {
		entry := &next.Jobs[i]
		if entry.ID != job.ID {
			continue
		}
		entry.Stage, entry.Speed, entry.StopAs = "", 0, ""
		switch {
		case err == nil:
			entry.Status, entry.Result, entry.Error = Completed, result, ""
			finished := time.Now()
			entry.CompletedAt = &finished
		case worker.after == Canceled:
			entry.Status, entry.Error = Canceled, ""
			if cancelErr != nil {
				entry.Status, entry.Error = cancelPending, cancelErr.Error()
			}
		case worker.after == Paused && errors.Is(err, context.Canceled), errors.Is(err, download.ErrExternalPaused):
			entry.Status, entry.Error = Paused, ""
		default:
			entry.Status, entry.Error = Failed, err.Error()
		}
		if commitErr := q.commit(next); commitErr != nil {
			q.drainFailed = true
			// Keep the resumable state for the final close write or a user retry.
			if q.closing && entry.Status == Paused {
				q.state.Jobs[i] = *entry
				q.changed()
				return
			}
			failed := &q.state.Jobs[i]
			failed.Status, failed.Stage, failed.Speed, failed.Error = Failed, "", 0, commitErr.Error()
			if worker.after == Canceled && job.Request.External.Endpoint != "" && err != nil {
				failed.Status = cancelPending
			}
			failed.StopAs = ""
			q.outcome(job.ID, failed.Status)
			q.changed()
			return
		}
		switch entry.Status {
		case Failed:
			q.record(worker.run, Failed, err)
		case cancelPending:
			q.record(worker.run, cancelPending, cancelErr)
		default:
			q.record(worker.run, entry.Status, nil)
		}
		cleanup = entry.Status == Completed || entry.Status == Canceled
		q.outcome(job.ID, entry.Status)
		if entry.Status == Canceled || entry.Status == cancelPending {
			q.drainFailed = true
		}
		completed = entry.Status == Completed
		return
	}
}

// A short burst (for example, both streams reporting) belongs to one sample.
func (w *worker) updateSpeed(job *Job, p download.Progress, now time.Time) {
	elapsed := now.Sub(w.lastAt)
	switch {
	case p.ResetSpeed || p.Stage != "downloading" || job.Stage != "downloading" ||
		p.Bytes < job.Bytes || p.ResumeAria != nil || w.resumeAria != nil || w.lastAt.IsZero():
		job.Speed = 0
	case elapsed < 100*time.Millisecond:
		return
	default:
		job.Speed = max(0, int64(float64(p.Bytes-w.lastBytes)/elapsed.Seconds()))
	}
	w.lastAt, w.lastBytes = now, p.Bytes
}

func (q *Queue) progress(id string, progress download.Progress) {
	q.mu.Lock()
	defer q.mu.Unlock()
	worker := q.workers[id]
	if worker == nil || worker.after != "" {
		return
	}
	for index := range q.state.Jobs {
		job := &q.state.Jobs[index]
		if job.ID != id {
			continue
		}
		worker.updateSpeed(job, progress, time.Now())
		if progress.ResumeAria != nil {
			defer q.finishBatch(false)
			job.Status, job.Speed = Paused, 0
			progress.Stage = ""
		} else if worker.resumeAria != nil {
			job.Status = Running
		}
		worker.resumeAria = progress.ResumeAria
		stageChanged := job.Stage != progress.Stage
		job.Stage = progress.Stage
		if stageChanged {
			if job.Status == Paused {
				q.record(worker.run, Paused, nil)
			} else {
				q.record(worker.run, job.Stage, nil)
			}
		}
		if progress.Playback != nil {
			job.Playback = progress.Playback
		}
		if progress.Stage != "resolving" {
			job.Bytes = progress.Bytes
		}
		// One snapshot covers all workers. Save phase transitions and corrected
		// totals immediately, and checkpoint ongoing transfers at most every 5s.
		canReplace := !progress.Estimated || job.Total == 0 || job.Estimated
		changed := job.Total != progress.Total || job.Estimated != progress.Estimated
		updateTotal := progress.Total > 0 && canReplace && changed
		if updateTotal || stageChanged || time.Since(q.lastSave) >= 5*time.Second {
			next := q.state
			next.Jobs = slices.Clone(next.Jobs)
			if updateTotal {
				next.Jobs[index].Total, next.Jobs[index].Estimated = progress.Total, progress.Estimated
			}
			_ = q.commit(next)
			return
		}
		q.changed()
		return
	}
}

// CloseIfDrained rechecks the original completion under the same lock that
// prevents new work. A delayed automatic exit must never pause a new batch.
func (q *Queue) CloseIfDrained() (bool, error) {
	q.mu.Lock()
	if !q.drained || q.closing || q.drainFailed || !q.state.Settings.QuitWhenDone {
		q.mu.Unlock()
		return false, nil
	}
	return true, q.closeLocked()
}

func (q *Queue) Close() error {
	q.mu.Lock()
	return q.closeLocked()
}

// Takes ownership of q.mu and releases it before waiting for workers.
func (q *Queue) closeLocked() error {
	q.drained = false
	q.results = nil
	q.closing = true
	for i := range q.state.Jobs {
		job := &q.state.Jobs[i]
		if job.Status == Waiting {
			job.Status, job.Stage, job.Speed = Paused, "", 0
		}
	}
	for _, worker := range q.workers {
		if worker.after == "" {
			worker.after = Paused
		}
		worker.cancel()
	}
	q.mu.Unlock()
	q.finished.Wait()
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.readOnly || len(q.state.Jobs) == 0 && q.state.Revision == 0 {
		return nil
	}
	return q.commit(q.state)
}

func (q *Queue) work(job Job) string {
	if job.Work != "" {
		return job.Work
	}
	return filepath.Join(q.directory, "transfers", job.ID)
}

func (q *Queue) stopExternal(job Job) error {
	if job.Request.External.Endpoint == "" {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	return download.CancelExternal(ctx, job.Request.External, q.work(job))
}

func (q *Queue) ChangeDirectory(id, directory string) error {
	if !filepath.IsAbs(directory) {
		return errors.New("请选择有效的成品目录")
	}
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.closing {
		return errors.New("队列正在关闭")
	}
	next := q.state
	next.Jobs = slices.Clone(next.Jobs)
	for i, job := range next.Jobs {
		if job.ID == id && job.Status == Failed {
			next.Jobs[i].Request.Directory = directory
			next.Jobs[i].Request.FFmpegPath = next.Settings.FFmpegPath
			next.Jobs[i].Status, next.Jobs[i].Error = Waiting, ""
			if err := q.commit(next); err != nil {
				return err
			}
			q.schedule()
			return nil
		}
	}
	return errors.New("仅失败任务可更换目录后重试")
}

// commit is called with q.mu held. Only persisted snapshots become visible.
func (q *Queue) commit(next Snapshot) error {
	if q.readOnly {
		return errors.New(q.state.Error)
	}
	if err := save(q.directory, next); err != nil {
		q.record(0, "save-queue", err)
		q.state.Error = "无法保存队列：" + err.Error()
		q.changed()
		return errors.New(q.state.Error)
	}
	next.Revision, next.Error = q.state.Revision, ""
	if !next.Settings.DownloadNotifications {
		q.results = nil
	}
	if q.drained && (!next.Settings.QuitWhenDone || slices.ContainsFunc(next.Jobs, func(job Job) bool {
		return job.Status == Waiting || job.Status == Running || job.Status == Paused || job.Status == stopping || job.Status == cancelPending
	})) {
		q.drained = false
	}
	q.state = next
	q.hasSaved = true
	q.lastSave = time.Now()
	q.changed()
	return nil
}

func (q *Queue) changed() {
	q.state.Revision++
	if q.onChange != nil {
		q.onChange()
	}
}

func transformSecrets(state *Snapshot, codec func(string) (string, error)) error {
	var err error
	state.Settings.External.Secret, err = codec(state.Settings.External.Secret)
	if err != nil {
		return err
	}
	for index := range state.Jobs {
		request := &state.Jobs[index].Request
		request.External.Secret, err = codec(request.External.Secret)
		if err != nil {
			return err
		}
	}
	return nil
}

func save(directory string, state Snapshot) error {
	state.Jobs = slices.Clone(state.Jobs)
	if err := transformSecrets(&state, download.EncodeRPCSecret); err != nil {
		return err
	}
	if err := os.MkdirAll(directory, 0o700); err != nil {
		return err
	}
	file, err := os.CreateTemp(directory, ".queue-")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	writeErr := json.NewEncoder(file).Encode(struct {
		Settings Settings `json:"settings"`
		Jobs     []Job    `json:"jobs"`
	}{state.Settings, state.Jobs})
	if err := errors.Join(writeErr, file.Sync(), file.Close()); err != nil {
		return err
	}
	return os.Rename(file.Name(), filepath.Join(directory, "queue.json"))
}

func (q *Queue) Reopen() {
	q.mu.Lock()
	defer q.mu.Unlock()
	q.closing = false
}

func samePart(job Job, cid int64, source string) bool {
	if job.CID != cid {
		return false
	}
	prior := download.SourceKind(job.Source)
	return prior == "" || prior == download.SourceKind(source)
}

// Ignore disabled settings and compare effective resolution values, not the
// memory addresses of optional booleans decoded from queue.json.
func effectiveOutput(req download.Request) download.AttachmentOptions {
	a := req.Attachments
	if a.Subtitle == "" || a.Subtitle == "none" {
		a.Subtitle = ""
		a.EmbedSubtitle = false
	}
	if a.Danmaku == "" || a.Danmaku == "none" {
		a.Danmaku = ""
		a.EmbedDanmaku = false
		a.Style = download.DanmakuStyle{}
	} else {
		defaults := download.DefaultDanmakuStyle()
		if !a.Style.Configured {
			a.Style = defaults
		}
		if a.Style.CustomResolution != nil && !*a.Style.CustomResolution {
			a.Style.Width, a.Style.Height = defaults.Width, defaults.Height
		}
		a.Style.CustomResolution = nil
	}
	if req.Container != "mkv" || req.Content == "audio" || req.Content == "attachments" {
		a.EmbedSubtitle, a.EmbedDanmaku = false, false
	}
	return a
}

func sameDirectory(a, b string) bool {
	if filepath.Clean(a) == filepath.Clean(b) {
		return true
	}
	first, err := os.Stat(a)
	if err != nil {
		return false
	}
	second, err := os.Stat(b)
	return err == nil && os.SameFile(first, second)
}

func (q *Queue) duplicateConfig(cid int64, source string, req download.Request) bool {
	return slices.ContainsFunc(q.state.Jobs, func(job Job) bool {
		if !samePart(job, cid, source) || !slices.Contains([]string{Waiting, Running, Paused, Failed, Completed, stopping, cancelPending}, job.Status) {
			return false
		}
		prior := job.Request
		if prior.Content != req.Content || prior.Choice != req.Choice || effectiveOutput(prior) != effectiveOutput(req) ||
			(req.Content != "audio" && req.Content != "attachments" && prior.Container != req.Container) || !sameDirectory(prior.Directory, req.Directory) {
			return false
		}
		if job.Status != Completed {
			return true
		}
		_, err := os.Stat(job.Result.Path)
		return err == nil
	})
}

func (q *Queue) DuplicatePages(video download.Video, directory string, pages []int) ([]int, error) {
	state := q.Snapshot()
	if directory == "" {
		directory = state.Settings.Directory
	}
	duplicates, err := download.ExistingParts(video, directory, state.Settings.NamePattern, pages)
	if err != nil {
		return nil, fmt.Errorf("检查成品目录: %w", err)
	}
	for _, part := range video.Parts {
		if !slices.Contains(pages, part.Page) || slices.Contains(duplicates, part.Page) {
			continue
		}
		for _, job := range state.Jobs {
			if !samePart(job, part.CID, video.Source()) || job.Status == Canceled || job.Status == Failed {
				continue
			}
			if job.Status == Completed {
				if _, err := os.Stat(job.Result.Path); err != nil {
					continue
				}
			}
			duplicates = append(duplicates, part.Page)
			break
		}
	}
	return duplicates, nil
}

// CloseForUpdate freezes an idle queue under its scheduling lock. Never
// interrupt a running stream or a merge to install a release.
func (q *Queue) CloseForUpdate() (bool, error) {
	q.mu.Lock()
	if q.readOnly || q.closing {
		q.mu.Unlock()
		return false, errors.New("下载队列暂时无法保存，请检查后重试")
	}
	if len(q.workers) != 0 {
		q.mu.Unlock()
		return false, nil
	}
	for _, j := range q.state.Jobs {
		if j.Status == Waiting || j.Status == Running || j.Status == stopping {
			q.mu.Unlock()
			return false, nil
		}
	}
	return true, q.closeLocked()
}
