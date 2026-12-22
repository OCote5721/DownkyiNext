package download

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/cookiejar"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode"
)

type Service struct {
	limit            atomic.Pointer[mediaLimit]
	api              *http.Client
	media            *http.Client
	sessionMu        sync.Mutex
	navMu            sync.Mutex
	navExpires       time.Time
	navValue         navigation
	navGeneration    uint64
	navCall          *navigationCall
	onAccountExpired func()
	network          *networkTransport
}

func New() *Service {
	jar, _ := cookiejar.New(nil)
	transport := &networkTransport{}
	service := &Service{
		network: transport,
		api: &http.Client{
			Timeout: 30 * time.Second, Jar: jar, Transport: transport,
			CheckRedirect: func(*http.Request, []*http.Request) error {
				return http.ErrUseLastResponse
			},
		},
		media: &http.Client{
			Transport: transport,
			CheckRedirect: func(req *http.Request, prev []*http.Request) error {
				if len(prev) >= 5 || req.URL.Scheme != "https" || req.URL.User != nil {
					return errors.New("媒体地址跳转无效")
				}
				return nil
			},
		},
	}
	service.ConfigureNetwork(Network{})
	return service
}

type Request struct {
	ExpectedCID    int64             `json:"expectedCID,omitempty"`
	Input          string            `json:"input"`
	Directory      string            `json:"directory"`
	Page           int               `json:"page"`
	FFmpegPath     string            `json:"ffmpegPath"`
	Container      string            `json:"container"`
	Content        string            `json:"content"`
	Choice         Choice            `json:"choice"`
	Attachments    AttachmentOptions `json:"attachments"`
	NamePattern    string            `json:"namePattern"`
	External       External          `json:"external"`
	LegacyTransfer string            `json:"legacyTransfer"`
}

const DefaultNamePattern = "[{id}] {title}{partSuffix}"

type Choice struct {
	Quality int  `json:"quality"`
	Codec   int  `json:"codec"`
	Audio   int  `json:"audio"`
	Exact   bool `json:"exact"`
}

type PlaybackOptions struct {
	Choices     []Choice `json:"choices"`
	Recommended Choice   `json:"recommended"`
	Progressive bool     `json:"progressive"`
}

type PlaybackDetails struct {
	Quality      int  `json:"quality"`
	Codec        int  `json:"codec"`
	AudioQuality int  `json:"audioQuality"`
	Progressive  bool `json:"progressive"`
}

type Result struct {
	Path         string   `json:"path"`
	Attachments  []string `json:"attachments"`
	Size         int64    `json:"size"`
	Quality      int      `json:"quality"`
	Codec        int      `json:"codec"`
	AudioQuality int      `json:"audioQuality"`
	Progressive  bool     `json:"progressive,omitempty"`
}

type Progress struct {
	ResumeAria chan<- struct{}  `json:"-"`
	ResetSpeed bool             `json:"-"` // Existing checkpoint bytes are not network traffic.
	Estimated  bool             `json:"estimated,omitempty"`
	Stage      string           `json:"stage"`
	Bytes      int64            `json:"bytes"`
	Total      int64            `json:"total"`
	Playback   *PlaybackDetails `json:"playback,omitempty"`
}

// Download fetches one selected part and publishes a Matroska file. The progress
// callback, when supplied, is called serially before Download returns.
func (s *Service) Download(ctx context.Context, request Request, progress func(Progress)) (Result, error) {
	if strings.TrimSpace(request.Directory) == "" {
		return Result{}, errors.New("请选择成品目录")
	}
	ffmpeg, err := FFmpeg(request.FFmpegPath)
	if err != nil {
		return Result{}, err
	}
	request.FFmpegPath = ffmpeg
	dir, err := filepath.Abs(request.Directory)
	if err != nil {
		return Result{}, fmt.Errorf("读取成品目录: %w", err)
	}
	work, err := os.MkdirTemp(dir, ".downkyi-")
	if err != nil {
		return Result{}, fmt.Errorf("准备成品目录: %w", err)
	}
	result, err := s.Run(ctx, request, work, progress)
	if err != nil {
		_, planErr := os.Stat(filepath.Join(work, "mux.json"))
		if request.External.Endpoint != "" || planErr == nil {
			return Result{}, fmt.Errorf("中转目录已保留 %s: %w", work, err)
		}
	}
	Cleanup(work)
	return result, err
}

// Run uses a private, persistent work directory owned by one queue entry.
func (s *Service) Run(ctx context.Context, request Request, work string, progress func(Progress)) (Result, error) {
	dir, err := filepath.Abs(request.Directory)
	if err != nil || request.Directory == "" {
		return Result{}, errors.New("请选择成品目录")
	}
	if err := os.MkdirAll(work, 0o700); err != nil {
		return Result{}, fmt.Errorf("准备中转目录: %w", err)
	}
	state, err := readPublication(work)
	if err != nil {
		return Result{}, err
	} else if state != nil {
		if progress != nil {
			progress(Progress{Stage: "publishing", Bytes: state.Bytes, Total: state.Bytes})
		}
		result, deliveryErr := state.deliverAll(ctx, work, dir)
		if deliveryErr != errMissingReady {
			return result, deliveryErr
		}
	}
	plan, err := loadMuxPlan(work, request)
	if err != nil {
		return Result{}, err
	}
	if plan != nil {
		return plan.finish(ctx, request, work, dir, progress)
	}
	if state != nil {
		return Result{}, errMissingReady
	}

	if progress != nil {
		progress(Progress{Stage: "resolving"})
	}
	video, key, err := s.resolve(ctx, request.Input)
	if err != nil {
		return Result{}, err
	}
	part, err := video.CheckedPart(request.Page, request.ExpectedCID)
	if err != nil {
		return Result{}, err
	}
	_, extension := outputFormat(request.Content, request.Container)
	var result Result
	var bytes int64
	var streams []stream
	if request.Content != "attachments" {
		resolveStreams := func(ctx context.Context, initial bool) ([]stream, Result, error) {
			playback, err := s.playback(ctx, video, part, key)
			if err != nil {
				return nil, Result{}, err
			}
			tracks, selected, err := playback.selectStreams(request.Choice, request.Content)
			for i := range tracks {
				tracks[i].key = fmt.Sprintf("%d:%s:%d:%d:%d", part.CID, tracks[i].name, selected.Quality, selected.Codec, selected.AudioQuality)
			}
			if initial && err == nil && progress != nil {
				total := playback.earlyTotal(selected, part.Duration)
				progress(Progress{Stage: "resolving", Total: total, Estimated: total > 0, Playback: &PlaybackDetails{
					Quality: selected.Quality, Codec: selected.Codec, AudioQuality: selected.AudioQuality, Progressive: selected.Progressive,
				}})
			}
			return tracks, selected.Result, err
		}
		streams, result, err = resolveStreams(ctx, true)
		if err != nil {
			return Result{}, err
		}
		if request.External.Endpoint != "" {
			bytes, err = s.fetchAriaStreams(ctx, work, streams, request.External, progress)
		} else {
			if request.LegacyTransfer != "" {
				s.importStreams(ctx, request.LegacyTransfer, work, streams)
			}
			bytes, err = s.fetchHTTPStreams(ctx, work, streams, func(ctx context.Context) ([]stream, error) {
				tracks, _, err := resolveStreams(ctx, false)
				return tracks, err
			}, progress)
		}
		if err != nil {
			return Result{}, err
		}
	}
	var attachments []attachment
	options := request.Attachments
	if options.Cover || validTextFormat(options.Subtitle) || validTextFormat(options.Danmaku) {
		if progress != nil {
			progress(Progress{Stage: "attachments", Bytes: bytes, Total: bytes})
		}
		attachments, err = s.attachments(ctx, work, video, part, key, options, extension == ".mkv")
		if err != nil {
			return Result{}, err
		}
	}
	if extension == "" && len(attachments) == 0 {
		return Result{}, errors.New("此分集没有所选附件")
	}
	plan = &muxPlan{RequestID: muxRequestID(request), Name: outputNameFor(video, part, request.NamePattern), Bytes: bytes, Result: result, Attachments: attachments}
	if extension != "" {
		if err := plan.save(work, streams); err != nil {
			return Result{}, err
		}
	}
	return plan.finish(ctx, request, work, dir, progress)
}

func FFmpeg(preferred string) (string, error) {
	if preferred == "" {
		preferred = "ffmpeg"
	}
	if path, err := exec.LookPath(preferred); err == nil {
		return path, nil
	}
	if preferred == "ffmpeg" {
		for _, candidate := range []string{"/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/local/bin/ffmpeg"} {
			if path, err := exec.LookPath(candidate); err == nil {
				return path, nil
			}
		}
		if exe, err := os.Executable(); err == nil {
			if path, err := exec.LookPath(filepath.Join(filepath.Dir(exe), "tools", "ffmpeg")); err == nil {
				return path, nil
			}
		}
	}
	if preferred == "" || preferred == "ffmpeg" {
		return "", errors.New("未检测到 FFmpeg，请在设置中指定路径")
	}
	return "", fmt.Errorf("找不到 FFmpeg（%s），请检查设置中的路径", preferred)
}

// CheckedPart rejects a changed episode list before fetching media URLs.
func (v Video) CheckedPart(page int, cid int64) (Part, error) {
	part, err := v.part(page)
	if err == nil && cid != 0 && cid != part.CID {
		return Part{}, fmt.Errorf("第 %d 集内容已变化，请重新解析", part.Page)
	}
	return part, err
}

func (v Video) part(page int) (Part, error) {
	if page == 0 {
		page = v.SelectedPage
	}
	for _, part := range v.Parts {
		if part.Page == page {
			return part, nil
		}
	}
	return Part{}, fmt.Errorf("视频没有第 %d 个分集", page)
}

func (s *Service) PlaybackOptions(ctx context.Context, input string, page int, preferred Choice, cid int64) (PlaybackOptions, error) {
	video, key, err := s.resolve(ctx, input)
	if err != nil {
		return PlaybackOptions{}, err
	}
	part, err := video.CheckedPart(page, cid)
	if err != nil {
		return PlaybackOptions{}, err
	}
	playback, err := s.playback(ctx, video, part, key)
	if err != nil {
		return PlaybackOptions{}, err
	}
	return playback.options(preferred)
}

func outputFormat(content, container string) (string, string) {
	switch {
	case content == "attachments":
		return "", ""
	case content == "audio":
		return "ipod", ".m4a"
	case container == "mp4":
		return "mp4", ".mp4"
	default:
		return "matroska", ".mkv"
	}
}

// PreviewName uses the same sanitization, truncation and extension as publication.
// Attachment suffixes depend on the tracks available for a real episode.
func PreviewName(pattern, content, container string) string {
	// Keep the ss28324 example offline, including the site's episode label.
	part := Part{Page: 2, Title: "2 · 抢夺四魂之玉的妖怪", CID: 126446040,
		Episode: 289987, BVID: "BV18Q4y1v7Ra", AID: 719339486}
	video := Video{Title: "犬夜叉", Kind: "season", Reference: "ss28324",
		Parts: []Part{{Page: 1}, part}}
	_, ext := outputFormat(content, container)
	return outputNameFor(video, part, strings.TrimSpace(pattern)) + ext
}

func outputNameFor(video Video, part Part, pattern string) string {
	if part.Episode > 0 && video.Kind != "course" {
		if part.BVID != "" {
			video.BVID = part.BVID
		}
		if part.AID > 0 {
			video.AID = part.AID
		}
		part.Title = strings.TrimPrefix(part.Title, strconv.Itoa(part.Page)+" · ")
	}
	return formatOutputName(video, part, pattern)
}

func formatOutputName(video Video, part Part, pattern string) string {
	id := video.Source()
	if part.Episode > 0 {
		id = fmt.Sprintf("ep%d", part.Episode)
	}
	partTitle := filenameText(part.Title, fmt.Sprintf("第 %d 集", part.Page), 86)
	suffix := ""
	if len(video.Parts) > 1 {
		suffix = fmt.Sprintf(" - P%d %s", part.Page, partTitle)
	}
	if strings.TrimSpace(pattern) == "" {
		pattern = DefaultNamePattern
	}
	title := filenameText(video.Title, "未命名视频", 115)
	name := strings.NewReplacer("{id}", id, "{title}", title, "{partSuffix}", suffix, "{part}", partTitle,
		"{number}", fmt.Sprint(part.Page), "{cid}", fmt.Sprint(part.CID), "{bv}", video.BVID, "{av}", fmt.Sprint(video.AID)).Replace(pattern)
	return filenameText(name, "未命名视频", 210)
}

func filenameText(text, fallback string, limit int) string {
	text = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || strings.ContainsRune(`<>:"/\|?*`, r) {
			return '_'
		}
		return r
	}, strings.TrimSpace(text))
	for i := range text {
		if i >= limit {
			text = text[:i]
			break
		}
	}
	if text = strings.Trim(text, " ."); text == "" {
		return fallback
	}
	return text
}

// ExistingParts returns selected parts whose current or default name is already on disk.
func ExistingParts(video Video, dir, pattern string, pages []int) ([]int, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	var duplicates []int
	for _, page := range pages {
		part, err := video.part(page)
		if err != nil {
			continue
		}
		names := []string{outputNameFor(video, part, pattern), outputNameFor(video, part, "")}
		if part.Episode > 0 && video.Kind != "course" {
			// Build 42 and earlier used the unmodified title and season-level IDs.
			names = append(names, formatOutputName(video, part, pattern), formatOutputName(video, part, ""))
		}
		for _, entry := range entries {
			if entry.IsDir() {
				continue
			}
			extension := strings.ToLower(filepath.Ext(entry.Name()))
			if !slices.Contains([]string{".mkv", ".mp4", ".m4a"}, extension) {
				continue
			}
			stem := strings.TrimSuffix(entry.Name(), filepath.Ext(entry.Name()))
			if slices.ContainsFunc(names, func(name string) bool { return publishedNameMatches(stem, name) }) {
				duplicates = append(duplicates, page)
				break
			}
		}
	}
	return duplicates, nil
}

func publishedNameMatches(actual, expected string) bool {
	if strings.EqualFold(actual, expected) {
		return true
	}
	i := strings.LastIndex(actual, " (")
	if i < 0 || !strings.HasSuffix(actual, ")") || !strings.EqualFold(actual[:i], expected) {
		return false
	}
	number, err := strconv.Atoi(actual[i+2 : len(actual)-1])
	return err == nil && number >= 2
}
