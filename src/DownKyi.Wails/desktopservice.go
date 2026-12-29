package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"downkyinext.local/app/download"
	"downkyinext.local/app/internal/mediatool"
	"downkyinext.local/app/queue"
	"github.com/wailsapp/wails/v3/pkg/application"
)

// DesktopService is the bridge between Vue and the desktop services. Wails
// generates TypeScript bindings from the exported methods below.
type DesktopService struct {
	app         *application.App
	window      *application.WebviewWindow
	trayPopup   *application.WebviewWindow
	downloads   *download.Service
	jobs        *queue.Queue
	tools       *toolQueue
	confirmQuit func()
	profile     string
	mica        bool
	updates     updateSession
	exit        *exitCoordinator
	notifier    *downloadNotifier
}

// InstalledFonts returns family names only, never local font paths.
func (s *DesktopService) InstalledFonts() ([]string, error) { return installedFonts() }

func (s *DesktopService) MicaEnabled() bool {
	return s.mica && activeBackdrop(s.window, application.Mica)
}

func (s *DesktopService) Snapshot() queue.Snapshot { return s.jobs.Snapshot() }
func (*DesktopService) Platform() string           { return runtime.GOOS }

type SettingsDefaults struct {
	Initial     queue.Settings `json:"initial"`
	Directory   string         `json:"directory"`
	TransferDir string         `json:"transferDir"`
	UserAgent   string         `json:"userAgent"`
	FFmpegPath  string         `json:"ffmpegPath"`
	NamePattern string         `json:"namePattern"`
	DanmakuFont string         `json:"danmakuFont"`
	RPCEndpoint string         `json:"rpcEndpoint"`
}

func (s *DesktopService) SettingsDefaults() SettingsDefaults {
	ffmpeg, _ := download.FFmpeg("")
	return SettingsDefaults{
		Initial:   queue.DefaultSettings(),
		Directory: queue.DefaultDownloadsDirectory(), TransferDir: s.defaultTransferDirectory(),
		UserAgent: download.DefaultUserAgent, FFmpegPath: ffmpeg, NamePattern: download.DefaultNamePattern,
		DanmakuFont: download.DefaultDanmakuStyle().Font, RPCEndpoint: "http://127.0.0.1:6800/jsonrpc",
	}
}

func (*DesktopService) PreviewName(pattern, content, container string) string {
	return download.PreviewName(pattern, content, container)
}

func (s *DesktopService) SaveSettings(settings queue.Settings) error {
	if err := s.jobs.SaveSettings(settings); err != nil {
		return err
	}
	s.downloads.ConfigureNetwork(settings.Network)
	return nil
}

// ConfirmDownloadDirectory is only used for manual submission in ask mode.
// Explicit browse buttons always open the directory picker.
func (s *DesktopService) ConfirmDownloadDirectory(directory string) (string, error) {
	if runtime.GOOS == "windows" && strings.EqualFold(filepath.Clean(directory), filepath.Clean(queue.DefaultDownloadsDirectory())) {
		if info, err := os.Stat(directory); err == nil && info.IsDir() {
			return directory, nil
		}
	}
	return s.ChooseDirectory(directory)
}

func (s *DesktopService) ChooseDirectory(directory string) (string, error) {
	dialog := s.app.Dialog.OpenFile().AttachToWindow(s.window).CanChooseFiles(false).
		CanChooseDirectories(true).CanCreateDirectories(true).SetTitle("选择下载目录")
	if filepath.IsAbs(directory) {
		dialog.SetDirectory(directory)
	}
	return dialog.PromptForSingleSelection()
}

func (s *DesktopService) ChooseFFmpeg() (string, error) {
	return s.app.Dialog.OpenFile().AttachToWindow(s.window).SetTitle("选择 FFmpeg").PromptForSingleSelection()
}

func (s *DesktopService) TestFFmpeg(ctx context.Context, path string) (string, error) {
	ffmpeg, err := download.FFmpeg(path)
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	output, err := mediatool.CommandContext(ctx, ffmpeg, "-version").Output()
	if err != nil {
		return "", fmt.Errorf("无法运行 FFmpeg: %w", err)
	}
	line, _, _ := strings.Cut(string(output), "\n")
	return strings.TrimSpace(line), nil
}

func (s *DesktopService) Enqueue(ctx context.Context, input, directory string, pages []int, choices map[int]download.Choice, automatic bool, cids map[int]int64) (int, error) {
	ctx, cancel := context.WithTimeout(ctx, 35*time.Second)
	defer cancel()
	video, err := s.downloads.Preview(ctx, input)
	if err != nil {
		return 0, err
	}
	for _, page := range pages {
		if cids[page] <= 0 {
			return 0, errors.New("分集信息缺失，请重新解析")
		}
		if _, err := video.CheckedPart(page, cids[page]); err != nil {
			return 0, err
		}
	}
	return s.jobs.Enqueue(video, input, directory, pages, choices, automatic)
}

func (s *DesktopService) TaskAction(id, action string) error { return s.jobs.Act(id, action) }
func (s *DesktopService) BatchAction(action string, ids []string) error {
	if action == "cancel" {
		return s.jobs.CancelSelected(ids)
	}
	return s.jobs.ActAll(action)
}

func (s *DesktopService) ClearCompleted(ids []string) error {
	return s.jobs.ClearSelected(queue.Completed, ids)
}

func (s *DesktopService) ClearCanceled(ids []string) error {
	return s.jobs.ClearSelected(queue.Canceled, ids)
}

func (s *DesktopService) OpenDirectory(path string) error {
	if stat, err := os.Stat(path); err != nil || !stat.IsDir() {
		return errors.New("目录不可用")
	}
	return s.app.Env.OpenFileManager(path, false)
}

func (s *DesktopService) defaultTransferDirectory() string {
	return filepath.Join(s.profile, "transfers")
}

func (s *DesktopService) OpenTransferDirectory(path string) error {
	if path == "" {
		path = s.defaultTransferDirectory()
	}
	if !filepath.IsAbs(path) {
		return errors.New("中转目录应为绝对路径")
	}
	if err := os.MkdirAll(path, 0700); err != nil {
		return fmt.Errorf("无法打开中转目录：%w", err)
	}
	return s.OpenDirectory(path)
}

func (s *DesktopService) OpenResult(id string, reveal bool) error {
	for _, job := range s.jobs.Snapshot().Jobs {
		if job.ID != id || job.Status != queue.Completed {
			continue
		}
		return s.openResultPath(job.Result.Path, reveal)
	}
	return errors.New("没有可打开的成品")
}

func (s *DesktopService) OpenAttachment(id string, index int) error {
	for _, job := range s.jobs.Snapshot().Jobs {
		if job.ID == id && job.Status == queue.Completed && index >= 0 && index < len(job.Result.Attachments) {
			return s.openResultPath(job.Result.Attachments[index], false)
		}
	}
	return errors.New("没有可打开的附件")
}

func (s *DesktopService) openResultPath(path string, reveal bool) error {
	if !resultExists(path) {
		return errors.New("成品已移走或删除")
	}
	if reveal {
		return s.app.Env.OpenFileManager(path, true)
	}
	return s.app.Browser.OpenFile(path)
}

type QueueFiles struct {
	Available bool   `json:"available"`
	Size      int64  `json:"size"`
	Work      string `json:"work,omitempty"`
}

func (s *DesktopService) QueueFileDetails() map[string]QueueFiles {
	result := make(map[string]QueueFiles)
	for _, job := range s.jobs.Snapshot().Jobs {
		switch job.Status {
		case queue.Completed:
			info, err := os.Stat(job.Result.Path)
			files := QueueFiles{}
			if err == nil && info.Mode().IsRegular() {
				files.Available, files.Size = true, info.Size()
			}
			result[job.ID] = files
		case queue.Failed:
			path := job.Work
			if path == "" {
				path = filepath.Join(s.defaultTransferDirectory(), job.ID)
			}
			if info, err := os.Stat(path); err == nil && info.IsDir() {
				result[job.ID] = QueueFiles{Work: path}
			}
		}
	}
	return result
}

func resultExists(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.Mode().IsRegular()
}

func (s *DesktopService) WindowAction(action string) {
	switch action {
	case "minimise":
		s.window.Minimise()
	case "maximise":
		s.window.ToggleMaximise()
	case "close":
		s.window.Hide()
	case "quit":
		s.app.Quit()
	case "confirm-quit":
		if s.confirmQuit != nil {
			s.confirmQuit()
		}
	}
}

func (s *DesktopService) OpenToolbarMenu(x, y int) {
	if runtime.GOOS == "darwin" {
		s.window.OpenContextMenu(&application.ContextMenuData{Id: "toolbar-more", X: x, Y: y})
	}
}

func (s *DesktopService) TestRPC(ctx context.Context, external download.External) (string, error) {
	version, err := external.Version(ctx)
	s.jobs.RecordOperation("test-aria2", err)
	return version, err
}
func (s *DesktopService) ChangeDirectory(id, path string) error {
	return s.jobs.ChangeDirectory(id, path)
}

func (s *DesktopService) ClipboardSource() string {
	text, ok := s.app.Clipboard.Text()
	if !ok || !download.Recognizes(text) {
		return ""
	}
	return strings.TrimSpace(text)
}

func (*DesktopService) NativeDirectory() string { return queue.NativeDirectory() }

func (s *DesktopService) ImportNative(directory string) (queue.Imported, error) {
	result, err := s.jobs.ImportNative(directory, runtime.GOOS)
	if err != nil {
		return result, err
	}
	if result.Settings {
		s.downloads.ConfigureNetwork(s.jobs.Snapshot().Settings.Network)
	}
	result.Account, err = s.downloads.ImportSession(directory, s.profile, runtime.GOOS)
	if err != nil {
		result.Note = err.Error()
	}
	if result.Account {
		s.app.Event.Emit("account:changed")
	}
	return result, nil
}

type DownloadCheck struct {
	Duplicates    []int `json:"duplicates"`
	MissingFFmpeg bool  `json:"missingFFmpeg"`
}

func (s *DesktopService) CheckDownload(video download.Video, directory string, pages []int, automatic bool) (DownloadCheck, error) {
	var check DownloadCheck
	settings := s.jobs.Snapshot().Settings
	if settings.Content != "attachments" {
		_, err := download.FFmpeg(settings.FFmpegPath)
		check.MissingFFmpeg = err != nil
	}
	if automatic {
		return check, nil
	}
	var err error
	check.Duplicates, err = s.jobs.DuplicatePages(video, directory, pages)
	return check, err
}

// SyncToolbar returns false when navigation should stay in the web view.
func (s *DesktopService) SyncToolbar(tab int, loggedIn, modal bool, theme string) bool {
	return s.syncToolbar(tab, loggedIn, modal, theme)
}

// QueueMenuItem contains presentation data only. Vue retains the actual actions.
type QueueMenuItem struct {
	Title    string `json:"title"`
	Icon     string `json:"icon"`
	Disabled bool   `json:"disabled"`
	Divider  bool   `json:"divider"`
}

// OpenQueueMenu returns a zero-based index, -1 for dismissal, or -2 for web fallback.
func (s *DesktopService) OpenQueueMenu(session int, right, top, bottom float64, items []QueueMenuItem) int {
	return s.openQueueMenu(session, right, top, bottom, items)
}

// ConfirmAction returns 1 for primary approval, 2 for the optional alternative
// button, 0 for dismissal, and -2 when the frontend should present its own dialog.
func (s *DesktopService) ConfirmAction(title, message, confirm, cancel, alternative string, informational bool) int {
	return s.confirmAction(title, message, confirm, cancel, alternative, informational)
}
