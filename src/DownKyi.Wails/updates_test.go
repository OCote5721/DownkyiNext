package main

import (
	"context"
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"
)

func TestReleaseSelection(t *testing.T) {
	for _, tc := range []struct {
		name, channel, tag, want string
	}{
		{"deployed legacy tag", "BETA", "0.1.2-beta", "0.1.2-beta"},
		{"same version without build", "BETA", "0.1.1-beta", ""},
		{"same build", "BETA", "v0.1.1-beta-build52", ""},
		{"lower build", "DEV", "v0.1.1-beta-build51", ""},
		{"higher build", "BETA", "0.1.1-beta-build53", "0.1.1-beta-build53"},
		{"stable beats beta", "BETA", "v0.1.1", "v0.1.1"},
		{"stable skips beta", "RELEASE", "v0.2.0-beta-build70", ""},
		{"numeric versions", "DEV", "0.1.10-beta", "0.1.10-beta"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			result, err := availableRelease(BuildInfo{"0.1.1", 52, tc.channel}, []githubRelease{
				{Tag: "0.1.0-beta", Prerelease: true}, {Tag: "v1.2.3", Draft: true}, {Tag: "v1.0.0", Prerelease: true},
				{Tag: "v0.1.5/../../foo"}, {Tag: tc.tag}, {Tag: "v0.0.1"},
			})
			if err != nil || result.Tag != tc.want {
				t.Fatalf("got %q, %v", result.Tag, err)
			}
		})
	}
}

type releaseTransport func(*http.Request) (*http.Response, error)

func (f releaseTransport) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }

func TestUpdateRequest(t *testing.T) {
	for _, tc := range []struct {
		status int
		body   string
		ok     bool
	}{
		{200, `[{"tag_name":"0.1.10-beta","prerelease":true},{"tag_name":"v0.1.2"}]`, true},
		{403, "", false}, {500, "", false}, {200, "null", false}, {200, "[", false}, {0, "", false},
	} {
		client := &http.Client{Transport: releaseTransport(func(req *http.Request) (*http.Response, error) {
			if req.URL.String() != releasesAPI || req.Header.Get("Cookie") != "" || req.Header.Get("Authorization") != "" {
				t.Fatal("unexpected request")
			}
			if tc.status == 0 {
				return nil, errors.New("private proxy detail")
			}
			return &http.Response{StatusCode: tc.status, Body: io.NopCloser(strings.NewReader(tc.body))}, nil
		})}
		got, err := checkReleases(context.Background(), client, BuildInfo{"0.1.1", 52, "BETA"})
		if tc.ok && (err != nil || got.Tag != "0.1.10-beta") || !tc.ok && (err == nil || strings.Contains(err.Error(), "private")) {
			t.Fatalf("%+v: %+v %v", tc, got, err)
		}
	}
}

func TestReleasePageFallback(t *testing.T) {
	for _, tc := range []struct {
		channel    string
		pageStatus int
		want       string
		calls      int
	}{
		{"DEV", 200, "0.1.2-beta", 3}, {"BETA", 200, "0.1.2-beta", 3}, {"BETA", 503, "", 2}, {"RELEASE", 200, "", 1},
	} {
		calls := 0
		client := &http.Client{Transport: releaseTransport(func(req *http.Request) (*http.Response, error) {
			calls++
			if calls == 1 {
				return &http.Response{StatusCode: 403, Header: http.Header{"X-Ratelimit-Remaining": {"0"}}, Body: io.NopCloser(strings.NewReader(""))}, nil
			}
			if calls == 3 {
				if req.URL.String() != releasesPage+"/expanded_assets/0.1.2-beta" {
					t.Fatal("wrong assets page")
				}
				return &http.Response{StatusCode: 503, Body: io.NopCloser(strings.NewReader(""))}, nil
			}
			if req.URL.String() != releasesPage || req.Header.Get("Cookie") != "" {
				t.Fatal("unexpected releases page request")
			}
			body := `<a href="/OCote5721/DownkyiNext/releases/tag/v2.0.0">tag only</a>
                <include-fragment src="https://example.test/expanded_assets/v9.9.9"></include-fragment>
                <include-fragment loading="lazy" src="` + releasesPage + `/expanded_assets/0.1.2-beta"></include-fragment>`
			return &http.Response{StatusCode: tc.pageStatus, Body: io.NopCloser(strings.NewReader(body))}, nil
		})}
		result, err := checkReleases(t.Context(), client, BuildInfo{"0.1.1", 52, tc.channel})
		if calls != tc.calls || result.Tag != tc.want || (tc.want == "") != (err != nil) {
			t.Fatalf("%+v: %v %v calls=%d", tc, result, err, calls)
		}
	}
}
