package download

import (
	"errors"
	"net/url"
	"regexp"
	"strconv"
	"strings"
)

var (
	sharedLink = regexp.MustCompile(`(?i)(?:^|[^a-z0-9_@./+\-])((?:https?://|(?:(?:[a-z0-9-]+\.)*bilibili\.com|b23\.tv)/)[^\s<>"“”\])）】，。！？；、]+)`)
	bvID       = regexp.MustCompile(`^(?i:BV)[A-Za-z0-9]{10}$`)
	avID       = regexp.MustCompile(`(?i)^av([0-9]+)$`)
	seasonID   = regexp.MustCompile(`(?i)^(ss|ep|md)([0-9]+)$`)
)

type videoInput struct {
	query url.Values
	page  int
	kind  string
	short *url.URL
}

func parseInput(text string) (videoInput, error) {
	text = strings.TrimSpace(text)
	if input, valid := parseID(text, 0); valid {
		return input, nil
	}
	for _, match := range sharedLink.FindAllStringSubmatch(text, -1) {
		link := strings.TrimRight(match[1], ".,;!?}")
		if !strings.Contains(link, "://") {
			link = "https://" + link
		}
		u, err := url.Parse(link)
		if err != nil || u.User != nil || u.Port() != "" {
			continue
		}
		if strings.EqualFold(u.Hostname(), "b23.tv") && strings.Trim(u.Path, "/") != "" {
			u.Scheme = "https"
			return videoInput{short: u}, nil
		}
		if !biliHost(u.Hostname()) {
			continue
		}
		path := strings.TrimSuffix(u.Path, "/")
		var id string
		var kind string
		for _, prefix := range []string{"/video/", "/bangumi/play/", "/bangumi/media/", "/cheese/play/"} {
			if value, ok := strings.CutPrefix(path, prefix); ok {
				id = value
				if prefix == "/cheese/play/" {
					kind = "course"
				}
				break
			}
		}
		if id == "" {
			continue
		}
		page, _ := strconv.Atoi(u.Query().Get("p"))
		if input, valid := parseID(id, max(0, page)); valid {
			if kind == "course" && input.kind == "season" {
				input.kind = kind
			}
			return input, nil
		}
	}
	return videoInput{}, errors.New("请输入 B 站视频、番剧、课程链接或受支持的编号")
}

func parseID(id string, page int) (videoInput, bool) {
	if bvID.MatchString(id) {
		return videoInput{query: url.Values{"bvid": {"BV" + id[2:]}}, page: page}, true
	}
	if match := avID.FindStringSubmatch(id); match != nil {
		if aid, err := strconv.ParseInt(match[1], 10, 64); err == nil && aid > 0 {
			return videoInput{query: url.Values{"aid": {strconv.FormatInt(aid, 10)}}, page: page}, true
		}
	}
	if match := seasonID.FindStringSubmatch(id); match != nil {
		value, err := strconv.ParseInt(match[2], 10, 64)
		if err == nil && value > 0 {
			key := map[string]string{"ss": "season_id", "ep": "ep_id", "md": "media_id"}[strings.ToLower(match[1])]
			return videoInput{kind: "season", query: url.Values{key: {strconv.FormatInt(value, 10)}}}, true
		}
	}
	return videoInput{}, false
}

func biliHost(host string) bool {
	host = strings.ToLower(host)
	return host == "bilibili.com" || strings.HasSuffix(host, ".bilibili.com")
}

func Recognizes(text string) bool {
	if len(text) > 8192 {
		return false
	}
	_, err := parseInput(text)
	return err == nil
}

// SourceKind uses the canonical source stored with each queue entry.
func SourceKind(source string) string {
	input, err := parseInput(source)
	if err != nil {
		return ""
	}
	if input.kind == "" {
		return "video"
	}
	return input.kind
}
