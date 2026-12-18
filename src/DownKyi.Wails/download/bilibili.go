package download

import (
	"context"
	"crypto/md5" // Required by Bilibili's WBI protocol.
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"strconv"
	"strings"
	"time"
)

const (
	apiBase          = "https://api.bilibili.com"
	referer          = "https://www.bilibili.com/"
	DefaultUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/108.0.0.0 Safari/537.36"
)

var wbiOrder = [...]int{46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
	27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13}

type Part struct {
	CID      int64  `json:"cid"`
	Page     int    `json:"page"`
	Title    string `json:"part"`
	Duration int    `json:"duration"`
	Episode  int64  `json:"episode"`
	AID      int64  `json:"aid"`
	BVID     string `json:"bvid"`
}

type Video struct {
	Kind         string      `json:"kind"`
	Reference    string      `json:"reference"`
	BVID         string      `json:"bvid"`
	AID          int64       `json:"aid"`
	Title        string      `json:"title"`
	Cover        string      `json:"pic"`
	Summary      string      `json:"desc"`
	Category     string      `json:"tname,omitempty"`
	Published    int64       `json:"pubdate,omitempty"`
	Owner        *VideoOwner `json:"owner,omitempty"`
	Stats        *VideoStats `json:"stat,omitempty"`
	Parts        []Part      `json:"pages"`
	SelectedPage int         `json:"selectedPage"`
}

type VideoOwner struct {
	UID    int64  `json:"mid"`
	Name   string `json:"name"`
	Avatar string `json:"face"`
}

type VideoStats struct {
	Views     *int64 `json:"view,omitempty"`
	Danmaku   *int64 `json:"danmaku,omitempty"`
	Replies   *int64 `json:"reply,omitempty"`
	Likes     *int64 `json:"like,omitempty"`
	Coins     *int64 `json:"coin,omitempty"`
	Favorites *int64 `json:"favorite,omitempty"`
	Shares    *int64 `json:"share,omitempty"`
}

func (v Video) Source() string {
	if v.Reference != "" {
		return v.Reference
	}
	if bvID.MatchString(v.BVID) {
		return v.BVID
	}
	return "av" + strconv.FormatInt(v.AID, 10)
}

type navigation struct {
	generation uint64
	fetched    time.Time
	LoggedIn   bool   `json:"isLogin"`
	UID        int64  `json:"mid"`
	Name       string `json:"uname"`
	VIP        int    `json:"vipStatus"`
	Keys       struct {
		Image string `json:"img_url"`
		Sub   string `json:"sub_url"`
	} `json:"wbi_img"`
}

type access struct {
	generation uint64
	fetched    time.Time
	key        string
	maxQuality int
}

func (n navigation) access() (access, error) {
	key, err := wbiKey(n.Keys.Image, n.Keys.Sub)
	cap := 64
	if n.LoggedIn {
		cap = 80
	}
	if n.LoggedIn && n.VIP == 1 {
		cap = 127
	}
	return access{key: key, maxQuality: cap, generation: n.generation, fetched: n.fetched}, err
}

type track struct {
	Quality   int      `json:"id"`
	Codec     int      `json:"codecid"`
	Bandwidth int      `json:"bandwidth"`
	Base      string   `json:"baseUrl"`
	BaseSnake string   `json:"base_url"`
	Backup    []string `json:"backupUrl"`
	BackupAlt []string `json:"backup_url"`
}

type playback struct {
	TimeLength int64     `json:"timelength"`
	MaxQuality int       `json:"-"`
	VideoInfo  *playback `json:"video_info"`
	Quality    int       `json:"quality"`
	DASH       struct {
		Duration float64 `json:"duration"`
		Video    []track `json:"video"`
		Audio    []track `json:"audio"`
		Dolby    struct {
			Audio []track `json:"audio"`
		} `json:"dolby"`
		FLAC struct {
			Audio *track `json:"audio"`
		} `json:"flac"`
	} `json:"dash"`
	Segments []struct {
		Size      int64    `json:"size"`
		Order     int      `json:"order"`
		URL       string   `json:"url"`
		Backup    []string `json:"backup_url"`
		BackupAlt []string `json:"backupUrl"`
	} `json:"durl"`
}

func (s *Service) Preview(ctx context.Context, input string) (Video, error) {
	video, _, err := s.resolve(ctx, input)
	return video, err
}

func (s *Service) resolve(ctx context.Context, text string) (Video, access, error) {
	input, err := parseInput(text)
	if err != nil {
		return Video{}, access{}, err
	}
	if input.short != nil {
		input, err = s.expand(ctx, input.short)
		if err != nil {
			return Video{}, access{}, err
		}
	}
	nav, err := s.navigation(ctx)
	if err != nil {
		return Video{}, access{}, err
	}
	auth, err := nav.access()
	if err != nil {
		return Video{}, access{}, err
	}
	if input.kind != "" {
		video, err := s.season(ctx, input)
		return video, auth, err
	}
	video, err := signedValue[Video](ctx, s, "/x/web-interface/wbi/view", input.query, &auth)
	if err != nil {
		return Video{}, access{}, err
	}
	if !bvID.MatchString(video.BVID) && video.AID <= 0 {
		return Video{}, access{}, errors.New("B 站未返回有效的视频编号")
	}
	if strings.TrimSpace(video.Title) == "" {
		video.Title = "未命名视频"
	}
	if urls := mediaURLs([]string{video.Cover}); len(urls) > 0 {
		video.Cover = urls[0]
	} else {
		video.Cover = ""
	}
	if video.Owner != nil {
		if urls := mediaURLs([]string{video.Owner.Avatar}); len(urls) > 0 {
			video.Owner.Avatar = urls[0]
		} else {
			video.Owner.Avatar = ""
		}
	}
	video.SelectedPage = 0
	valid := video.Parts[:0]
	for _, part := range video.Parts {
		if part.CID > 0 && part.Page > 0 {
			valid = append(valid, part)
			if input.page == part.Page {
				video.SelectedPage = part.Page
			}
		}
	}
	if len(valid) == 0 {
		return Video{}, access{}, errors.New("该视频没有可选分集")
	}
	video.Parts = valid
	if video.SelectedPage == 0 && input.page > 0 {
		return Video{}, access{}, errors.New("链接指定的分集不存在，请检查分集编号")
	}
	if video.SelectedPage == 0 {
		video.SelectedPage = valid[0].Page
	}
	return video, auth, nil
}

func (s *Service) expand(ctx context.Context, u *url.URL) (videoInput, error) {
	for range 8 {
		response, err := get(ctx, s.api, u.String())
		if err != nil {
			return videoInput{}, err
		}
		response.Body.Close()
		if response.StatusCode < 300 || response.StatusCode >= 400 {
			break
		}
		next, err := response.Location()
		if err != nil || next.Scheme != "https" || next.User != nil || next.Port() != "" {
			break
		}
		if biliHost(next.Hostname()) {
			return parseInput(next.String())
		}
		if !strings.EqualFold(next.Hostname(), "b23.tv") {
			break
		}
		u = next
	}
	return videoInput{}, errors.New("短链未跳转到 B 站视频，请输入完整链接")
}

func (s *Service) playback(ctx context.Context, video Video, part Part, auth access) (playback, error) {
	query := url.Values{
		"cid": {strconv.FormatInt(part.CID, 10)}, "qn": {strconv.Itoa(auth.maxQuality)}, "fourk": {"1"},
		"fnver": {"0"}, "fnval": {"4048"},
	}
	bvid, aid := video.BVID, video.AID
	if part.Episode > 0 {
		bvid, aid = part.BVID, part.AID
	}
	if bvID.MatchString(bvid) {
		query.Set("bvid", bvid)
	} else if aid > 0 {
		query.Set("aid", strconv.FormatInt(aid, 10))
	}
	var data playback
	var err error
	endpoint := "/x/player/wbi/playurl"
	if part.Episode > 0 {
		query.Set("ep_id", strconv.FormatInt(part.Episode, 10))
		endpoint = "/pgc/player/web/playurl"
		if video.Kind == "course" {
			endpoint = "/pugv/player/web/playurl"
		}
		data, err = apiValue[playback](ctx, s, endpoint, query, 0)
	} else {
		query.Set("from_client", "BROWSER")
		data, err = signedValue[playback](ctx, s, endpoint, query, &auth)
	}
	if data.VideoInfo != nil {
		data = *data.VideoInfo
	}
	data.MaxQuality = auth.maxQuality
	return data, err
}

type signatureError string

func (e signatureError) Error() string { return string(e) }

// Only replace the cache entry that actually failed. Concurrent requests use
// navigation's shared in-flight lookup and never retry under another account.
func signedValue[T any](ctx context.Context, s *Service, endpoint string, query url.Values, auth *access) (T, error) {
	var empty T
	for attempt := 0; ; attempt++ {
		s.navMu.Lock()
		current := auth.generation == s.navGeneration
		cached := s.navValue
		s.navMu.Unlock()
		if current && cached.fetched.After(auth.fetched) {
			updated, err := cached.access()
			if err != nil {
				return empty, err
			}
			*auth = updated
		}
		if !current {
			return empty, errors.New("账号或网络设置已变化，请重新解析")
		}
		if query.Has("qn") {
			query.Set("qn", strconv.Itoa(auth.maxQuality))
		}
		data, err := apiValue[T](ctx, s, endpoint, sign(query, auth.key, time.Now().Unix()), 0)
		s.navMu.Lock()
		current = auth.generation == s.navGeneration
		var sig signatureError
		retry := current && attempt == 0 && errors.As(err, &sig)
		if retry && s.navValue.fetched == auth.fetched {
			s.navExpires = time.Time{}
		}
		s.navMu.Unlock()
		if !current && err == nil {
			return empty, errors.New("账号或网络设置已变化，请重新解析")
		}
		if !retry {
			return data, err
		}
		nav, err := s.navigation(ctx)
		if err != nil {
			return empty, err
		}
		if nav.generation != auth.generation {
			return empty, errors.New("账号或网络设置已变化，请重新解析")
		}
		*auth, err = nav.access()
		if err != nil {
			return empty, err
		}
	}
}

var errLoginRequired = errors.New("请重新扫码登录 B 站账号")

func apiValue[T any](ctx context.Context, s *Service, endpoint string, query url.Values, extraCode int) (T, error) {
	s.navMu.Lock()
	generation := s.navGeneration
	s.navMu.Unlock()
	data, err := apiValueAt[T](ctx, s.api, apiBase, endpoint, query, extraCode)
	if errors.Is(err, errLoginRequired) {
		s.expireAccount(generation)
	}
	return data, err
}

func apiValueAt[T any](ctx context.Context, client *http.Client, base, endpoint string, query url.Values, extraCode int) (T, error) {
	var value T
	address := base + endpoint
	if len(query) > 0 {
		address += "?" + quoteQuery(query)
	}
	response, err := get(ctx, client, address)
	if err != nil {
		return value, fmt.Errorf("请求 B 站 %s: %w", endpoint, err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return value, fmt.Errorf("B 站 %s 返回 HTTP %d", endpoint, response.StatusCode)
	}
	var envelope struct {
		Code    *int            `json:"code"`
		Message string          `json:"message"`
		Data    json.RawMessage `json:"data"`
		Result  json.RawMessage `json:"result"`
	}
	if err := json.NewDecoder(io.LimitReader(response.Body, 4<<20)).Decode(&envelope); err != nil {
		return value, fmt.Errorf("读取 B 站 %s 的响应: %w", endpoint, err)
	}
	if envelope.Code == nil {
		return value, errors.New("B 站响应缺少状态码")
	}
	if *envelope.Code != 0 && *envelope.Code != extraCode {
		if *envelope.Code == -101 {
			return value, errLoginRequired
		}
		message := strings.ToLower(envelope.Message)
		for _, word := range []string{"wbi", "w_rid", "wts", "签名"} {
			if strings.Contains(message, word) {
				return value, signatureError(fmt.Sprintf("B 站返回 %d · %s", *envelope.Code, envelope.Message))
			}
		}
		return value, fmt.Errorf("B 站返回 %d · %s", *envelope.Code, envelope.Message)
	}
	if len(envelope.Data) == 0 || string(envelope.Data) == "null" {
		envelope.Data = envelope.Result
	}
	if len(envelope.Data) == 0 || string(envelope.Data) == "null" {
		if *envelope.Code == -101 {
			return value, errLoginRequired
		}
		return value, errors.New("B 站响应缺少数据")
	}
	if err := json.Unmarshal(envelope.Data, &value); err != nil {
		return value, fmt.Errorf("读取 B 站 %s 的数据: %w", endpoint, err)
	}
	return value, nil
}

func get(ctx context.Context, client *http.Client, address string) (*http.Response, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("User-Agent", DefaultUserAgent)
	request.Header.Set("Referer", referer)
	return client.Do(request)
}

func wbiKey(image, sub string) (string, error) {
	source := ""
	for _, raw := range []string{image, sub} {
		u, err := url.Parse(raw)
		if err != nil {
			return "", errors.New("B 站 WBI 签名地址无效")
		}
		name := path.Base(u.Path)
		key := strings.TrimSuffix(name, path.Ext(name))
		if len(key) != 32 || strings.ContainsFunc(key, func(r rune) bool {
			return !(r >= '0' && r <= '9' || r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z')
		}) {
			return "", errors.New("B 站未返回有效的 WBI 签名参数")
		}
		source += key
	}
	var key [len(wbiOrder)]byte
	for i, j := range wbiOrder {
		key[i] = source[j]
	}
	return string(key[:]), nil
}

func sign(query url.Values, key string, seconds int64) url.Values {
	signed := make(url.Values, len(query)+2)
	for name, values := range query {
		for _, value := range values {
			signed.Add(name, strings.Map(func(r rune) rune {
				if strings.ContainsRune("!'()*", r) {
					return -1
				}
				return r
			}, value))
		}
	}
	signed.Set("wts", strconv.FormatInt(seconds, 10))
	digest := md5.Sum([]byte(quoteQuery(signed) + key))
	signed.Set("w_rid", hex.EncodeToString(digest[:]))
	return signed
}

func quoteQuery(query url.Values) string {
	return strings.ReplaceAll(query.Encode(), "+", "%20")
}
