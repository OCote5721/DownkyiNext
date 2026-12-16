package download

import (
	"context"
	"errors"
	"net/url"
	"strconv"
	"strings"
)

type episode struct {
	ID        int64  `json:"id"`
	CID       int64  `json:"cid"`
	AID       int64  `json:"aid"`
	BVID      string `json:"bvid"`
	Title     string `json:"title"`
	LongTitle string `json:"long_title"`
	Duration  int    `json:"duration"`
}

type seasonDetails struct {
	ID       int64     `json:"season_id"`
	Title    string    `json:"title"`
	Cover    string    `json:"cover"`
	Summary  string    `json:"evaluate"`
	Subtitle string    `json:"subtitle"`
	Episodes []episode `json:"episodes"`
	Sections []struct {
		Episodes []episode `json:"episodes"`
	} `json:"section"`
}

func (s *Service) season(ctx context.Context, input videoInput) (Video, error) {
	query := input.query
	if query.Has("media_id") {
		data, err := apiValue[struct {
			Media struct {
				ID int64 `json:"season_id"`
			} `json:"media"`
		}](ctx, s, "/pgc/review/user", query, 0)
		if err != nil {
			return Video{}, err
		}
		if data.Media.ID <= 0 {
			return Video{}, errors.New("B 站未返回番剧编号")
		}
		query = url.Values{"season_id": {strconv.FormatInt(data.Media.ID, 10)}}
	}
	endpoint := "/pgc/view/web/season"
	if input.kind == "course" {
		endpoint = "/pugv/view/web/season"
	}
	data, err := apiValue[seasonDetails](ctx, s, endpoint, query, 0)
	if err != nil {
		return Video{}, err
	}
	video := Video{Kind: input.kind, Title: data.Title, Summary: data.Summary, SelectedPage: 0}
	video.Reference = "ss" + strconv.FormatInt(data.ID, 10)
	if input.kind == "course" {
		video.Reference = referer + "cheese/play/" + video.Reference
	}
	if video.Summary == "" {
		video.Summary = data.Subtitle
	}
	if covers := mediaURLs([]string{data.Cover}); len(covers) > 0 {
		video.Cover = covers[0]
	}
	if video.Title == "" {
		video.Title = "未命名剧集"
	}
	episodes := data.Episodes
	for _, section := range data.Sections {
		episodes = append(episodes, section.Episodes...)
	}
	seen := make(map[int64]bool)
	for _, item := range episodes {
		if item.ID <= 0 || item.CID <= 0 || seen[item.ID] {
			continue
		}
		seen[item.ID] = true
		part := Part{CID: item.CID, AID: item.AID, BVID: item.BVID, Episode: item.ID, Page: len(video.Parts) + 1, Title: item.Title, Duration: item.Duration}
		if item.LongTitle != "" {
			part.Title = strings.Trim(item.Title+" · "+item.LongTitle, " ·")
		}
		if input.kind != "course" {
			part.Duration /= 1000
		}
		if query.Get("ep_id") == strconv.FormatInt(item.ID, 10) {
			video.SelectedPage = part.Page
		}
		video.Parts = append(video.Parts, part)
	}
	if len(video.Parts) == 0 {
		return Video{}, errors.New("该剧集没有可选分集")
	}
	if video.SelectedPage == 0 {
		if query.Has("ep_id") {
			return Video{}, errors.New("指定剧集不可用，请检查链接或账号权限")
		}
		video.SelectedPage = 1
	}
	return video, nil
}
