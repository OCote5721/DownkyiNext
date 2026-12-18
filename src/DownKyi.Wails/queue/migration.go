package queue

import (
	"crypto/sha256"
	"encoding/base32"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"time"

	"downkyinext.local/app/download"
)

type Imported struct {
	Jobs     int    `json:"jobs"`
	History  int    `json:"history"`
	Settings bool   `json:"settings"`
	Account  bool   `json:"account"`
	Note     string `json:"note"`
}

type legacyPrefs struct {
	Directory                 string
	TransferDirectory         string
	StagingDirectory          string
	FFmpegPath                string
	ConfiguredFFmpegPath      string
	NamePattern               string
	Concurrency               int
	ConcurrentDownloadLimit   int
	Theme                     json.RawMessage
	ConfiguredAppearance      string
	Container                 json.RawMessage
	ConfiguredVideoContainer  string
	Content                   json.RawMessage
	Choice                    download.Choice
	Quality                   int
	Codec                     int
	AudioQuality              int
	ListenClipboard           bool
	AutoParseClipboard        bool
	ConfiguredClipboardAction string
	Cover                     bool
	SaveCover                 bool
	Subtitle                  bool
	SaveSubtitle              bool
	SubtitleFormat            json.RawMessage
	ConfiguredSubtitleFormat  string
	Danmaku                   bool
	SaveDanmaku               bool
	DanmakuFormat             json.RawMessage
	ConfiguredDanmakuFormat   string
	EmbedSubtitles            bool
	EmbedDanmaku              bool
	ConfiguredEmbedSubtitles  bool
	ConfiguredEmbedDanmaku    bool
	Aria                      struct {
		Enabled         bool
		Address         string
		SharedDirectory string
	}
}

type legacyItem struct {
	Title string
	Parts []legacyPart
}
type legacyPart struct {
	ID     int64
	CID    int64
	AID    int64
	BVID   string
	Number int
	Title  string
	Kind   json.RawMessage
}
type legacyJob struct {
	ID                    string
	Title                 string
	Directory             string
	Folder                string
	Item                  legacyItem
	Part                  legacyPart
	Options               legacyPrefs
	Selection             *download.Choice
	SubmittedAt           json.RawMessage
	TransferRoot          string
	CancellationRequested bool
	OutputsAreComplete    bool
	TransferSize          struct{ ReceivedBytes, TotalBytes int64 }
}
type legacyHistory struct {
	Path         string
	Date         json.RawMessage
	SubmittedAt  json.RawMessage
	JobCompleted *bool
	CompletedKey struct{ CID int64 }
	Key          struct{ CID int64 }
	Playback     struct{ Selection download.Choice }
}

func NativeDirectory() string {
	if runtime.GOOS == "windows" {
		return filepath.Join(os.Getenv("LOCALAPPDATA"), "DownKyi.Windows")
	}
	if config, err := os.UserConfigDir(); err == nil {
		return filepath.Join(config, "DownKyi")
	}
	return ""
}

// ImportNative reads a copy of the old profile. The native app retains ownership
// of its original transfer files and any external RPC tasks.
func (q *Queue) ImportNative(directory, platform string) (Imported, error) {
	if !filepath.IsAbs(directory) {
		return Imported{}, errors.New("请选择原生版数据目录")
	}
	if stat, err := os.Stat(directory); err != nil || !stat.IsDir() {
		return Imported{}, errors.New("无法访问原生版数据目录")
	}
	var prefs legacyPrefs
	var jobs []legacyJob
	var history []legacyHistory
	var hasPrefs bool
	var foundData bool
	defaultTransfer := filepath.Join(directory, "Transfers")
	var err error
	if platform == "windows" {
		hasPrefs, err = legacyRead(filepath.Join(directory, "settings.json"), &prefs)
		if err != nil {
			return Imported{}, err
		}
		var snapshot struct {
			Rows []struct {
				Job   legacyJob
				State int
			}
			History []legacyHistory
		}
		foundData, err = legacyRead(filepath.Join(directory, "queue.json"), &snapshot)
		if err != nil {
			return Imported{}, err
		}
		history = snapshot.History
		for _, row := range snapshot.Rows {
			if row.State != 5 && row.State != 7 {
				jobs = append(jobs, row.Job)
			}
		}
	} else {
		queuePath := filepath.Join(directory, "Transfers", "queue.json")
		foundData, err = legacyRead(queuePath, &jobs)
		if !foundData && err == nil {
			foundData, err = legacyRead(filepath.Join(directory, "queue.json"), &jobs)
			if foundData {
				defaultTransfer = directory
			}
		}
		if err != nil {
			return Imported{}, err
		}
		hasHistory, err := legacyRead(filepath.Join(directory, "history.json"), &history)
		if err != nil {
			return Imported{}, err
		}
		foundData = foundData || hasHistory
		plist := filepath.Join(directory, "org.downkyi.mac.plist")
		if directory == NativeDirectory() {
			if home, err := os.UserHomeDir(); err == nil {
				plist = filepath.Join(home, "Library", "Preferences", "org.downkyi.mac.plist")
			}
		}
		if data, err := exec.Command("/usr/bin/plutil", "-extract", "downloadPreferences", "raw", "-o", "-", plist).Output(); err == nil {
			decoded, decodeErr := base64.StdEncoding.DecodeString(strings.TrimSpace(string(data)))
			if decodeErr != nil {
				return Imported{}, decodeErr
			}
			if err := json.Unmarshal(decoded, &prefs); err != nil {
				return Imported{}, err
			}
			hasPrefs = true
		}
		if data, err := exec.Command("/usr/bin/plutil", "-extract", "downloadFolder", "raw", "-o", "-", plist).Output(); err == nil {
			prefs.Directory, hasPrefs = strings.TrimSpace(string(data)), true
		}
		if !hasHistory {
			if data, err := exec.Command("/usr/bin/plutil", "-extract", "downloadHistory", "raw", "-o", "-", plist).Output(); err == nil {
				decoded, decodeErr := base64.StdEncoding.DecodeString(strings.TrimSpace(string(data)))
				if decodeErr != nil {
					return Imported{}, decodeErr
				}
				if err := json.Unmarshal(decoded, &history); err != nil {
					return Imported{}, err
				}
				foundData = true
			}
		}
	}
	if !foundData && !hasPrefs {
		return Imported{}, nil
	}

	q.mu.Lock()
	defer q.mu.Unlock()
	next := q.state
	next.Jobs = slices.Clone(next.Jobs)
	imported := Imported{}
	if !q.hasSaved && hasPrefs {
		next.Settings = prefs.apply(next.Settings)
		if err := validate(next.Settings); err != nil {
			return Imported{}, fmt.Errorf("旧版设置无法导入：%w", err)
		}
		imported.Settings = true
	}
	ids, paths := make(map[string]bool), make(map[string]bool)
	for _, job := range next.Jobs {
		ids[job.ID] = true
		paths[job.Result.Path] = true
	}
	for _, item := range history {
		if !filepath.IsAbs(item.Path) || (item.JobCompleted != nil && !*item.JobCompleted) || paths[item.Path] {
			continue
		}
		id := importID(platform + ":history:" + item.Path)
		if ids[id] {
			continue
		}
		cid := max(item.Key.CID, item.CompletedKey.CID)
		created := legacyDate(item.SubmittedAt, item.Date)
		result := download.Result{Path: item.Path, Quality: item.Playback.Selection.Quality, Codec: item.Playback.Selection.Codec, AudioQuality: item.Playback.Selection.Audio}
		job := Job{ID: id, CID: cid, Title: filepath.Base(item.Path), Result: result, Created: created, Status: Completed}
		if finished := legacyDate(item.Date); !finished.IsZero() {
			job.CompletedAt = &finished
		}
		next.Jobs = append(next.Jobs, job)
		ids[id], paths[item.Path] = true, true
		imported.History++
	}
	for _, item := range jobs {
		if item.ID == "" || item.CancellationRequested || item.OutputsAreComplete {
			continue
		}
		id := importID(platform + ":job:" + strings.ToLower(item.ID))
		if ids[id] {
			continue
		}
		input := item.Part.BVID
		page := item.Part.Number
		switch enumValue(item.Part.Kind, []string{"video", "bangumi", "cheese"}) {
		case "bangumi":
			input, page = fmt.Sprintf("ep%d", item.Part.ID), 0
		case "cheese":
			input, page = fmt.Sprintf("https://www.bilibili.com/cheese/play/ep%d", item.Part.ID), 0
		default:
			if input == "" {
				input = fmt.Sprintf("av%d", item.Part.AID)
			}
		}
		if !download.Recognizes(input) {
			continue
		}
		settings := item.Options.apply(next.Settings)
		folder := legacyPath(item.Directory, item.Folder)
		if folder == "" {
			folder = settings.Directory
		}
		choice := download.Choice{Quality: settings.Quality, Codec: settings.Codec, Audio: settings.Audio}
		if item.Selection != nil {
			choice = *item.Selection
			choice.Exact = choice.Quality > 0
		}
		title := item.Item.Title
		if len(item.Item.Parts) > 1 {
			title = fmt.Sprintf("%s · P%d %s", title, item.Part.Number, item.Part.Title)
		}
		legacy := ""
		if uuidPattern.MatchString(item.ID) {
			transferRoot := legacyPath(item.TransferRoot, item.Options.TransferDirectory, item.Options.StagingDirectory)
			if transferRoot == "" {
				transferRoot = defaultTransfer
			}
			leaf := "download-" + strings.ToUpper(item.ID)
			if platform == "windows" {
				leaf = strings.ToLower(strings.ReplaceAll(item.ID, "-", ""))
			}
			legacy = filepath.Join(transferRoot, leaf)
		}
		next.Jobs = append(next.Jobs, Job{ID: id, CID: item.Part.CID, Title: title, Source: input, Created: legacyDate(item.SubmittedAt),
			Status: Paused, Total: item.TransferSize.TotalBytes, Error: "从原生版导入。继续时尝试复用可以核验的音视频中转。",
			Request: download.Request{Input: input, Directory: folder, Page: page, FFmpegPath: settings.FFmpegPath, Container: settings.Container,
				Content: settings.Content, Choice: choice, NamePattern: settings.NamePattern, Attachments: settings.Attachments, LegacyTransfer: legacy}})
		ids[id] = true
		imported.Jobs++
	}
	if imported.Jobs+imported.History == 0 && !imported.Settings {
		return imported, nil
	}
	slices.SortStableFunc(next.Jobs, func(a, b Job) int { return b.Created.Compare(a.Created) })
	return imported, q.commit(next)
}

func legacyRead(path string, into any) (bool, error) {
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if err := json.Unmarshal(data, into); err != nil {
		return false, fmt.Errorf("读取旧版 %s: %w", filepath.Base(path), err)
	}
	return true, nil
}

func (p legacyPrefs) apply(settings Settings) Settings {
	if directory := legacyPath(p.Directory); directory != "" {
		settings.Directory = directory
	}
	if path := legacyPath(p.TransferDirectory, p.StagingDirectory); path != "" {
		settings.TransferDir = path
	}
	if path := legacyPath(p.FFmpegPath, p.ConfiguredFFmpegPath); path != "" {
		settings.FFmpegPath = path
	}
	if concurrency := max(p.Concurrency, p.ConcurrentDownloadLimit); concurrency > 0 {
		settings.Parallel = min(concurrency, 6)
	}
	if p.NamePattern != "" {
		settings.NamePattern = p.NamePattern
	}
	if value := preferenceValue(p.ConfiguredAppearance, p.Theme, []string{"system", "light", "dark"}); value != "" {
		settings.Theme = value
	}
	if value := preferenceValue(p.ConfiguredVideoContainer, p.Container, []string{"mkv", "mp4"}); value != "" {
		settings.Container = value
	}
	switch enumValue(p.Content, []string{"both", "video", "audio", "attachments"}) {
	case "both":
		settings.Content = "both"
	case "video", "videoOnly":
		settings.Content = "video"
	case "audio", "audioOnly":
		settings.Content = "audio"
	case "attachments", "attachmentsOnly":
		settings.Content = "attachments"
	}
	if value := max(p.Choice.Quality, p.Quality); value > 0 {
		settings.Quality = value
	}
	if value := max(p.Choice.Codec, p.Codec); value > 0 {
		settings.Codec = value
	}
	if value := max(p.Choice.Audio, p.AudioQuality); value > 0 {
		settings.Audio = value
	}
	if p.ConfiguredClipboardAction == "parse" || p.ConfiguredClipboardAction == "" && p.AutoParseClipboard {
		settings.Clipboard = "parse"
	} else if p.ConfiguredClipboardAction == "fill" || p.ConfiguredClipboardAction == "" && p.ListenClipboard {
		settings.Clipboard = "fill"
	}
	settings.Attachments.Cover = p.Cover || p.SaveCover
	formats := []string{"none", "ass", "srt"}
	settings.Attachments.Subtitle = preferenceValue(p.ConfiguredSubtitleFormat, p.SubtitleFormat, formats)
	if settings.Attachments.Subtitle == "" && (p.Subtitle || p.SaveSubtitle) {
		settings.Attachments.Subtitle = "srt"
	}
	settings.Attachments.Danmaku = preferenceValue(p.ConfiguredDanmakuFormat, p.DanmakuFormat, formats)
	if settings.Attachments.Danmaku == "" && (p.Danmaku || p.SaveDanmaku) {
		settings.Attachments.Danmaku = "ass"
	}
	settings.Attachments.EmbedSubtitle = p.EmbedSubtitles || p.ConfiguredEmbedSubtitles
	settings.Attachments.EmbedDanmaku = p.EmbedDanmaku || p.ConfiguredEmbedDanmaku
	if p.Aria.Enabled {
		settings.External.Endpoint, settings.External.RemoteDirectory = p.Aria.Address, p.Aria.SharedDirectory
	}
	return settings
}

func legacyPath(values ...string) string {
	for _, path := range values {
		if uri, err := url.Parse(path); err == nil && uri.Scheme == "file" {
			path = uri.Path
		}
		if filepath.IsAbs(path) {
			return filepath.Clean(path)
		}
	}
	return ""
}

func legacyDate(values ...json.RawMessage) time.Time {
	for _, raw := range values {
		var date time.Time
		if json.Unmarshal(raw, &date) == nil && !date.IsZero() {
			return date
		}
		var seconds float64
		if len(raw) != 0 && string(raw) != "null" && json.Unmarshal(raw, &seconds) == nil {
			return time.Unix(978307200+int64(seconds), 0)
		}
	}
	return time.Time{}
}

func preferenceValue(configured string, value json.RawMessage, names []string) string {
	// Persist only canonical values that the queue can read on the next start.
	for _, candidate := range []string{configured, enumValue(value, names)} {
		for _, name := range names {
			if strings.EqualFold(strings.TrimSpace(candidate), name) {
				return name
			}
		}
	}
	return ""
}

func enumValue(value json.RawMessage, names []string) string {
	if len(value) == 0 || string(value) == "null" {
		return ""
	}
	var name string
	if json.Unmarshal(value, &name) == nil {
		return name
	}
	var index int
	if json.Unmarshal(value, &index) == nil && index >= 0 && index < len(names) {
		return names[index]
	}
	return ""
}

func importID(key string) string {
	digest := sha256.Sum256([]byte(key))
	return base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(digest[:])[:26]
}

var uuidPattern = regexp.MustCompile(`(?i)^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$`)
