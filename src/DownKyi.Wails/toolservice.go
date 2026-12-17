package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"downkyinext.local/app/download"
	"downkyinext.local/app/internal/mediatool"
)

type ToolRequest struct {
	Action     string `json:"action"`
	First      string `json:"first"`
	Second     string `json:"second"`
	Target     string `json:"target"`
	FFmpegPath string `json:"ffmpegPath"`
	Track      int    `json:"track"`
	X          int    `json:"x"`
	Y          int    `json:"y"`
	Width      int    `json:"width"`
	Height     int    `json:"height"`
}

func (*DesktopService) ConvertID(input string) (string, error) { return download.ConvertID(input) }
func (*DesktopService) FindSenders(ctx context.Context, input string) ([]uint64, error) {
	return download.FindSenders(ctx, input)
}

func (s *DesktopService) ChooseMedia() (string, error) {
	return s.app.Dialog.OpenFile().AttachToWindow(s.window).SetTitle("选择媒体文件").PromptForSingleSelection()
}

func (s *DesktopService) ChooseToolTarget(action, source string) (string, error) {
	extension := toolExtension(action)
	if extension == "" {
		return "", errors.New("未知的媒体操作")
	}
	name := strings.TrimSuffix(filepath.Base(source), filepath.Ext(source))
	return s.app.Dialog.SaveFile().AttachToWindow(s.window).
		SetDirectory(filepath.Dir(source)).SetFilename(name + "-" + action + extension).PromptForSingleSelection()
}

func toolExtension(action string) string {
	switch action {
	case "audio":
		return ".m4a"
	case "video", "mux", "delogo":
		return ".mkv"
	case "srt":
		return ".srt"
	case "ass":
		return ".ass"
	default:
		return ""
	}
}

func (*DesktopService) ProcessMedia(ctx context.Context, request ToolRequest) error {
	if !regularFile(request.First) || !filepath.IsAbs(request.Target) {
		return errors.New("请选择源文件和输出位置")
	}
	if toolExtension(request.Action) == "" || !strings.EqualFold(filepath.Ext(request.Target), toolExtension(request.Action)) {
		return errors.New("输出扩展名与操作不匹配")
	}
	if _, err := os.Lstat(request.Target); err == nil {
		return errors.New("输出文件已存在，请选择其他名称")
	}
	program, err := download.FFmpeg(request.FFmpegPath)
	if err != nil {
		return err
	}
	if request.Track < 0 {
		return errors.New("字幕轨编号无效")
	}
	args := []string{"-nostdin", "-loglevel", "error", "-n", "-protocol_whitelist", "file", "-i", request.First}
	switch request.Action {
	case "audio":
		args = append(args, "-map", "0:a:0", "-c:a", "aac")
	case "video":
		args = append(args, "-map", "0:v:0", "-c:v", "copy")
	case "mux":
		if !regularFile(request.Second) {
			return errors.New("请选择要合并的音频文件")
		}
		args = append(args, "-protocol_whitelist", "file", "-i", request.Second, "-map", "0:v:0", "-map", "1:a:0", "-c", "copy")
	case "srt", "ass":
		args = append(args, "-map", fmt.Sprintf("0:s:%d", request.Track))
	case "delogo":
		if request.X < 0 || request.Y < 0 || request.Width <= 0 || request.Height <= 0 {
			return errors.New("请输入有效的淡化区域")
		}
		args = append(args, "-vf", fmt.Sprintf("delogo=x=%d:y=%d:w=%d:h=%d", request.X, request.Y, request.Width, request.Height), "-c:a", "copy")
	}
	temporary, err := os.MkdirTemp(filepath.Dir(request.Target), ".downkyi-tool-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(temporary)
	result := filepath.Join(temporary, filepath.Base(request.Target))
	output, err := mediatool.CommandContext(ctx, program, append(args, result)...).CombinedOutput()
	if err != nil {
		return fmt.Errorf("FFmpeg 处理失败：%s", strings.TrimSpace(string(output)))
	}
	return download.MoveOutput(result, request.Target)
}

func regularFile(path string) bool {
	if !filepath.IsAbs(path) {
		return false
	}
	info, err := os.Stat(path)
	return err == nil && info.Mode().IsRegular()
}

type SubtitleTrack struct {
	Number   int    `json:"number"`
	Codec    string `json:"codec"`
	Language string `json:"language"`
	Title    string `json:"title"`
}

func (*DesktopService) SubtitleTracks(ctx context.Context, input, ffmpegPath string) ([]SubtitleTrack, error) {
	if !regularFile(input) {
		return nil, errors.New("请选择媒体文件")
	}
	name := "ffprobe"
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	var candidate string
	if ffmpeg, err := download.FFmpeg(ffmpegPath); err == nil {
		candidate, _ = exec.LookPath(filepath.Join(filepath.Dir(ffmpeg), name))
	}
	if candidate == "" {
		candidate, _ = exec.LookPath(name)
	}
	if candidate == "" {
		return nil, errors.New("找不到 FFprobe")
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
		tracks = append(tracks, SubtitleTrack{Number: index, Codec: stream.Codec, Language: stream.Tags.Language, Title: stream.Tags.Title})
	}
	return tracks, nil
}
