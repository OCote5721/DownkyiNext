package download

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

func TestWBIRefreshOnce(t *testing.T) {
	for _, mode := range []string{"expired", "persistent", "unrelated"} {
		t.Run(mode, func(t *testing.T) {
			svc := New()
			var nav, requests atomic.Int32
			var first string
			svc.api.Transport = fixtureTransport(func(r *http.Request) (*http.Response, error) {
				if r.URL.Path == "/x/web-interface/nav" {
					img, sub := fixtureImage, fixtureSub
					if nav.Add(1) > 1 {
						img, sub = sub, img
					}
					return fixtureResponse(200, []byte(fmt.Sprintf(`{"code":-101,"data":{"wbi_img":{"img_url":%q,"sub_url":%q}}}`, img, sub))), nil
				}
				sig := r.URL.Query().Get("w_rid")
				if requests.Add(1) == 1 {
					first = sig
				} else if sig == first || sig == "" {
					return nil, fmt.Errorf("stale signature")
				}
				if mode == "unrelated" {
					return fixtureResponse(200, []byte(`{"code":-400,"message":"请求参数错误"}`)), nil
				}
				if mode == "persistent" || requests.Load() == 1 {
					return fixtureResponse(200, []byte(`{"code":-400,"message":"w_rid 签名错误"}`)), nil
				}
				return fixtureResponse(200, []byte(`{"code":0,"data":{"aid":1,"pages":[{"page":1,"cid":101}]}}`)), nil
			})
			_, err := svc.Preview(t.Context(), "av1")
			want := int32(2)
			if mode == "unrelated" {
				want = 1
			}
			if (err == nil) != (mode == "expired") || nav.Load() != want || requests.Load() != want {
				t.Fatalf("nav=%d attempts=%d err=%v", nav.Load(), requests.Load(), err)
			}
		})
	}
}

func TestNumberedTitleWithParentheses(t *testing.T) {
	if !publishedNameMatches("Episode (Live) (3)", "Episode (Live)") || publishedNameMatches("Episode (Live) (x)", "Episode (Live)") {
		t.Fatal("incorrect numbered copy detection")
	}
}

func TestAriaExternalResume(t *testing.T) {
	for _, fromQueue := range []bool{true, false} {
		t.Run(fmt.Sprint(fromQueue), func(t *testing.T) {
			work := t.TempDir()
			dest := filepath.Join(work, "video")
			if err := writeJSON(dest+".aria.json", ariaTask{GID: testGID, Key: "v"}); err != nil {
				t.Fatal(err)
			}
			var checks, unpauses atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				var req struct{ Method string }
				json.NewDecoder(r.Body).Decode(&req)
				if r.ContentLength <= 0 {
					t.Error("missing request length")
				}
				switch req.Method {
				case "aria2.tellStatus":
					switch checks.Add(1) {
					case 1:
						fmt.Fprint(w, `{"id":"downkyi","result":{"status":"active"}}`)
					case 2:
						fmt.Fprint(w, `{"id":"downkyi","result":{"status":"paused","completedLength":"1","totalLength":"4"}}`)
					default:
						if err := os.WriteFile(dest, []byte("done"), 0600); err != nil {
							t.Error(err)
						}
						fmt.Fprint(w, `{"id":"downkyi","result":{"status":"complete","completedLength":"4","totalLength":"4"}}`)
					}
				case "aria2.unpause":
					unpauses.Add(1)
					fmt.Fprint(w, `{"id":"downkyi","result":"ok"}`)
				default:
					t.Errorf("unexpected %s", req.Method)
				}
			}))
			defer server.Close()
			ctx, cancel := context.WithTimeout(t.Context(), 4*time.Second)
			defer cancel()
			paused, continued := false, false
			n, err := New().fetchAriaStreams(ctx, work, []stream{{name: "video", key: "v"}}, External{Endpoint: server.URL}, func(p Progress) {
				if p.ResumeAria != nil && !paused {
					paused = true
					if fromQueue {
						p.ResumeAria <- struct{}{}
					}
				} else if p.ResumeAria == nil && paused {
					continued = true
				}
			})
			if err != nil || n != 4 || !paused || !continued || (unpauses.Load() == 1) != fromQueue {
				t.Fatalf("pause=%v continued=%v bytes=%d calls=%d err=%v", paused, continued, n, unpauses.Load(), err)
			}
		})
	}
}

func TestMotrixCheckpointProtection(t *testing.T) {
	for _, value := range []string{"true", "false", "unknown"} {
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			fmt.Fprintf(w, `{"id":"downkyi","result":{"exists":%q}}`, value)
		}))
		found, err := (External{Endpoint: server.URL}).hasCheckpoint(t.Context(), testGID, filepath.Join(t.TempDir(), "video"))
		server.Close()
		if found != (value == "true") || (err != nil) != (value == "unknown") {
			t.Fatal(value, found, err)
		}
	}
}

func TestUnchangedNetworkKeepsCache(t *testing.T) {
	svc := New()
	before := svc.navGeneration
	svc.ConfigureNetwork(Network{})
	if svc.navGeneration != before {
		t.Fatal("unrelated settings invalidated navigation")
	}
	svc.ConfigureNetwork(Network{UserAgent: "fixture"})
	if svc.navGeneration == before {
		t.Fatal("new transport retained old navigation")
	}
}
