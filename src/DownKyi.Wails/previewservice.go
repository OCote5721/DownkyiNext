package main

import (
	"context"
	"fmt"
	"strings"
	"time"

	"downkyinext.local/app/download"
)

type PreviewService struct {
	record    func(string, error)
	downloads *download.Service
}

// Parse resolves an ordinary video and keeps the local demo available for UI development.
func (s *PreviewService) Parse(ctx context.Context, input string) (download.Video, error) {
	if strings.TrimSpace(input) == "demo" {
		return download.Video{
			Title: "示例视频", SelectedPage: 1, Category: "示例",
			Summary: "用于浏览解析结果和播放流选项的本地示例。",
			Owner:   &download.VideoOwner{Name: "示例 UP 主"},
			Parts: []download.Part{
				{CID: 1, Page: 1, Title: "示例分集 · 分离音视频", Duration: 1447},
				{CID: 2, Page: 2, Title: "示例分集 · 直连视频", Duration: 924},
			},
		}, nil
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	result, err := s.downloads.Preview(ctx, input)
	if s.record != nil {
		s.record("preview", err)
	}
	return result, err
}

func (s *PreviewService) Playback(ctx context.Context, input string, page int, preferred download.Choice, cid int64) (download.PlaybackOptions, error) {
	if strings.TrimSpace(input) == "demo" {
		switch page {
		case 1:
			choices := []download.Choice{
				{Quality: 80, Codec: 7, Audio: 30280, Exact: true},
				{Quality: 80, Codec: 12, Audio: 30280, Exact: true},
				{Quality: 80, Codec: 7, Audio: 30232, Exact: true},
				{Quality: 80, Codec: 12, Audio: 30232, Exact: true},
				{Quality: 64, Codec: 7, Audio: 30280, Exact: true},
			}
			return download.PlaybackOptions{Choices: choices, Recommended: choices[0]}, nil
		case 2:
			choice := download.Choice{Quality: 64, Exact: true}
			return download.PlaybackOptions{Choices: []download.Choice{choice}, Recommended: choice, Progressive: true}, nil
		default:
			return download.PlaybackOptions{}, fmt.Errorf("示例视频没有第 %d 个分集", page)
		}
	}
	ctx, cancel := context.WithTimeout(ctx, 35*time.Second)
	defer cancel()
	result, err := s.downloads.PlaybackOptions(ctx, input, page, preferred, cid)
	if s.record != nil {
		s.record("playback", err)
	}
	return result, err
}
