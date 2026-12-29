package download

import (
	"context"
	"errors"
	"fmt"
	"io"
	"math"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"

	"downkyinext.local/app/internal/mediatool"
)

type stream struct {
	name      string
	addresses []string
	key       string
}

// Match the native client: 720p60 (74) is excluded for non-VIP accounts.
func (p playback) allowsVideo(quality int) bool {
	return quality > 0 && quality <= p.cap() && (quality != 74 || p.cap() > 80)
}

func (p playback) choices() []Choice {
	var choices []Choice
	audioTracks := p.audioTracks()
	for _, video := range p.DASH.Video {
		if !p.allowsVideo(video.Quality) || len(video.addresses()) == 0 {
			continue
		}
		foundAudio := false
		for _, audio := range audioTracks {
			if audio.Quality <= 0 || len(audio.addresses()) == 0 {
				continue
			}
			foundAudio = true
			choices = appendChoice(choices, Choice{Quality: video.Quality, Codec: video.Codec, Audio: audio.Quality, Exact: true})
		}
		if !foundAudio {
			choices = appendChoice(choices, Choice{Quality: video.Quality, Codec: video.Codec, Exact: true})
		}
	}
	if len(choices) == 0 && len(p.Segments) > 0 && (p.Quality == 0 || p.allowsVideo(p.Quality)) {
		choices = append(choices, Choice{Quality: p.Quality, Exact: true})
	}
	return choices
}

func (p playback) options(preferred Choice) (PlaybackOptions, error) {
	choices := p.choices()
	if len(choices) == 0 {
		return PlaybackOptions{}, p.unavailableVideo()
	}
	preferred.Exact = false
	_, streams, err := p.selectStreams(preferred, "both")
	if err != nil {
		return PlaybackOptions{}, err
	}
	chosen := Choice{Quality: streams.Quality, Codec: streams.Codec, Audio: streams.AudioQuality, Exact: true}
	if !slices.Contains(choices, chosen) {
		return PlaybackOptions{}, p.streamFailure("track-unavailable", "无法匹配可用的播放流，请重新解析分集")
	}
	return PlaybackOptions{Choices: choices, Recommended: chosen, Progressive: streams.Progressive}, nil
}

func (p playback) audioTracks() []track {
	tracks := slices.Clone(p.DASH.Audio)
	for _, audio := range p.DASH.Dolby.Audio {
		audio.Quality = 30250
		tracks = append(tracks, audio)
	}
	if p.DASH.FLAC.Audio != nil {
		audio := *p.DASH.FLAC.Audio
		audio.Quality = 30251
		tracks = append(tracks, audio)
	}
	return tracks
}

func audioRank(quality int) int {
	switch quality {
	case 30250:
		return 30290
	case 30251:
		return 30291
	default:
		return quality
	}
}

func appendChoice(choices []Choice, choice Choice) []Choice {
	if slices.Contains(choices, choice) {
		return choices
	}
	return append(choices, choice)
}

func (p playback) cap() int {
	if p.MaxQuality > 0 {
		return p.MaxQuality
	}
	return 64
}

// Keep provisional transfer sizes separate from the published file size.
type selectedMedia struct {
	Result
	bitrate int64
}

func (p playback) earlyTotal(media selectedMedia, duration int) int64 {
	if media.Progressive {
		var total int64
		for _, segment := range p.Segments {
			if segment.Size <= 0 || segment.Size > math.MaxInt64-total {
				return 0
			}
			total += segment.Size
		}
		return total
	}
	seconds := float64(p.TimeLength) / 1000
	if seconds <= 0 {
		seconds = p.DASH.Duration
	}
	if seconds <= 0 {
		seconds = float64(duration)
	}
	bytes := seconds * float64(media.bitrate) / 8
	if bytes <= 0 || bytes >= math.MaxInt64 {
		return 0
	}
	return int64(bytes)
}

func (p playback) selectStreams(choice Choice, content string) ([]stream, selectedMedia, error) {
	limit := p.cap()
	if choice.Quality > 0 {
		limit = min(limit, choice.Quality)
	}
	if choice.Codec == 0 && !choice.Exact {
		choice.Codec = 7
	}
	audioLimit := choice.Audio
	if audioLimit == 0 && !choice.Exact {
		audioLimit = 30280
	}
	// Preferences are soft ceilings. Never substitute an explicit choice, or
	// raise the account's access limit, when all tracks exceed a preference.
	audioTracks := p.audioTracks()
	if !choice.Exact {
		var lowestVideo, lowestAudio int
		for _, t := range p.DASH.Video {
			if p.allowsVideo(t.Quality) && (lowestVideo == 0 || t.Quality < lowestVideo) && len(t.addresses()) > 0 {
				lowestVideo = t.Quality
			}
		}
		for _, t := range audioTracks {
			if t.Quality > 0 && (lowestAudio == 0 || audioRank(t.Quality) < audioRank(lowestAudio)) && len(t.addresses()) > 0 {
				lowestAudio = t.Quality
			}
		}
		limit = max(limit, lowestVideo)
		if audioRank(audioLimit) < audioRank(lowestAudio) {
			audioLimit = lowestAudio
		}
	}
	var video, audio track
	var videoURLs, audioURLs []string
	for _, candidate := range p.DASH.Video {
		if !p.allowsVideo(candidate.Quality) || candidate.Quality > limit ||
			(choice.Exact && (candidate.Quality != choice.Quality || candidate.Codec != choice.Codec)) ||
			!preferVideo(candidate, video, choice.Codec) {
			continue
		}
		if urls := candidate.addresses(); len(urls) > 0 {
			video, videoURLs = candidate, urls
		}
	}
	for _, candidate := range audioTracks {
		if candidate.Quality <= 0 || audioRank(candidate.Quality) < audioRank(audio.Quality) || audioRank(candidate.Quality) > audioRank(audioLimit) ||
			(choice.Exact && candidate.Quality != choice.Audio) ||
			(candidate.Quality == audio.Quality && candidate.Bandwidth <= audio.Bandwidth) {
			continue
		}
		if urls := candidate.addresses(); len(urls) > 0 {
			audio, audioURLs = candidate, urls
		}
	}
	if len(videoURLs) > 0 || content == "audio" && len(audioURLs) > 0 {
		if content != "video" && len(audioURLs) == 0 && (content == "audio" || choice.Exact && choice.Audio > 0 || !choice.Exact && len(audioTracks) > 0) {
			return nil, selectedMedia{}, p.streamFailure("audio-unavailable", "选定的音频流不可用，请重新解析分集")
		}
		var streams []stream
		result := selectedMedia{}
		if content != "audio" {
			streams = append(streams, stream{name: "video.m4s", addresses: videoURLs})
			result.Quality, result.Codec = video.Quality, video.Codec
			result.bitrate = int64(video.Bandwidth)
		}
		if content != "video" && len(audioURLs) > 0 {
			streams = append(streams, stream{name: "audio.m4s", addresses: audioURLs})
			result.AudioQuality = audio.Quality
			if audio.Bandwidth <= 0 || content != "audio" && result.bitrate <= 0 {
				result.bitrate = 0
			} else {
				result.bitrate += int64(audio.Bandwidth)
			}
		}
		return streams, result, nil
	}
	if len(p.Segments) > 0 && (p.Quality == 0 || p.allowsVideo(p.Quality)) && (!choice.Exact || (p.Quality == choice.Quality && choice.Codec == 0 && choice.Audio == 0)) {
		streams := make([]stream, 0, len(p.Segments))
		positions := make([]int, len(p.Segments))
		for i, seg := range p.Segments {
			n := seg.Order
			if n == 0 {
				n = i + 1
			}
			if n < 1 || n > len(positions) || positions[n-1] != 0 {
				return nil, selectedMedia{}, p.streamFailure("invalid-stream", "直连视频分段编号不完整或重复")
			}
			positions[n-1] = i + 1
		}
		for index, pos := range positions {
			segment := p.Segments[pos-1]
			urls := mediaURLs([]string{segment.URL}, segment.Backup, segment.BackupAlt)
			if len(urls) == 0 {
				return nil, selectedMedia{}, p.streamFailure("invalid-stream", "B 站未返回完整的直连视频流")
			}
			streams = append(streams, stream{name: fmt.Sprintf("segment-%04d.media", index), addresses: urls})
		}
		return streams, selectedMedia{Result: Result{Quality: p.Quality, Progressive: true}}, nil
	}
	return nil, selectedMedia{}, p.unavailableVideo()
}

func preferVideo(candidate, current track, codec int) bool {
	if candidate.Quality != current.Quality {
		return candidate.Quality > current.Quality
	}
	if (candidate.Codec == codec) != (current.Codec == codec) {
		return candidate.Codec == codec
	}
	return candidate.Bandwidth > current.Bandwidth
}

func (t track) addresses() []string {
	return mediaURLs([]string{t.Base, t.BaseSnake}, t.Backup, t.BackupAlt)
}

func mediaURLs(groups ...[]string) []string {
	var urls []string
	for _, group := range groups {
		for _, raw := range group {
			if strings.HasPrefix(raw, "//") {
				raw = "https:" + raw
			}
			u, err := url.Parse(raw)
			if err == nil && u.Hostname() != "" && u.User == nil && (u.Scheme == "http" || u.Scheme == "https") {
				u.Scheme = "https"
				if address := u.String(); !slices.Contains(urls, address) {
					urls = append(urls, address)
				}
			}
		}
	}
	return urls
}

// A retry is per stream. Parallel audio and video share one fresh playback response.
func (s *Service) fetchHTTPStreams(ctx context.Context, work string, streams []stream, refresh func(context.Context) ([]stream, error), progress func(Progress)) (int64, error) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	fresh := sync.OnceValues(func() ([]stream, error) {
		updated, err := refresh(ctx)
		if err != nil {
			return nil, err
		}
		if len(updated) != len(streams) {
			return nil, errors.New("媒体分段已变化，请重新解析分集")
		}
		for i, part := range updated {
			if part.name != streams[i].name || part.key != streams[i].key {
				return nil, errors.New("媒体轨道已变化，请重新解析分集")
			}
		}
		return updated, nil
	})
	errCh := make(chan error, len(streams))
	limit := make(chan struct{}, 2)
	var lock sync.Mutex
	received, lengths := make([]int64, len(streams)), make([]int64, len(streams))
	var lastReport time.Time

	for i, stream := range streams {
		go func() {
			select {
			case limit <- struct{}{}:
				defer func() { <-limit }()
			case <-ctx.Done():
				errCh <- ctx.Err()
				return
			}
			report := func(n, length int64) {
				lock.Lock()
				defer lock.Unlock()
				if received[i] == n && lengths[i] == length {
					return
				}
				resetSpeed := lengths[i] == 0 && n > 0 || n < received[i]
				lengthChanged := lengths[i] != length
				received[i], lengths[i] = n, length
				if progress != nil && (resetSpeed || lengthChanged || n == length || time.Since(lastReport) >= 200*time.Millisecond) {
					var sum, total int64
					known := true
					for k, value := range received {
						sum += value
						total += lengths[k]
						known = known && lengths[k] > 0
					}
					if !known {
						total = 0
					}
					progress(Progress{Stage: "downloading", Bytes: sum, Total: total, ResetSpeed: resetSpeed})
					lastReport = time.Now()
				}
			}
			destination := filepath.Join(work, stream.name)
			err := s.fetchStream(ctx, destination, stream, report)
			if ctx.Err() == nil && needsNewAddress(err) {
				updated, refreshErr := fresh()
				if refreshErr != nil {
					errCh <- refreshErr
					return
				}
				err = s.fetchStream(ctx, destination, updated[i], report)
			} else if ctx.Err() == nil && temporaryTransfer(err) {
				select {
				case <-ctx.Done():
					err = ctx.Err()
				case <-time.After(500 * time.Millisecond):
					err = s.fetchStream(ctx, destination, stream, report)
				}
			}
			errCh <- err
		}()
	}
	var failure error
	for range streams {
		if err := <-errCh; err != nil && failure == nil {
			failure = err
			cancel()
		}
	}
	var total int64
	for _, size := range received {
		total += size
	}
	return total, failure
}

type reportReader struct {
	source io.Reader
	report func(int64)
	bytes  int64
}

func (r *reportReader) Read(p []byte) (int, error) {
	n, err := r.source.Read(p)
	r.bytes += int64(n)
	r.report(r.bytes)
	return n, err
}

func mux(ctx context.Context, ffmpeg, work string, streams []stream, attachments []attachment, ready, format, content string) error {
	args := []string{"-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-abort_on", "empty_output", "-y"}
	inputs := len(streams)
	if len(streams) > 1 && strings.HasPrefix(streams[0].name, "segment-") {
		inputs = 1
		var segmentList strings.Builder
		for _, stream := range streams {
			fmt.Fprintf(&segmentList, "file %s\n", stream.name)
		}
		listPath := filepath.Join(work, "segments.txt")
		if err := os.WriteFile(listPath, []byte(segmentList.String()), 0o600); err != nil {
			return err
		}
		args = append(args, "-protocol_whitelist", "file", "-format_whitelist", "concat,mov,flv", "-f", "concat", "-safe", "1", "-i", listPath)
	} else {
		for _, stream := range streams {
			args = append(args, "-protocol_whitelist", "file", "-format_whitelist", "mov,flv", "-i", filepath.Join(work, stream.name))
		}
	}
	var embedded []attachment
	for _, item := range attachments {
		if item.Embed {
			embedded = append(embedded, item)
			args = append(args, "-protocol_whitelist", "file", "-i", item.Path)
		}
	}
	switch {
	case content == "audio":
		args = append(args, "-map", "0:a:0")
	case content == "video":
		args = append(args, "-map", "0:v:0")
	case len(streams) == 2 && streams[1].name == "audio.m4s":
		args = append(args, "-map", "0:v:0", "-map", "1:a:0")
	default:
		args = append(args, "-map", "0:v:0", "-map", "0:a:0?")
	}
	for index, item := range embedded {
		title := strings.TrimPrefix(item.Suffix, ".")
		args = append(args, "-map", fmt.Sprintf("%d:s:0", inputs+index), fmt.Sprintf("-metadata:s:s:%d", index), "title="+title)
	}
	pending, err := os.CreateTemp(filepath.Dir(ready), ".downkyi-mux-*.pending")
	if err != nil {
		return err
	}
	temp := pending.Name()
	defer os.Remove(temp)
	if err := pending.Close(); err != nil {
		return err
	}
	args = append(args, "-c", "copy", "-f", format, temp)
	command := mediatool.CommandContext(ctx, ffmpeg, args...)
	if runtime.GOOS != "windows" {
		command.Cancel = func() error { return command.Process.Signal(syscall.SIGTERM) }
		command.WaitDelay = 1500 * time.Millisecond
	}
	output, err := command.CombinedOutput()
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err != nil {
		return fmt.Errorf("FFmpeg 混流失败: %w · %s", err, strings.TrimSpace(string(output)))
	}
	file, err := os.OpenFile(temp, os.O_RDWR, 0)
	if err != nil {
		return fmt.Errorf("读取混流成品: %w", err)
	}
	// Reject empty or unrelated output even if the configured command exited successfully.
	var header [8]byte
	_, readErr := io.ReadFull(file, header[:])
	valid := string(header[4:]) == "ftyp"
	if format == "matroska" {
		valid = string(header[:4]) == "\x1a\x45\xdf\xa3"
	}
	if readErr != nil || !valid {
		file.Close()
		return errors.New("FFmpeg 输出为空或封装格式不匹配，已保留源文件")
	}
	if err := errors.Join(file.Sync(), file.Close()); err != nil {
		return err
	}
	return os.Rename(temp, ready)
}
