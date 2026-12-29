package download

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

type AttachmentOptions struct {
	Cover         bool         `json:"cover"`
	Subtitle      string       `json:"subtitle"`
	Danmaku       string       `json:"danmaku"`
	EmbedSubtitle bool         `json:"embedSubtitle"`
	EmbedDanmaku  bool         `json:"embedDanmaku"`
	Style         DanmakuStyle `json:"style"`
}

type DanmakuStyle struct {
	Configured       bool   `json:"configured"`
	Top              bool   `json:"top"`
	Bottom           bool   `json:"bottom"`
	Scrolling        bool   `json:"scrolling"`
	CustomResolution *bool  `json:"customResolution,omitempty"`
	Width            int    `json:"width"`
	Height           int    `json:"height"`
	Font             string `json:"font"`
	FontSize         int    `json:"fontSize"`
	Rows             int    `json:"rows"`
	AvoidOverlap     bool   `json:"avoidOverlap"`
}

func DefaultDanmakuStyle() DanmakuStyle {
	return DanmakuStyle{Configured: true, Top: true, Bottom: true, Scrolling: true, Width: 1920, Height: 1080, Font: "sans-serif", FontSize: 36, AvoidOverlap: true}
}

func (s DanmakuStyle) visible(mode uint64) bool {
	if mode == 4 {
		return s.Bottom
	}
	if mode == 5 {
		return s.Top
	}
	return (mode == 1 || mode == 2 || mode == 3 || mode == 6) && s.Scrolling
}

type attachment struct {
	Path      string
	Suffix    string
	Extension string
	Language  string
	Embed     bool
}

type caption struct {
	Start float64 `json:"from"`
	End   float64 `json:"to"`
	Text  string  `json:"content"`
	Mode  uint64
	Color uint64
}

func (s *Service) attachments(ctx context.Context, work string, v Video, part Part, auth access, options AttachmentOptions, canEmbed bool) ([]attachment, error) {
	var attachments []attachment
	var cached []attachment
	index := filepath.Join(work, "attachments.json")
	if readJSON(index, &cached) == nil {
		if !slices.ContainsFunc(cached, func(item attachment) bool { _, err := os.Stat(item.Path); return err != nil }) {
			return cached, nil
		}
	}
	put := func(data []byte, suffix, extension, lang string, embed bool) error {
		if len(data) == 0 {
			return nil
		}
		path := filepath.Join(work, fmt.Sprintf("attachment-%d%s", len(attachments), extension))
		if err := os.WriteFile(path, data, 0o600); err != nil {
			return err
		}
		attachments = append(attachments, attachment{path, suffix, extension, lang, embed})
		return nil
	}
	if options.Cover && v.Cover != "" {
		body, contentType, err := s.attachmentData(ctx, v.Cover, "cover")
		if err != nil {
			return nil, fmt.Errorf("下载封面: %w", err)
		}
		extension := ".jpg"
		if strings.Contains(contentType, "png") {
			extension = ".png"
		} else if strings.Contains(contentType, "webp") {
			extension = ".webp"
		}
		if err := put(body, ".封面", extension, "", false); err != nil {
			return nil, err
		}
	}
	if validTextFormat(options.Subtitle) {
		query := url.Values{"cid": {strconv.FormatInt(part.CID, 10)}}
		aid, bvid := v.AID, v.BVID
		if part.Episode > 0 {
			aid, bvid = part.AID, part.BVID
		}
		if aid > 0 {
			query.Set("avid", strconv.FormatInt(aid, 10))
		}
		if bvid != "" {
			query.Set("bvid", bvid)
		}
		metadata, err := signedValue[struct {
			Subtitle struct {
				Tracks []struct {
					Language string `json:"lan"`
					URL      string `json:"subtitle_url"`
				} `json:"subtitles"`
			} `json:"subtitle"`
		}](ctx, s, "/x/player/wbi/v2", query, &auth)
		if err != nil {
			return nil, fmt.Errorf("解析字幕: %w", err)
		}
		languages := make(map[string]int)
		for _, track := range metadata.Subtitle.Tracks {
			sources := mediaURLs([]string{track.URL})
			if len(sources) == 0 {
				continue
			}
			body, _, err := s.attachmentData(ctx, sources[0], "subtitle")
			if err != nil {
				return nil, fmt.Errorf("下载 %s 字幕: %w", track.Language, err)
			}
			var document struct {
				Lines []caption `json:"body"`
			}
			if err := json.Unmarshal(body, &document); err != nil {
				return nil, err
			}
			lang := filenameText(track.Language, "字幕", 32)
			languages[lang]++
			suffix := "." + lang
			if languages[lang] > 1 {
				suffix += fmt.Sprintf("-%d", languages[lang])
			}
			if err := put(renderCaptions(document.Lines, options.Subtitle, false, DanmakuStyle{}), suffix, "."+options.Subtitle, lang, canEmbed && options.EmbedSubtitle); err != nil {
				return nil, err
			}
		}
	}
	if validTextFormat(options.Danmaku) {
		comments, err := s.danmaku(ctx, v, part)
		if err != nil {
			return nil, fmt.Errorf("下载弹幕: %w", err)
		}
		if err := put(renderCaptions(comments, options.Danmaku, true, options.Style), ".弹幕", "."+options.Danmaku, "", canEmbed && options.EmbedDanmaku); err != nil {
			return nil, err
		}
	}
	return attachments, writeJSON(index, attachments)
}

func validTextFormat(format string) bool { return format == "ass" || format == "srt" }

func (s *Service) attachmentData(ctx context.Context, address, source string) ([]byte, string, error) {
	client := s.media
	if source == "danmaku" {
		client = s.api
	}
	response, err := get(ctx, client, address)
	if err != nil {
		return nil, "", connectionFailure(source, "无法连接附件服务器", err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, "", transferHTTPFailure(source, response.StatusCode, fmt.Sprintf("HTTP %d", response.StatusCode))
	}
	const maximum = 20 << 20
	data, err := io.ReadAll(io.LimitReader(response.Body, maximum+1))
	if len(data) > maximum {
		return nil, "", errors.New("附件超过大小限制")
	}
	return data, response.Header.Get("Content-Type"), err
}

func (s *Service) danmaku(ctx context.Context, v Video, part Part) ([]caption, error) {
	var comments []caption
	aid := v.AID
	if part.AID > 0 {
		aid = part.AID
	}
	for index := 1; index <= (min(max(part.Duration, 1), 86400)+359)/360; index++ {
		query := url.Values{"oid": {strconv.FormatInt(part.CID, 10)}, "pid": {strconv.FormatInt(aid, 10)}, "type": {"1"}, "segment_index": {strconv.Itoa(index)}}
		data, _, err := s.attachmentData(ctx, apiBase+"/x/v2/dm/web/seg.so?"+query.Encode(), "danmaku")
		if err != nil {
			return nil, err
		}
		if err := protobuf(data, func(field uint64, value uint64, raw []byte) error {
			if field != 1 || raw == nil {
				return nil
			}
			line := caption{Color: 0xffffff}
			if err := protobuf(raw, func(field, value uint64, text []byte) error {
				switch field {
				case 2:
					line.Start = float64(value) / 1000
				case 3:
					line.Mode = value
				case 5:
					line.Color = value
				case 7:
					line.Text = string(text)
				}
				return nil
			}); err != nil {
				return err
			}
			line.End = line.Start + 5
			if line.Text != "" {
				comments = append(comments, line)
			}
			return nil
		}); err != nil {
			return nil, err
		}
	}
	slices.SortStableFunc(comments, func(a, b caption) int {
		if a.Start < b.Start {
			return -1
		}
		if a.Start > b.Start {
			return 1
		}
		return 0
	})
	return comments, nil
}

func protobuf(data []byte, visit func(uint64, uint64, []byte) error) error {
	for len(data) != 0 {
		key, size := binary.Uvarint(data)
		if size <= 0 || key>>3 == 0 {
			return errors.New("弹幕数据格式错误")
		}
		data = data[size:]
		var value uint64
		var field []byte
		switch key & 7 {
		case 0:
			value, size = binary.Uvarint(data)
			if size <= 0 {
				return errors.New("弹幕数字格式错误")
			}
		case 2:
			length, n := binary.Uvarint(data)
			if n <= 0 || length > uint64(len(data)-n) {
				return errors.New("弹幕长度无效")
			}
			field, size = data[n:n+int(length)], n+int(length)
		case 1:
			size = 8
		case 5:
			size = 4
		default:
			return errors.New("弹幕字段类型无效")
		}
		if size > len(data) {
			return errors.New("弹幕数据不完整")
		}
		if err := visit(key>>3, value, field); err != nil {
			return err
		}
		data = data[size:]
	}
	return nil
}

func renderCaptions(lines []caption, format string, danmaku bool, style DanmakuStyle) []byte {
	if len(lines) == 0 {
		return nil
	}
	if !danmaku || !style.Configured {
		style = DefaultDanmakuStyle()
	}
	if style.CustomResolution != nil && !*style.CustomResolution {
		defaults := DefaultDanmakuStyle()
		style.Width, style.Height = defaults.Width, defaults.Height
	}
	style.Width, style.Height = min(max(style.Width, 320), 7680), min(max(style.Height, 180), 4320)
	style.FontSize = min(max(style.FontSize, 12), 120)
	style.Font = strings.NewReplacer(",", " ", "\r", " ", "\n", " ").Replace(style.Font)
	if strings.TrimSpace(style.Font) == "" {
		style.Font = "sans-serif"
	}
	spacing := style.FontSize + 7
	rows := min(max((style.Height/2)/spacing, 1), 80)
	if style.Rows > 0 {
		rows = min(style.Rows, rows)
	}
	lanes := map[uint64][]float64{1: make([]float64, rows), 4: make([]float64, rows), 5: make([]float64, rows)}
	var result strings.Builder
	if format == "ass" {
		fmt.Fprintf(&result, "[Script Info]\nScriptType: v4.00+\nPlayResX: %d\nPlayResY: %d\n[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\nStyle: Default,%s,%d,&H00FFFFFF,&H00000000,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,2,30,30,40,1\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n", style.Width, style.Height, style.Font, style.FontSize)
	}
	count := 0
	for _, line := range lines {
		if line.Text == "" || line.End <= line.Start || line.Start < 0 || line.Start > 86400 || (danmaku && !style.visible(line.Mode)) {
			continue
		}
		count++
		if format == "srt" {
			fmt.Fprintf(&result, "%d\n%s --> %s\n%s\n\n", count, captionTime(line.Start, false), captionTime(line.End, false), line.Text)
			continue
		}
		text := strings.NewReplacer("\\", "＼", "{", "｛", "}", "｝", "\r", "", "\n", `\N`).Replace(line.Text)
		if danmaku {
			mode := line.Mode
			if mode != 4 && mode != 5 {
				mode = 1
			}
			row := count % rows
			if style.AvoidOverlap {
				row = slices.IndexFunc(lanes[mode], func(next float64) bool { return next <= line.Start })
				if row < 0 {
					continue
				}
				lanes[mode][row] = line.End
				if mode == 1 {
					lanes[mode][row] = line.Start + min(2, (line.End-line.Start)/2)
				}
			}
			y := spacing * (row + 1)
			endX := -min(style.Width*2, max(250, len([]rune(line.Text))*style.FontSize))
			placement := fmt.Sprintf(`\an7\move(%d,%d,%d,%d)`, style.Width, y, endX, y)
			if line.Mode == 6 {
				placement = fmt.Sprintf(`\an7\move(%d,%d,%d,%d)`, endX, y, style.Width, y)
			}
			if mode == 4 {
				placement = fmt.Sprintf(`\an2\pos(%d,%d)`, style.Width/2, style.Height-y)
			} else if mode == 5 {
				placement = fmt.Sprintf(`\an8\pos(%d,%d)`, style.Width/2, y)
			}
			color := (line.Color&255)<<16 | line.Color&0xff00 | (line.Color>>16)&255
			text = fmt.Sprintf(`{%s\c&H%06X&}%s`, placement, color, text)
		}
		fmt.Fprintf(&result, "Dialogue: 0,%s,%s,Default,,0,0,0,,%s\n", captionTime(line.Start, true), captionTime(line.End, true), text)
	}
	if count == 0 {
		return nil
	}
	return []byte(result.String())
}

func captionTime(seconds float64, ass bool) string {
	millis := int64(math.Round(seconds * 1000))
	if ass {
		return fmt.Sprintf("%d:%02d:%02d.%02d", millis/3600000, millis/60000%60, millis/1000%60, millis/10%100)
	}
	return fmt.Sprintf("%02d:%02d:%02d,%03d", millis/3600000, millis/60000%60, millis/1000%60, millis%1000)
}
