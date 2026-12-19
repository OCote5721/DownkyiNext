package download

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const (
	fixtureImage = "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png"
	fixtureSub   = "https://i0.hdslb.com/bfs/wbi/9392db7c331e4d0b50ce9d8c48d5b168.png"
)

func TestDanmakuCanvasPreservesLegacyResolution(t *testing.T) {
	custom, automatic := true, false
	for _, test := range []struct {
		name       string
		configured *bool
		resolution string
	}{
		{"legacy", nil, "PlayResX: 1280\nPlayResY: 720"},
		{"custom", &custom, "PlayResX: 1280\nPlayResY: 720"},
		{"automatic", &automatic, "PlayResX: 1920\nPlayResY: 1080"},
	} {
		t.Run(test.name, func(t *testing.T) {
			style := DefaultDanmakuStyle()
			style.Width, style.Height = 1280, 720
			style.CustomResolution = test.configured
			result := renderCaptions([]caption{{Start: 0, End: 1, Text: "Test", Mode: 1}}, "ass", true, style)
			if !bytes.Contains(result, []byte(test.resolution)) {
				t.Fatalf("missing %q in %s", test.resolution, result)
			}
		})
	}
}

func TestInputAndWBI(t *testing.T) {
	for _, test := range []struct {
		input, key, id string
		page           int
	}{
		{"分享 https://m.bilibili.com/video/BV17x411w7KC?p=2。", "bvid", "BV17x411w7KC", 2},
		{"分享：www.bilibili.com/video/bv17x411w7KC。", "bvid", "BV17x411w7KC", 0},
		{"AV170001", "aid", "170001", 0},
	} {
		input, err := parseInput(test.input)
		if err != nil || input.query.Get(test.key) != test.id || input.page != test.page {
			t.Errorf("parseInput(%q) = %#v, %v", test.input, input, err)
		}
	}
	for _, input := range []string{
		"https://bilibili.com.example/video/BV17x411w7KC", "https://b23.tv@outside.invalid/example", "av0",
	} {
		if _, err := parseInput(input); err == nil {
			t.Errorf("unexpectedly accepted %q", input)
		}
	}
	key, err := wbiKey(fixtureImage, fixtureSub)
	if err != nil {
		t.Fatal(err)
	}
	result := sign(url.Values{"foo": {"114"}, "bar": {"514"}, "baz": {"1919810"}}, key, 1702204169)
	if result.Get("w_rid") != "dec3c784d374f1ef5f7a6ff633c23dde" {
		t.Fatalf("unexpected WBI signing result: %s", result.Get("w_rid"))
	}
}

func TestSharedPublicationCollisions(t *testing.T) {
	fixture, err := os.ReadFile("../../../tests/fixtures/media-publication.json")
	if err != nil {
		t.Fatal(err)
	}
	var data struct {
		MediaContents string
		Scenarios     []struct {
			Name              string
			OccupyingContents *string
			ExpectedSuffix    string
		}
	}
	if err := json.Unmarshal(fixture, &data); err != nil {
		t.Fatal(err)
	}
	for _, scenario := range data.Scenarios {
		if scenario.OccupyingContents == nil {
			continue
		}
		t.Run(scenario.Name, func(t *testing.T) {
			dir := t.TempDir()
			original := filepath.Join(dir, "video.mkv")
			ready := filepath.Join(dir, "ready.mkv")
			for path, contents := range map[string]string{original: *scenario.OccupyingContents, ready: data.MediaContents} {
				if err := os.WriteFile(path, []byte(contents), 0o600); err != nil {
					t.Fatal(err)
				}
			}
			state, err := preparePublication(dir, "video", ".mkv", 5, Result{})
			if err != nil {
				t.Fatal(err)
			}
			published, err := state.deliverAll(t.Context(), dir, dir)
			result := published.Path
			if err != nil || filepath.Base(result) != "video"+scenario.ExpectedSuffix+".mkv" {
				t.Fatalf("publish() = %q, %v", result, err)
			}
			for path, want := range map[string]string{original: *scenario.OccupyingContents, result: data.MediaContents} {
				if actual, err := os.ReadFile(path); err != nil || string(actual) != want {
					t.Fatalf("contents of %q = %q, %v; want %q", path, actual, err, want)
				}
			}
		})
	}
}

type fixtureTransport func(*http.Request) (*http.Response, error)

func (f fixtureTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	return f(request)
}

func fixtureResponse(code int, body []byte) *http.Response {
	return &http.Response{
		StatusCode: code, Header: make(http.Header),
		Body: io.NopCloser(bytes.NewReader(body)), ContentLength: int64(len(body)),
	}
}

func TestDownloadDASH(t *testing.T) {
	for _, program := range []string{"ffmpeg", "ffprobe"} {
		if _, err := exec.LookPath(program); err != nil {
			t.Skipf("%s is required for this integration test", program)
		}
	}
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	defer cancel()
	inputs := t.TempDir()
	create := func(name, source, codecFlag, codec string) []byte {
		t.Helper()
		path := filepath.Join(inputs, name)
		cmd := exec.CommandContext(ctx, "ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", source, "-t", "0.25", codecFlag, codec, path)
		if log, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("generate %s: %v\n%s", name, err, log)
		}
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	video := create("video.mp4", "color=size=32x32:rate=24", "-c:v", "mpeg4")
	audio := create("audio.m4a", "sine=frequency=440:sample_rate=44100", "-c:a", "aac")
	service := New()
	service.api.Transport = fixtureTransport(func(req *http.Request) (*http.Response, error) {
		switch req.URL.Path {
		case "/example":
			response := fixtureResponse(http.StatusFound, nil)
			response.Header.Set("Location", "https://www.bilibili.com/video/BV17x411w7KC?p=2")
			return response, nil
		case "/x/web-interface/nav":
			response := fmt.Sprintf(`{"code":-101,"data":{"wbi_img":{"img_url":%q,"sub_url":%q}}}`, fixtureImage, fixtureSub)
			return fixtureResponse(http.StatusOK, []byte(response)), nil
		case "/x/web-interface/wbi/view":
			if req.URL.Query().Get("bvid") != "BV17x411w7KC" || req.URL.Query().Get("w_rid") == "" {
				return nil, fmt.Errorf("missing video query or signature")
			}
			return fixtureResponse(http.StatusOK, []byte(`{"code":0,"data":{"bvid":"BV17x411w7KC","title":"示例视频","tname":"动画","pubdate":1700000000,"owner":{"mid":42,"name":"示例 UP 主","face":"//example.com/avatar.png"},"stat":{"view":150,"danmaku":0},"pages":[{"cid":101,"page":1},{"cid":102,"page":2,"part":"继续"}]}}`)), nil
		case "/x/player/wbi/v2":
			if req.URL.Query().Get("cid") != "102" {
				return nil, fmt.Errorf("subtitle request for wrong episode")
			}
			return fixtureResponse(http.StatusOK, []byte(`{"code":0,"data":{"subtitle":{"subtitles":[{"lan":"zh-CN","subtitle_url":"https://media.invalid/caption"}]}}}`)), nil
		case "/x/player/wbi/playurl":
			if req.URL.Query().Get("cid") != "102" || req.URL.Query().Get("w_rid") == "" {
				return nil, fmt.Errorf("missing selected part or signature")
			}
			return fixtureResponse(http.StatusOK, []byte(`{"code":0,"data":{"timelength":250,"dash":{"video":[{"id":80,"codecid":7,"baseUrl":"https://media.invalid/unexpected"},{"id":64,"codecid":7,"bandwidth":320000,"baseUrl":"https://media.invalid/partial","backup_url":["https://media.invalid/video"]}],"audio":[{"id":30280,"bandwidth":128000,"base_url":"https://media.invalid/audio"}]}}}`)), nil
		}
		return nil, fmt.Errorf("unexpected API path %q", req.URL.Path)
	})
	service.media.Transport = fixtureTransport(func(req *http.Request) (*http.Response, error) {
		if req.Header.Get("Referer") != referer {
			return nil, fmt.Errorf("missing media referer")
		}
		switch req.URL.Path {
		case "/partial":
			partial := fixtureResponse(http.StatusOK, video[:10])
			partial.ContentLength = int64(len(video))
			return partial, nil
		case "/video":
			return fixtureResponse(http.StatusOK, video), nil
		case "/audio":
			return fixtureResponse(http.StatusOK, audio), nil
		case "/caption":
			return fixtureResponse(http.StatusOK, []byte(`{"body":[{"from":0.02,"to":0.22,"content":"第二集字幕"}]}`)), nil
		}
		return nil, fmt.Errorf("unexpected media path %q", req.URL.Path)
	})
	target := t.TempDir()
	preview, err := service.Preview(ctx, "https://b23.tv/example")
	if err != nil || preview.SelectedPage != 2 || preview.Category != "动画" || preview.Published != 1700000000 ||
		preview.Owner == nil || preview.Owner.UID != 42 || preview.Owner.Avatar != "https://example.com/avatar.png" ||
		preview.Stats == nil || preview.Stats.Danmaku == nil || *preview.Stats.Danmaku != 0 {
		t.Fatalf("unexpected preview metadata: %+v, %v", preview, err)
	}
	var last Progress
	var details *PlaybackDetails
	request := Request{Input: "https://b23.tv/example", Directory: target}
	// Use the same tiny in-memory fixtures to check the direct download path.
	for _, item := range []struct{ content, ext, tracks string }{{"both", ".mp4", "video,audio"}, {"audio", ".m4a", "audio"}} {
		direct := request
		direct.Container, direct.Content = "mp4", item.content
		var early, measured int64
		res, err := service.Download(ctx, direct, func(p Progress) {
			if p.Stage == "resolving" && p.Estimated {
				early = p.Total
			}
			if p.Stage == "downloading" && !p.Estimated && p.Total > 0 {
				measured = p.Total
			}
		})
		if err != nil {
			t.Fatal(err)
		}
		wantEarly, wantMeasured := int64(4000), int64(len(audio))
		if item.content == "both" {
			wantEarly += 10000
			wantMeasured += int64(len(video))
		}
		if early != wantEarly || measured != wantMeasured {
			t.Fatalf("%s: initial estimate %d, measured %d, want %d and %d", item.content, early, measured, wantEarly, wantMeasured)
		}
		tracks, err := exec.CommandContext(ctx, "ffprobe", "-v", "error", "-show_entries", "stream=codec_type", "-of", "csv=p=0", res.Path).CombinedOutput()
		if err != nil || filepath.Ext(res.Path) != item.ext || strings.Join(strings.Fields(string(tracks)), ",") != item.tracks {
			t.Fatalf("output %s tracks %q: %v", res.Path, tracks, err)
		}
	}
	for _, container := range []string{"mkv", "mp4"} {
		t.Run("subtitle-"+container, func(t *testing.T) {
			req := request
			req.Directory, req.Container = t.TempDir(), container
			req.Attachments = AttachmentOptions{Subtitle: "srt", EmbedSubtitle: true}
			res, err := service.Download(ctx, req, nil)
			if err != nil {
				t.Fatal(err)
			}
			source := res.Path
			if container == "mp4" {
				if len(res.Attachments) != 1 || !strings.HasSuffix(res.Attachments[0], ".zh-CN.srt") {
					t.Fatalf("expected one external subtitle, got %v", res.Attachments)
				}
				tracks, err := exec.CommandContext(ctx, "ffprobe", "-v", "error", "-select_streams", "s", "-show_entries", "stream=index", "-of", "csv=p=0", res.Path).CombinedOutput()
				if err != nil || len(bytes.TrimSpace(tracks)) != 0 {
					t.Fatalf("expected MP4 without embedded subtitles: %v, %s", err, tracks)
				}
				source = res.Attachments[0]
			} else if len(res.Attachments) != 0 {
				t.Fatalf("embedded subtitle also published separately: %v", res.Attachments)
			}
			text, err := exec.CommandContext(ctx, "ffmpeg", "-nostdin", "-v", "error", "-i", source, "-map", "0:s:0", "-f", "srt", "-").CombinedOutput()
			if err != nil || !bytes.Contains(text, []byte("第二集字幕")) {
				t.Fatalf("read %s subtitle: %v, %s", container, err, text)
			}
		})
	}
	work := t.TempDir()
	request.FFmpegPath = filepath.Join(work, "missing-ffmpeg")
	if _, err := service.Run(ctx, request, work, nil); err == nil || !strings.Contains(err.Error(), "找不到 FFmpeg") {
		t.Fatalf("missing encoder: %v", err)
	}
	// Resume with a new service, no network and a different output directory.
	offline := New()
	blocked := fixtureTransport(func(req *http.Request) (*http.Response, error) {
		return nil, fmt.Errorf("unexpected network request: %s", req.URL.Path)
	})
	offline.api.Transport, offline.media.Transport = blocked, blocked
	target = t.TempDir()
	request.Directory, request.FFmpegPath = target, ""
	result, err := offline.Run(ctx, request, work, func(progress Progress) {
		if progress.Playback != nil {
			details = progress.Playback
		}
		last = progress
	})
	if err != nil {
		t.Fatal(err)
	}
	if last.Stage != "publishing" || last.Bytes != int64(len(video)+len(audio)) {
		t.Fatalf("unexpected final progress: %+v", last)
	}
	if result.Quality != 64 || result.Codec != 7 || result.AudioQuality != 30280 || filepath.Base(result.Path) != "[BV17x411w7KC] 示例视频 - P2 继续.mkv" {
		t.Fatalf("unexpected result: %+v", result)
	}
	if details == nil || details.Quality != result.Quality || details.Codec != result.Codec || details.AudioQuality != result.AudioQuality {
		t.Fatalf("missing selected media details in progress: %+v", details)
	}
	streams, err := exec.CommandContext(ctx, "ffprobe", "-v", "error", "-show_entries", "stream=codec_type", "-of", "csv=p=0", result.Path).CombinedOutput()
	if err != nil || strings.Join(strings.Fields(string(streams)), ",") != "video,audio" {
		t.Fatalf("unexpected MKV streams: %s, %v", streams, err)
	}
	entries, err := os.ReadDir(target)
	if err != nil || len(entries) != 1 {
		t.Fatalf("expected only published file, found %v, %v", entries, err)
	}
}

func TestPlaybackOptionsRecommendAnAvailableCombination(t *testing.T) {
	var data playback
	err := json.Unmarshal([]byte(`{"dash":{"video":[{"id":80,"codecid":12,"baseUrl":"https://media.invalid/high"},{"id":64,"codecid":7,"baseUrl":"https://media.invalid/low"}],"audio":[{"id":30280,"baseUrl":"https://media.invalid/audio"}],"dolby":{"audio":[{"baseUrl":"https://media.invalid/dolby"}]},"flac":{"audio":{"baseUrl":"https://media.invalid/flac"}}}}`), &data)
	if err != nil {
		t.Fatal(err)
	}
	data.MaxQuality = 80
	for _, audio := range []int{30280, 30250, 30251} {
		options, err := data.options(Choice{Quality: 80, Codec: 12, Audio: audio})
		want := Choice{Quality: 80, Codec: 12, Audio: audio, Exact: true}
		if err != nil || options.Progressive || len(options.Choices) != 6 || options.Recommended != want {
			t.Fatalf("unexpected DASH options for audio %d: %+v, %v", audio, options, err)
		}
	}
	options, err := data.options(Choice{Quality: 16, Codec: 7, Audio: 30280})
	if err != nil || options.Recommended.Quality != 64 {
		t.Fatalf("unexpected fallback option: %+v, %v", options, err)
	}
	data = playback{}
	err = json.Unmarshal([]byte(`{"quality":64,"durl":[{"url":"https://media.invalid/segment"}]}`), &data)
	if err != nil {
		t.Fatal(err)
	}
	options, err = data.options(Choice{Quality: 80, Codec: 12, Audio: 30280})
	if err != nil || !options.Progressive || len(options.Choices) != 1 || options.Recommended.Quality != 64 {
		t.Fatalf("unexpected progressive option: %+v, %v", options, err)
	}
}
