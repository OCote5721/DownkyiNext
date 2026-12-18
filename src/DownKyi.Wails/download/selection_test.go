package download

import (
	"encoding/json"
	"fmt"
	"net/http"
	"testing"
)

func TestEarlyTotalRequiresEveryTrack(t *testing.T) {
	var p playback
	if err := json.Unmarshal([]byte(`{"dash":{"video":[{"id":64,"bandwidth":8000,"baseUrl":"https://media.invalid/video"}],"audio":[{"id":30280,"baseUrl":"https://media.invalid/audio"}]}}`), &p); err != nil {
		t.Fatal(err)
	}
	for content, want := range map[string]int64{"audio": 0, "video": 3000, "both": 0} {
		_, media, err := p.selectStreams(Choice{}, content)
		if err != nil || p.earlyTotal(media, 3) != want || p.earlyTotal(media, 0) != 0 {
			t.Fatalf("%s: %+v, %v", content, media, err)
		}
	}
	var direct playback
	if err := json.Unmarshal([]byte(`{"durl":[{"size":100},{"size":20}]}`), &direct); err != nil {
		t.Fatal(err)
	}
	selected := selectedMedia{Result: Result{Progressive: true}}
	if direct.earlyTotal(selected, 0) != 120 {
		t.Fatal("expected all segments")
	}
	direct.Segments[1].Size = 0
	if direct.earlyTotal(selected, 0) != 0 {
		t.Fatal("partial length used as total")
	}
}

func TestPlaybackPreferenceAndExactTracks(t *testing.T) {
	var p playback
	err := json.Unmarshal([]byte(`{"dash":{"video":[{"id":80,"codecid":7,"baseUrl":"https://example.invalid/high"},{"id":64,"codecid":7,"baseUrl":"https://example.invalid/avc"},{"id":64,"codecid":12,"baseUrl":"https://example.invalid/hevc"}],"audio":[{"id":30280,"baseUrl":"https://example.invalid/audio"}]}}`), &p)
	if err != nil {
		t.Fatal(err)
	}
	for _, quality := range []int{16, 120} {
		pref := Choice{Quality: quality, Codec: 12, Audio: 30216}
		options, err := p.options(pref)
		if err != nil {
			t.Fatal(err)
		}
		tracks, result, err := p.selectStreams(pref, "both")
		if err != nil || len(tracks) != 2 || result.Quality != 64 || result.Codec != 12 || result.AudioQuality != 30280 || options.Recommended.Audio != 30280 {
			t.Fatalf("preference %d: %+v %+v %v", quality, options, result, err)
		}
	}
	for _, choice := range []Choice{{Quality: 80, Codec: 7, Audio: 30280, Exact: true}, {Quality: 64, Codec: 13, Audio: 30280, Exact: true}, {Quality: 64, Codec: 12, Audio: 30216, Exact: true}} {
		if _, _, err := p.selectStreams(choice, "both"); err == nil {
			t.Fatalf("substituted exact track: %+v", choice)
		}
	}
	p.DASH.Video = nil
	tracks, _, err := p.selectStreams(Choice{Quality: 64, Codec: 7, Audio: 30280, Exact: true}, "audio")
	if err != nil || len(tracks) != 1 || tracks[0].name != "audio.m4s" {
		t.Fatalf("audio only: %v %v", tracks, err)
	}
}

func TestSeasonSelection(t *testing.T) {
	svc := New()
	svc.api.Transport = fixtureTransport(func(r *http.Request) (*http.Response, error) {
		switch r.URL.Path {
		case "/x/web-interface/nav":
			return fixtureResponse(200, []byte(fmt.Sprintf(`{"code":-101,"data":{"wbi_img":{"img_url":%q,"sub_url":%q}}}`, fixtureImage, fixtureSub))), nil
		case "/pgc/view/web/season":
			return fixtureResponse(200, []byte(`{"code":0,"result":{"season_id":7,"episodes":[{"id":1,"cid":101}],"section":[{"episodes":[{"id":1,"cid":101},{"id":2,"cid":102,"duration":90000}]}]}}`)), nil
		case "/pgc/player/web/playurl":
			if r.URL.Query().Get("cid") != "102" || r.URL.Query().Get("ep_id") != "2" {
				return nil, fmt.Errorf("wrong episode")
			}
			return fixtureResponse(200, []byte(`{"code":0,"result":{"video_info":{"quality":64,"durl":[{"order":2,"url":"https://example.invalid/b"},{"order":1,"url":"https://example.invalid/a"}]}}}`)), nil
		}
		return nil, fmt.Errorf("unexpected path %s", r.URL.Path)
	})
	v, key, err := svc.resolve(t.Context(), "ep2")
	if err != nil || len(v.Parts) != 2 || v.SelectedPage != 2 || v.Parts[1].Duration != 90 {
		t.Fatalf("season: %+v %v", v, err)
	}
	play, err := svc.playback(t.Context(), v, v.Parts[1], key)
	if err != nil {
		t.Fatal(err)
	}
	tracks, _, err := play.selectStreams(Choice{}, "both")
	if err != nil || len(tracks) != 2 || tracks[0].addresses[0] != "https://example.invalid/a" {
		t.Errorf("segment order: %+v %v", tracks, err)
	}
	play.Segments[1].Order = 2
	if _, err := play.options(Choice{}); err == nil {
		t.Error("duplicate segment number accepted")
	}
	if _, err := svc.Preview(t.Context(), "ep3"); err == nil {
		t.Error("missing episode silently replaced")
	}
}

func TestLoginExpiryAndNetworkError(t *testing.T) {
	svc := New()
	svc.loadCookies([]SessionCookie{{Name: "SESSDATA", Value: "test-session"}})
	events := 0
	svc.SetOnAccountExpired(func() { events++ })
	status := 503
	svc.api.Transport = fixtureTransport(func(r *http.Request) (*http.Response, error) {
		if r.URL.Path == "/x/web-interface/nav" {
			return fixtureResponse(200, []byte(fmt.Sprintf(`{"code":0,"data":{"isLogin":true,"mid":42,"uname":"demo","vipStatus":1,"wbi_img":{"img_url":%q,"sub_url":%q}}}`, fixtureImage, fixtureSub))), nil
		}
		return fixtureResponse(status, []byte(`{"code":-101,"message":"not logged in"}`)), nil
	})
	ctx := t.Context()
	account, err := svc.Account(ctx)
	if err != nil || !account.LoggedIn {
		t.Fatal("missing initial account", err)
	}
	if _, err := svc.Library(ctx, "history", 0, LibraryCursor{}); err == nil {
		t.Fatal("ignored HTTP error")
	}
	if account, err := svc.Account(ctx); err != nil || !account.LoggedIn || events != 0 {
		t.Fatal("network error changed account")
	}
	status = 200
	if _, err := svc.Library(ctx, "history", 0, LibraryCursor{}); err != errLoginRequired {
		t.Fatal("expected sign-in prompt", err)
	}
	if account, err := svc.Account(ctx); err != nil || account.LoggedIn || account.UID != 0 || events != 1 {
		t.Fatalf("stale account: %+v %v", account, err)
	}
	nav, err := svc.navigation(ctx)
	auth, keyErr := nav.access()
	if err != nil || keyErr != nil || auth.maxQuality != 64 {
		t.Fatal("stale VIP access")
	}
	old := svc.navGeneration
	svc.loadCookies([]SessionCookie{{Name: "SESSDATA", Value: "next-test-session"}})
	if _, err := svc.Account(ctx); err != nil {
		t.Fatal(err)
	}
	svc.expireAccount(old)
	if account, err := svc.Account(ctx); err != nil || !account.LoggedIn || events != 1 {
		t.Fatal("old response signed out new account")
	}
}

func TestCheckedPartRejectsReorderedEpisodes(t *testing.T) {
	video := Video{Parts: []Part{{Page: 1, CID: 202}, {Page: 2, CID: 101}}}
	if _, err := video.CheckedPart(1, 101); err == nil {
		t.Fatal("accepted a different episode")
	}
	if _, err := video.CheckedPart(2, 101); err != nil {
		t.Fatal(err)
	}
}

func TestPlaybackAccessAndExpiredTracks(t *testing.T) {
	var p playback
	if err := json.Unmarshal([]byte(`{"dash":{"video":[{"id":74,"codecid":7,"baseUrl":"https://example.invalid/v74"},{"id":80,"codecid":7,"baseUrl":"https://example.invalid/v80"},{"id":120,"codecid":12,"baseUrl":"https://example.invalid/v120"}],"audio":[{"id":30280,"baseUrl":"https://example.invalid/a"}]}}`), &p); err != nil {
		t.Fatal(err)
	}
	p.MaxQuality = 80
	opts, err := p.options(Choice{Quality: 120})
	if err != nil || len(opts.Choices) != 1 || opts.Recommended.Quality != 80 {
		t.Fatalf("regular account: %+v %v", opts, err)
	}
	p.MaxQuality = 127
	opts, err = p.options(Choice{Quality: 120})
	if err != nil || len(opts.Choices) != 3 || opts.Recommended.Quality != 120 {
		t.Fatalf("VIP: %+v %v", opts, err)
	}
	p.DASH.Audio[0].Base = ""
	if _, err := p.options(Choice{}); err == nil {
		t.Error("invalid audio was silently discarded")
	}
	if _, _, err := p.selectStreams(opts.Recommended, "both"); err == nil {
		t.Error("missing explicit audio was silently discarded")
	}
}
