package download

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"testing"
)

func TestBiliResponseFailures(t *testing.T) {
	for _, tc := range []struct {
		name       string
		status     int
		body, kind string
	}{
		{"challenge", 200, `{"code":0,"data":{"v_voucher":"PRIVATE"}}`, "risk-control"},
		{"result", 200, `{"code":0,"data":null,"result":{"v_voucher":"PRIVATE"}}`, "risk-control"},
		{"top", 200, `{"code":0,"v_voucher":"PRIVATE"}`, "risk-control"},
		{"not a challenge", 200, `{"code":0,"data":{"v_voucher":"","desc":"v_voucher"}}`, ""},
		{"normal", 200, `{"code":0,"data":{"v_voucher":null,"other":{"v_voucher":"PRIVATE"}}}`, ""},
		{"risk", 200, `{"code":-352,"message":"wbi PRIVATE"}`, "risk-control"},
		{"limited", 200, `{"code":-412}`, "risk-control"},
		{"login", 200, `{"code":-101}`, "login-required"},
		{"access", 200, `{"code":-403}`, "access-denied"},
		{"region", 200, `{"code":-10403}`, "access-denied"},
		{"unknown", 200, `{"code":-400,"message":"PRIVATE"}`, "api"},
		{"blank", 200, `{"code":0,"data":null}`, "invalid-response"},
		{"missing code", 200, `{"data":{}}`, "invalid-response"},
		{"wrong type", 200, `{"code":0,"data":{"quality":"PRIVATE"}}`, "invalid-response"},
		{"not json", 200, "<html>PRIVATE", "invalid-response"},
		{"blocked", 412, "PRIVATE", "risk-control"},
		{"busy", 429, "PRIVATE", "risk-control"},
		{"gateway", 504, "PRIVATE", "timeout"},
		{"http", 503, `{"code":-101}`, "http"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			client := &http.Client{Transport: fixtureTransport(func(*http.Request) (*http.Response, error) {
				return fixtureResponse(tc.status, []byte(tc.body)), nil
			})}
			_, err := apiValueAt[playback](t.Context(), client, apiBase, "/test", nil, 0)
			if tc.kind == "" {
				if err != nil {
					t.Fatal(err)
				}
				return
			}
			info := FailureDetails(fmt.Errorf("wrapped: %w", err))
			if info.Failure != tc.kind || info.HTTPStatus != tc.status {
				t.Fatalf("%+v: %v", info, err)
			}
			var envelope struct{ Code *int }
			if tc.status == 200 {
				_ = json.Unmarshal([]byte(tc.body), &envelope)
			}
			if (info.APICode == nil) != (envelope.Code == nil) || info.APICode != nil && *info.APICode != *envelope.Code {
				t.Fatalf("wrong API code: %+v", info)
			}
			wire, e := json.Marshal(err)
			export, _ := json.Marshal(info)
			if e != nil || string(wire) != string(export) || strings.Contains(string(wire), "PRIVATE") || tc.kind == "risk-control" && err.Error() != requestLimited {
				t.Fatalf("unexpected error payload: %s", wire)
			}
		})
	}
}

func TestVoucherAtViewAndPlayback(t *testing.T) {
	for _, path := range []string{"/x/web-interface/wbi/view", "/x/player/wbi/playurl"} {
		t.Run(path, func(t *testing.T) {
			s := New()
			requests := 0
			s.api.Transport = fixtureTransport(func(r *http.Request) (*http.Response, error) {
				switch r.URL.Path {
				case "/x/web-interface/nav":
					return fixtureResponse(200, []byte(fmt.Sprintf(`{"code":0,"data":{"isLogin":true,"wbi_img":{"img_url":%q,"sub_url":%q}}}`, fixtureImage, fixtureSub))), nil
				case path:
					requests++
					return fixtureResponse(200, []byte(`{"code":0,"data":{"v_voucher":"PRIVATE"}}`)), nil
				case "/x/web-interface/wbi/view":
					return fixtureResponse(200, []byte(`{"code":0,"data":{"aid":1,"pages":[{"page":1,"cid":101}]}}`)), nil
				}
				return nil, fmt.Errorf("unexpected %s", r.URL.Path)
			})
			_, err := s.PlaybackOptions(t.Context(), "av1", 1, Choice{}, 101)
			if FailureDetails(err).Failure != "risk-control" || requests != 1 || !s.navValue.LoggedIn {
				t.Fatalf("challenge retried, ignored or expired login: %v", err)
			}
		})
	}
}

func TestBiliTransportFailure(t *testing.T) {
	for _, tc := range []struct {
		err  error
		kind string
	}{
		{context.Canceled, ""}, {context.DeadlineExceeded, "timeout"}, {errors.New("PRIVATE"), "network"},
	} {
		client := &http.Client{Transport: fixtureTransport(func(*http.Request) (*http.Response, error) { return nil, tc.err })}
		_, err := apiValueAt[Video](t.Context(), client, apiBase, "/PRIVATE", nil, 0)
		if !errors.Is(err, tc.err) || FailureDetails(err).Failure != tc.kind || strings.Contains(err.Error(), "PRIVATE") {
			t.Fatalf("%+v %v", FailureDetails(err), err)
		}
	}
}

func TestPlaybackFailureReasons(t *testing.T) {
	for _, tc := range []struct {
		body, kind string
		counts     StreamCounts
	}{
		{`{}`, "no-video", StreamCounts{}},
		{`{"dash":{"audio":[{"id":30280,"baseUrl":"https://test.invalid/a"}]}}`, "no-video", StreamCounts{Audio: 1}},
		{`{"dash":{"video":[{"id":80,"baseUrl":"https://test.invalid/v"}]}}`, "quality-restricted", StreamCounts{Video: 1}},
		{`{"quality":80,"durl":[{"url":"https://test.invalid/v"}]}`, "quality-restricted", StreamCounts{Segments: 1}},
		{`{"dash":{"video":[{"id":32,"baseUrl":""}]}}`, "invalid-stream", StreamCounts{Video: 1}},
		{`{"quality":32,"durl":[{}]}`, "invalid-stream", StreamCounts{Segments: 1}},
		{`{"dash":{"video":[{"id":32,"baseUrl":"https://test.invalid/v"}],"audio":[{"id":30280}]}}`, "audio-unavailable", StreamCounts{Video: 1, Audio: 1}},
	} {
		var p playback
		if err := json.Unmarshal([]byte(tc.body), &p); err != nil {
			t.Fatal(err)
		}
		_, preview := p.options(Choice{Quality: 120})
		_, _, direct := p.selectStreams(Choice{}, "both")
		for _, err := range []error{preview, direct} {
			info := FailureDetails(err)
			if info.Failure != tc.kind || info.Streams == nil || *info.Streams != tc.counts || info.APICode == nil || *info.APICode != 0 {
				t.Fatalf("%s: %+v, %v", tc.kind, info, err)
			}
		}
	}
}
