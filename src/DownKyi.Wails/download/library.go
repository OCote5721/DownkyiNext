package download

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"strconv"
)

type Folder struct {
	ID    int64  `json:"id"`
	Title string `json:"title"`
}

type LibraryEntry struct {
	Title string `json:"title"`
	Input string `json:"input"`
}

type LibraryCursor struct {
	Page     int    `json:"page"`
	Max      int64  `json:"max"`
	ViewedAt int64  `json:"view_at"`
	Business string `json:"business"`
}

type LibraryPage struct {
	Entries []LibraryEntry `json:"entries"`
	Next    *LibraryCursor `json:"next"`
}

type libraryItem struct {
	Title   string `json:"title"`
	AID     int64  `json:"aid"`
	ID      int64  `json:"id"`
	Type    int    `json:"type"`
	BVID    string `json:"bvid"`
	BVIDAlt string `json:"bv_id"`
	Link    string `json:"link"`
	URI     string `json:"uri"`
	Season  int64  `json:"season_id"`
	History struct {
		Episode  int64  `json:"epid"`
		BVID     string `json:"bvid"`
		OID      int64  `json:"oid"`
		Business string `json:"business"`
	} `json:"history"`
}

func (s *Service) Folders(ctx context.Context) ([]Folder, error) {
	account, err := s.Account(ctx)
	if err != nil {
		return nil, err
	}
	if !account.LoggedIn {
		return nil, errors.New("请先扫码登录")
	}
	seen := make(map[int64]bool)
	var folders []Folder
	for _, kind := range []string{"created", "collected"} {
		for page := 1; page <= 100; page++ {
			data, err := apiValue[struct {
				List []Folder `json:"list"`
				More *bool    `json:"has_more"`
			}](ctx, s, "/x/v3/fav/folder/"+kind+"/list", url.Values{"up_mid": {strconv.FormatInt(account.UID, 10)}, "pn": {strconv.Itoa(page)}, "ps": {"20"}}, 0)
			if err != nil {
				return nil, err
			}
			for _, folder := range data.List {
				if folder.ID > 0 && !seen[folder.ID] {
					folders = append(folders, folder)
					seen[folder.ID] = true
				}
			}
			if len(data.List) < 20 || data.More != nil && !*data.More {
				break
			}
		}
	}
	return folders, nil
}

func (s *Service) Library(ctx context.Context, section string, id int64, cursor LibraryCursor) (LibraryPage, error) {
	page := max(1, cursor.Page)
	query := url.Values{"pn": {strconv.Itoa(page)}, "ps": {"20"}}
	var endpoint string
	var auth access
	switch section {
	case "favorites":
		if id <= 0 {
			return LibraryPage{}, errors.New("请选择收藏夹")
		}
		endpoint = "/x/v3/fav/resource/list"
		query.Set("media_id", strconv.FormatInt(id, 10))
		query.Set("platform", "web")
	case "anime", "series":
		account, err := s.Account(ctx)
		if err != nil {
			return LibraryPage{}, err
		}
		if !account.LoggedIn {
			return LibraryPage{}, errors.New("请先扫码登录")
		}
		endpoint = "/x/space/bangumi/follow/list"
		query.Set("vmid", strconv.FormatInt(account.UID, 10))
		query.Set("type", "1")
		if section == "series" {
			query.Set("type", "2")
		}
	case "later":
		endpoint = "/x/v2/history/toview"
		query = nil
	case "history":
		endpoint = "/x/web-interface/history/cursor"
		query.Del("pn")
		if cursor.ViewedAt > 0 {
			query.Set("max", strconv.FormatInt(cursor.Max, 10))
			query.Set("view_at", strconv.FormatInt(cursor.ViewedAt, 10))
			query.Set("business", cursor.Business)
		}
	case "uploads":
		if id <= 0 {
			return LibraryPage{}, errors.New("请输入 UP 主 UID")
		}
		endpoint = "/x/space/wbi/arc/search"
		nav, err := s.navigation(ctx)
		if err != nil {
			return LibraryPage{}, err
		}
		auth, err = nav.access()
		if err != nil {
			return LibraryPage{}, err
		}
		query.Set("mid", strconv.FormatInt(id, 10))
		query.Set("order", "pubdate")

	default:
		return LibraryPage{}, errors.New("未知的账号列表")
	}
	if section == "uploads" {
		data, err := signedValue[struct {
			List struct {
				Items []libraryItem `json:"vlist"`
			} `json:"list"`
			Page struct {
				Count int `json:"count"`
			} `json:"page"`
		}](ctx, s, endpoint, query, &auth)
		if err != nil {
			return LibraryPage{}, err
		}
		return libraryPage(data.List.Items, nextPage(page, page*20 < data.Page.Count), false), nil
	}
	data, err := apiValue[struct {
		List   []libraryItem `json:"list"`
		Media  []libraryItem `json:"medias"`
		More   bool          `json:"has_more"`
		Total  int           `json:"total"`
		Cursor LibraryCursor `json:"cursor"`
	}](ctx, s, endpoint, query, 0)
	if err != nil {
		return LibraryPage{}, err
	}
	switch section {
	case "favorites":
		return libraryPage(data.Media, nextPage(page, data.More), false), nil
	case "anime", "series":
		return libraryPage(data.List, nextPage(page, page*20 < data.Total), false), nil
	case "history":
		var next *LibraryCursor
		if len(data.List) != 0 && data.Cursor.ViewedAt > 0 && data.Cursor != cursor {
			next = &data.Cursor
		}
		return libraryPage(data.List, next, true), nil
	default:
		return libraryPage(data.List, nil, false), nil
	}
}

func nextPage(page int, more bool) *LibraryCursor {
	if more {
		return &LibraryCursor{Page: page + 1}
	}
	return nil
}

func libraryPage(items []libraryItem, next *LibraryCursor, history bool) LibraryPage {
	result := LibraryPage{Entries: []LibraryEntry{}, Next: next}
	for _, row := range items {
		var candidates []string
		if history {
			candidates = append(candidates, row.URI)
			if row.History.Episode > 0 {
				candidates = append(candidates, fmt.Sprintf("ep%d", row.History.Episode))
			}
			candidates = append(candidates, row.History.BVID)
			if row.History.Business == "archive" && row.History.OID > 0 {
				candidates = append(candidates, fmt.Sprintf("av%d", row.History.OID))
			}
		} else {
			if row.Season > 0 {
				candidates = append(candidates, fmt.Sprintf("ss%d", row.Season))
			}
			candidates = append(candidates, row.BVID, row.BVIDAlt, row.Link)
			if row.AID > 0 {
				candidates = append(candidates, fmt.Sprintf("av%d", row.AID))
			} else if row.Type == 2 && row.ID > 0 {
				candidates = append(candidates, fmt.Sprintf("av%d", row.ID))
			}
		}
		for _, candidate := range candidates {
			if _, err := parseInput(candidate); err == nil {
				result.Entries = append(result.Entries, LibraryEntry{row.Title, candidate})
				break
			}
		}
	}
	return result
}
