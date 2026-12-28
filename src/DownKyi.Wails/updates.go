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
	"runtime"
	"strconv"
	"strings"
	"time"
)

const releasesPage = "https://github.com/OCote5721/DownkyiNext/releases"
const releasesAPI = "https://api.github.com/repos/OCote5721/DownkyiNext/releases?per_page=100"

// Set with -ldflags only on isolated update-test builds. Never change the
// embedded version or the comparison rules in the normal application.
var updatePreviewTag string

type UpdatePackage struct {
	Name   string `json:"name"`
	Digest string `json:"digest"`
	Size   int64  `json:"size"`
}

type UpdateInfo struct {
	Installable bool            `json:"installable"`
	Packages    []UpdatePackage `json:"packages"`
	Preview     bool            `json:"preview"`
	Tag         string          `json:"tag"`
}

type githubRelease struct {
	Assets     []UpdatePackage `json:"assets"`
	Tag        string          `json:"tag_name"`
	Draft      bool            `json:"draft"`
	Prerelease bool            `json:"prerelease"`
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
	preview := current.Channel == "DEV" && updatePreviewTag != ""
	if preview {
		current.Version, current.Build = "0.0.0", 0
	}
	best, ok := parseRelease(current.Version)
	if !ok {
		return UpdateInfo{}, errors.New("当前版本号格式无效")
	}
	best.build = current.Build
	if current.Channel == "DEV" || current.Channel == "BETA" {
		best.channel = betaChannel
	}
	result := UpdateInfo{Preview: preview}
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
		if preview && release.Tag != updatePreviewTag {
			continue
		}
		if v.newer(best) {
			result.Packages = matchPackages(release.Tag, release.Assets, runtime.GOOS, runtime.GOARCH)
			best = v
			result.Tag = release.Tag
		}
	}
	if preview && result.Tag == "" {
		return UpdateInfo{}, errors.New("未找到指定的测试版本")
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
	result, err := availableRelease(current, releases)
	if err == nil && result.Tag != "" {
		assets := publishedAssets(ctx, client, current, result.Tag)
		result.Packages = matchPackages(result.Tag, assets, runtime.GOOS, runtime.GOARCH)
	}
	return result, err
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
// Cache trusted package metadata so the frontend cannot supply a URL or digest.
func (s *DesktopService) CheckUpdates(ctx context.Context) (UpdateInfo, error) {
	ctx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	client := &http.Client{
		Timeout:       10 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	result, err := checkReleases(ctx, client, currentBuild)
	if err == nil {
		s.updates.mu.Lock()
		result.Installable = currentBuild.Channel != "DEV" && !result.Preview && len(result.Packages) > 0 && supportsInstall()
		s.updates.info = result
		s.updates.mu.Unlock()
	}
	s.jobs.RecordOperation("updates", err)
	return result, err
}

const maxUpdateBytes = 512 << 20

var assetDigest = regexp.MustCompile("^sha256:[a-f0-9]{64}$")

func matchPackages(tag string, assets []UpdatePackage, platform, arch string) []UpdatePackage {
	if !releaseTag.MatchString(tag) {
		return nil
	}
	if platform == "darwin" {
		platform = "macos"
	} else if platform != "windows" {
		return nil
	}
	if arch != "amd64" && arch != "arm64" {
		return nil
	}
	version := strings.TrimPrefix(tag, "v")
	pattern := "^DownKyiNext-" + regexp.QuoteMeta(version)
	// Build 50 was published under a tag without a build suffix.
	if !strings.Contains(version, "-build") {
		pattern += "(?:-build[1-9][0-9]{0,8})?"
	}
	pattern += "-" + platform + "-" + arch
	if platform == "windows" && arch == "amd64" {
		pattern += "(?:-full)?"
	}
	validName := regexp.MustCompile(pattern + "[.]zip$")
	var result []UpdatePackage
	for _, a := range assets {
		if validName.MatchString(a.Name) && assetDigest.MatchString(a.Digest) && a.Size >= 0 && a.Size <= maxUpdateBytes {
			result = append(result, a)
		}
	}
	return result
}

// GitHub's rate-limited API fallback exposes the filename and digest together
// on one clipboard button. If the markup changes, offer the release page only.
var digestButton = regexp.MustCompile(`<clipboard-copy\s[^>]*aria-label="Copy to clipboard digest for ([a-zA-Z0-9.-]+\.zip)"[^>]*\svalue="(sha256:[a-f0-9]{64})"`)

func publishedAssets(ctx context.Context, client *http.Client, current BuildInfo, tag string) []UpdatePackage {
	resp, err := releaseRequest(ctx, client, current, releasesPage+"/expanded_assets/"+tag, "text/html")
	if err != nil {
		return nil
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 2<<20))
	if err != nil {
		return nil
	}
	var assets []UpdatePackage
	for _, m := range digestButton.FindAllSubmatch(data, -1) {
		assets = append(assets, UpdatePackage{Name: string(m[1]), Digest: string(m[2])})
	}
	return assets
}
