package download

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

func TestProxyDisconnectAndRestart(t *testing.T) {
	data := bytes.Repeat([]byte("sample media payload"), 32768)
	const cut = 131072
	var calls atomic.Int32
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !r.URL.IsAbs() || r.URL.Host != "media.invalid" || r.UserAgent() != "DownKyi-Test" {
			t.Error("unexpected proxy request")
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		w.Header().Set("ETag", `"same-track"`)
		if calls.Add(1) == 1 {
			// A short response with a declared length closes the TCP connection.
			w.Header().Set("Content-Length", fmt.Sprint(len(data)))
			w.Write(data[:cut])
			return
		}
		if r.Header.Get("Range") != fmt.Sprintf("bytes=%d-", cut) || r.Header.Get("If-Range") != `"same-track"` {
			t.Error("restart did not validate the saved prefix")
		}
		http.ServeContent(w, r, "sample", time.Time{}, bytes.NewReader(data))
	}))
	defer proxy.Close()
	dst := filepath.Join(t.TempDir(), "video.m4s")
	download := func() error {
		s := New()
		s.ConfigureNetwork(Network{ProxyURL: proxy.URL, UserAgent: "DownKyi-Test"})
		return s.fetchStream(t.Context(), dst, stream{"video.m4s", []string{"http://media.invalid/video"}, "v"}, func(int64, int64) {})
	}
	if err := download(); err == nil {
		t.Fatal("truncated response accepted")
	}
	if err := download(); err != nil {
		t.Fatal(err)
	}
	if got, err := os.ReadFile(dst); err != nil || !bytes.Equal(got, data) || calls.Load() != 2 {
		t.Fatalf("resumed file mismatch: %d bytes, %d requests, %v", len(got), calls.Load(), err)
	}
}

func TestHTTPResumeUsesValidatedRange(t *testing.T) {
	work := t.TempDir()
	destination := filepath.Join(work, "video.m4s")
	s := New()
	attempts := 0
	s.media.Transport = fixtureTransport(func(req *http.Request) (*http.Response, error) {
		attempts++
		if attempts == 1 {
			response := fixtureResponse(http.StatusOK, []byte("abc"))
			response.ContentLength = 6
			response.Header.Set("ETag", `"stream"`)
			return response, nil
		}
		if req.Header.Get("Range") != "bytes=3-" || req.Header.Get("If-Range") != `"stream"` {
			t.Fatalf("bad range request: %v", req.Header)
		}
		response := fixtureResponse(http.StatusPartialContent, []byte("def"))
		response.Header.Set("Content-Range", "bytes 3-5/6")
		response.Header.Set("ETag", `"stream"`)
		return response, nil
	})
	source := stream{name: "video.m4s", key: "1:video", addresses: []string{"https://media.invalid/video"}}
	progress := func(int64, int64) {}
	if err := s.fetchStream(t.Context(), destination, source, progress); err == nil {
		t.Fatal("incomplete transfer succeeded")
	}
	if err := s.fetchStream(t.Context(), destination, source, progress); err != nil {
		t.Fatal(err)
	}
	if err := s.fetchStream(t.Context(), destination, source, progress); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(destination); string(data) != "abcdef" || err != nil || attempts != 2 {
		t.Fatalf("resume read %q with %d requests: %v", data, attempts, err)
	}
}

func TestPublicationRecognisesItsOwnDeliveredFile(t *testing.T) {
	work, dest := t.TempDir(), t.TempDir()
	if err := os.WriteFile(filepath.Join(work, "ready.mkv"), []byte("same"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dest, "video.mkv"), []byte("same"), 0o600); err != nil {
		t.Fatal(err)
	}
	state, err := preparePublication(work, "video", ".mkv", 4, Result{})
	if err != nil {
		t.Fatal(err)
	}
	if err := state.save(work); err != nil {
		t.Fatal(err)
	}
	first, err := state.deliverAll(t.Context(), work, dest)
	if err != nil || filepath.Base(first.Path) != "video (2).mkv" {
		t.Fatalf("first output = %v, %v", first, err)
	}
	restored, err := readPublication(work)
	if err != nil {
		t.Fatal(err)
	}
	second, err := restored.deliverAll(t.Context(), work, dest)
	if err != nil || second.Path != first.Path {
		actual, _ := fileID(first.Path)
		t.Fatalf("recovery output = %v, %v; dir=%q prior=%q stored=%s actual=%s", second, err, dest, restored.Destination, state.TargetID, actual)
	}
	files, err := os.ReadDir(dest)
	if err != nil || len(files) != 2 {
		t.Fatalf("unexpected directory contents: %v %v", files, err)
	}
}

func TestPublicationCanResumeAfterCancellation(t *testing.T) {
	work, dest := t.TempDir(), t.TempDir()
	if err := os.WriteFile(filepath.Join(work, "ready.mkv"), []byte("video"), 0o600); err != nil {
		t.Fatal(err)
	}
	state, err := preparePublication(work, "video", ".mkv", 5, Result{})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := state.deliverAll(ctx, work, dest); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	if _, err := state.deliverAll(t.Context(), work, dest); err != nil {
		t.Fatal(err)
	}
}

func TestLegacyPrefixIsCopiedBeforeResume(t *testing.T) {
	legacy, work := t.TempDir(), t.TempDir()
	source := filepath.Join(legacy, "video.m4s")
	if err := os.WriteFile(source, []byte("abc"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(source+".resume.json", []byte(`{"identity":"/video","validator":"\"same\""}`), 0o600); err != nil {
		t.Fatal(err)
	}
	s := New()
	s.media.Transport = fixtureTransport(func(req *http.Request) (*http.Response, error) {
		if req.Header.Get("If-Range") != `"same"` {
			t.Fatal("missing validator")
		}
		var response *http.Response
		switch req.Header.Get("Range") {
		case "bytes=2-":
			response = fixtureResponse(http.StatusPartialContent, []byte("cdef"))
			response.Header.Set("Content-Range", "bytes 2-5/6")
		case "bytes=3-":
			response = fixtureResponse(http.StatusPartialContent, []byte("def"))
			response.Header.Set("Content-Range", "bytes 3-5/6")
		default:
			t.Fatalf("unexpected Range: %s", req.Header.Get("Range"))
		}
		response.Header.Set("ETag", `"same"`)
		return response, nil
	})
	track := stream{name: "video.m4s", key: "video", addresses: []string{"https://media.invalid/video"}}
	s.importStreams(t.Context(), legacy, work, []stream{track})
	destination := filepath.Join(work, "video.m4s")
	if err := s.fetchStream(t.Context(), destination, track, func(int64, int64) {}); err != nil {
		t.Fatal(err)
	}
	old, _ := os.ReadFile(source)
	current, _ := os.ReadFile(destination)
	if string(old) != "abc" || string(current) != "abcdef" {
		t.Fatalf("old=%q new=%q", old, current)
	}
}

func TestHTTPRangeFallback(t *testing.T) {
	for _, mode := range []string{"ignored", "changed", "empty", "encoded"} {
		t.Run(mode, func(t *testing.T) {
			dest := filepath.Join(t.TempDir(), "track")
			if err := os.WriteFile(dest, []byte("old"), 0600); err != nil {
				t.Fatal(err)
			}
			if err := writeJSON(dest+".json", transferCheckpoint{Key: "v", Total: 6, ETag: `"old"`}); err != nil {
				t.Fatal(err)
			}
			s := New()
			s.media.Transport = fixtureTransport(func(req *http.Request) (*http.Response, error) {
				if req.Header.Get("Range") != "" && mode == "changed" {
					resp := fixtureResponse(206, []byte("bad"))
					resp.Header.Set("Content-Range", "bytes 3-5/6")
					resp.Header.Set("ETag", `"new"`)
					return resp, nil
				}
				if mode == "empty" {
					return fixtureResponse(200, nil), nil
				}
				resp := fixtureResponse(200, []byte("abcdef"))
				if mode == "encoded" {
					resp.Header.Set("Content-Encoding", "gzip")
				}
				return resp, nil
			})
			err := s.fetchStream(t.Context(), dest, stream{"track", []string{"https://media.invalid/a"}, "v"}, func(int64, int64) {})
			got, readErr := os.ReadFile(dest)
			reject := mode == "empty" || mode == "encoded"
			if readErr != nil || reject && (err == nil || string(got) != "old") || !reject && (err != nil || string(got) != "abcdef") {
				t.Fatalf("file=%q err=%v read=%v", got, err, readErr)
			}
		})
	}
}

func TestHTTPRefreshAndProgress(t *testing.T) {
	s := New()
	work := t.TempDir()
	tracks := []stream{{"video", []string{"https://media.invalid/partial", "https://media.invalid/expired"}, "video64"}, {"audio", []string{"https://media.invalid/audio"}, "audio80"}}
	var audioCalls, refreshes int
	s.media.Transport = fixtureTransport(func(req *http.Request) (*http.Response, error) {
		switch req.URL.Path {
		case "/audio":
			audioCalls++
			return fixtureResponse(200, []byte("ab")), nil
		case "/partial":
			resp := fixtureResponse(200, []byte("123"))
			resp.ContentLength = 6
			resp.Header.Set("ETag", `"v"`)
			return resp, nil
		case "/expired":
			return fixtureResponse(403, nil), nil
		case "/fresh":
			if req.Header.Get("Range") != "bytes=3-" || req.Header.Get("If-Range") != `"v"` {
				return nil, errors.New("missing validated range")
			}
			resp := fixtureResponse(206, []byte("456"))
			resp.Header.Set("Content-Range", "bytes 3-5/6")
			resp.Header.Set("ETag", `"v"`)
			return resp, nil
		}
		return nil, errors.New("unexpected media request")
	})
	refresh := func(context.Context) ([]stream, error) {
		refreshes++
		return []stream{{"video", []string{"https://media.invalid/fresh"}, "video64"}, tracks[1]}, nil
	}
	var last Progress
	n, err := s.fetchHTTPStreams(t.Context(), work, tracks, refresh, func(p Progress) { last = p })
	data, readErr := os.ReadFile(filepath.Join(work, "video"))
	if err != nil || readErr != nil || audioCalls != 1 || refreshes != 1 || string(data) != "123456" || n != 8 || last.Total != 8 || last.Bytes != 8 {
		t.Fatalf("bytes=%d progress=%+v audio=%d refreshes=%d data=%q errors=%v %v", n, last, audioCalls, refreshes, data, err, readErr)
	}
}

func TestHTTPBoundedRetry(t *testing.T) {
	for _, mode := range []string{"interrupted", "expired", "changed", "paused"} {
		t.Run(mode, func(t *testing.T) {
			ctx, pause := context.WithCancel(t.Context())
			defer pause()
			s := New()
			source := stream{"video", []string{"https://media.invalid/video"}, "v"}
			calls := 0
			s.media.Transport = fixtureTransport(func(req *http.Request) (*http.Response, error) {
				calls++
				if mode == "paused" {
					pause()
				}
				if mode == "interrupted" {
					resp := fixtureResponse(200, []byte("a"))
					if calls == 1 {
						resp.ContentLength = 2
					}
					return resp, nil
				}
				return fixtureResponse(403, nil), nil
			})
			refresh := func(context.Context) ([]stream, error) {
				updated := source
				if mode == "changed" {
					updated.key = "other"
				}
				return []stream{updated}, nil
			}
			_, err := s.fetchHTTPStreams(ctx, t.TempDir(), []stream{source}, refresh, nil)
			switch mode {
			case "interrupted":
				if err != nil || calls != 2 {
					t.Fatalf("retry: %d %v", calls, err)
				}
			case "expired":
				if !needsNewAddress(err) || calls != 2 {
					t.Fatalf("refresh limit: %d %v", calls, err)
				}
			case "changed":
				if err == nil || calls != 1 {
					t.Fatalf("changed track: %d %v", calls, err)
				}
			case "paused":
				if !errors.Is(err, context.Canceled) || calls != 1 {
					t.Fatalf("paused: %d %v", calls, err)
				}
			}
		})
	}
}

func TestPacedTransferPauseAndResume(t *testing.T) {
	data := bytes.Repeat([]byte("test"), 16384)
	var resumed atomic.Bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("ETag", `"track"`)
		if r.Header.Get("Range") != "" && r.Header.Get("If-Range") == `"track"` {
			resumed.Store(true)
		}
		http.ServeContent(w, r, "sample", time.Time{}, bytes.NewReader(data))
	}))
	defer server.Close()
	s := New()
	s.ConfigureNetwork(Network{SpeedKiB: 128})
	dst := filepath.Join(t.TempDir(), "video.m4s")
	track := stream{"video.m4s", []string{server.URL}, "v"}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	err := s.fetchStream(ctx, dst, track, func(n, total int64) {
		if n >= 8192 {
			cancel()
		}
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("pause: %v", err)
	}
	if info, err := os.Stat(dst); err != nil || info.Size() < 8192 || info.Size() >= int64(len(data)) {
		t.Fatal("partial file missing or invalid", err)
	}
	s.ConfigureNetwork(Network{})
	if err := s.fetchStream(t.Context(), dst, track, func(int64, int64) {}); err != nil {
		t.Fatal(err)
	}
	if got, err := os.ReadFile(dst); err != nil || !bytes.Equal(got, data) || !resumed.Load() {
		t.Fatal("range resume after changing limit failed", err)
	}
}
