package main

import (
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"time"
)

const releasesPage = "https://github.com/OCote5721/DownkyiNext/releases"
const releasesAPI = "https://api.github.com/repos/OCote5721/DownkyiNext/releases?per_page=100"

type UpdateInfo struct {
	Tag string `json:"tag"`
}

type githubRelease struct {
	Tag        string `json:"tag_name"`
	Draft      bool   `json:"draft"`
	Prerelease bool   `json:"prerelease"`
}

type releaseVersion struct {
	major, minor, patch, channel, build int
}

const (
	betaChannel = iota
	stableChannel
)

var releaseTag = regexp.MustCompile(`^v?([0-9]{1,9})\.([0-9]{1,9})\.([0-9]{1,9})(-beta)?(?:-build([1-9][0-9]{0,8}))?$`)

func parseRelease(tag string) (releaseVersion, bool) {
	parts := releaseTag.FindStringSubmatch(tag)
	if parts == nil {
		return releaseVersion{}, false
	}
	number := func(i int) int { n, _ := strconv.Atoi(parts[i]); return n }
	v := releaseVersion{number(1), number(2), number(3), stableChannel, number(5)}
	if parts[4] != "" {
		v.channel = betaChannel
	}
	return v, true
}

func (v releaseVersion) newer(other releaseVersion) bool {
	return cmp.Or(cmp.Compare(v.major, other.major), cmp.Compare(v.minor, other.minor),
		cmp.Compare(v.patch, other.patch), cmp.Compare(v.channel, other.channel), cmp.Compare(v.build, other.build)) > 0
}

func availableRelease(current BuildInfo, releases []githubRelease) (UpdateInfo, error) {
	best, ok := parseRelease(current.Version)
	if !ok {
		return UpdateInfo{}, errors.New("当前版本号格式无效")
	}
	best.build = current.Build
	if current.Channel == "DEV" || current.Channel == "BETA" {
		best.channel = betaChannel
	}
	var result UpdateInfo
	valid := len(releases) == 0
	for _, release := range releases {
		v, ok := parseRelease(release.Tag)
		if !ok || release.Draft || release.Prerelease && v.channel != betaChannel {
			continue
		}
		valid = true
		if current.Channel == "RELEASE" && v.channel == betaChannel {
			continue
		}
		if v.newer(best) {
			best = v
			result.Tag = release.Tag
		}
	}
	if !valid {
		return UpdateInfo{}, errors.New("未能识别发布版本，请前往 GitHub 查看")
	}
	return result, nil
}

func releaseRequest(ctx context.Context, client *http.Client, current BuildInfo, url, accept string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", accept)
	req.Header.Set("User-Agent", "DownKyiNext/"+current.Version)
	resp, err := client.Do(req)
	if err != nil {
		return nil, errors.New("无法连接 GitHub，请检查网络后重试")
	}
	return resp, nil
}

// GitHub's Atom feed also lists plain Git tags. Use only published asset
// sections from the repository's releases page, and validate tags as usual.
// Stable clients require the explicit prerelease flag from the REST API.
var releaseAssets = regexp.MustCompile(`<include-fragment\s[^>]*\bsrc="` + regexp.QuoteMeta(releasesPage) + `/expanded_assets/([a-zA-Z0-9.-]+)"`)

func publishedReleases(ctx context.Context, client *http.Client, current BuildInfo) (UpdateInfo, error) {
	resp, err := releaseRequest(ctx, client, current, releasesPage, "text/html")
	if err != nil {
		return UpdateInfo{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return UpdateInfo{}, errRateLimited
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return UpdateInfo{}, errRateLimited
	}
	var releases []githubRelease
	for _, match := range releaseAssets.FindAllSubmatch(data, -1) {
		releases = append(releases, githubRelease{Tag: string(match[1])})
	}
	if len(releases) == 0 {
		return UpdateInfo{}, errRateLimited
	}
	return availableRelease(current, releases)
}

var errRateLimited = errors.New("GitHub 暂时限制了请求，请稍后再试")

func checkReleases(ctx context.Context, client *http.Client, current BuildInfo) (UpdateInfo, error) {
	resp, err := releaseRequest(ctx, client, current, releasesAPI, "application/vnd.github+json")
	if err != nil {
		return UpdateInfo{}, err
	}
	if resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode == http.StatusForbidden && resp.Header.Get("X-RateLimit-Remaining") == "0" {
		resp.Body.Close()
		if current.Channel == "RELEASE" {
			return UpdateInfo{}, errRateLimited
		}
		return publishedReleases(ctx, client, current)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return UpdateInfo{}, fmt.Errorf("检查更新失败（HTTP %d）", resp.StatusCode)
	}
	var releases []githubRelease
	data, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil || json.Unmarshal(data, &releases) != nil || releases == nil {
		return UpdateInfo{}, errors.New("无法读取 GitHub 发布信息，请稍后重试")
	}
	return availableRelease(current, releases)
}

// CheckUpdates uses a dedicated client, without Bilibili cookies or headers.
// Only a validated tag crosses the bridge. The app never executes release assets.
func (s *DesktopService) CheckUpdates(ctx context.Context) (UpdateInfo, error) {
	ctx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	client := &http.Client{
		Timeout:       10 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	result, err := checkReleases(ctx, client, currentBuild)
	s.jobs.RecordOperation("updates", err)
	return result, err
}
