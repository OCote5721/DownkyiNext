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

const testGID = "0123456789abcdef"

func TestAriaMissingGID(t *testing.T) {
	for _, message := range []string{"GID " + testGID + " is not found", "GID#" + testGID + " is not found", "Method not found", "GID 1111111111111111 is not found"} {
		t.Run(message, func(t *testing.T) {
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.WriteHeader(400)
				fmt.Fprintf(w, `{"id":"downkyi","error":{"code":1,"message":%q}}`, message)
			}))
			defer server.Close()
			work := filepath.Join(t.TempDir(), "[test]")
			if err := os.Mkdir(work, 0700); err != nil {
				t.Fatal(err)
			}
			if err := writeJSON(filepath.Join(work, "video.aria.json"), ariaTask{GID: testGID}); err != nil {
				t.Fatal(err)
			}
			err := CancelExternal(t.Context(), External{Endpoint: server.URL}, work)
			if (err == nil) != (message == "GID "+testGID+" is not found" || message == "GID#"+testGID+" is not found") {
				t.Fatalf("cancel: %v", err)
			}
		})
	}
}

func TestAriaSequential(t *testing.T) {
	for _, probe := range []string{"HEAD", "Range", "unknown"} {
		t.Run(probe, func(t *testing.T) {
			work := t.TempDir()
			var submitted atomic.Int32
			var early atomic.Bool
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Method == "HEAD" {
					if probe == "HEAD" {
						w.Header().Set("Content-Length", "9")
					} else {
						w.WriteHeader(405)
					}
					return
				}
				if r.Method == "GET" {
					if probe == "Range" && r.Header.Get("Range") == "bytes=0-0" {
						w.Header().Set("Content-Range", "bytes 0-0/9")
						w.WriteHeader(206)
						fmt.Fprint(w, "x")
					} else {
						w.WriteHeader(403)
					}
					return
				}
				var req struct {
					Method string
					Params []json.RawMessage
				}
				json.NewDecoder(r.Body).Decode(&req)
				switch req.Method {
				case "aria2.addUri":
					var opt map[string]any
					json.Unmarshal(req.Params[1], &opt)
					submitted.Add(1)
					if err := os.WriteFile(filepath.Join(work, opt["out"].(string)), []byte("data"), 0600); err != nil {
						t.Error(err)
					}
					fmt.Fprintf(w, `{"id":"downkyi","result":%q}`, opt["gid"])
				case "aria2.tellStatus":
					if submitted.Load() == 1 && !early.Swap(true) {
						fmt.Fprint(w, `{"id":"downkyi","result":{"status":"active","totalLength":"4","completedLength":"1"}}`)
						return
					}
					fmt.Fprint(w, `{"id":"downkyi","result":{"status":"complete","totalLength":"4","completedLength":"4"}}`)
				default:
					fmt.Fprint(w, `{"id":"downkyi","result":"OK"}`)
				}
			}))
			defer server.Close()
			ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
			defer cancel()
			var first, final int64
			n, err := New().fetchAriaStreams(ctx, work, []stream{{"video", []string{server.URL}, "v"}, {"audio", []string{server.URL}, "a"}}, External{Endpoint: server.URL}, func(p Progress) {
				if submitted.Load() == 1 && p.Total > 0 && p.Bytes < 4 && p.Estimated {
					first = p.Total
				}
				final = p.Total
			})
			if err != nil || n != 8 || final != 8 || probe != "unknown" && first != 13 || probe == "unknown" && first != 0 {
				t.Fatalf("first=%d final=%d bytes=%d err=%v", first, final, n, err)
			}
		})
	}
}
