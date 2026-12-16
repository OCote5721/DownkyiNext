package download

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

// Set DOWNKYI_TEST_ARIA2C to an executable, never an existing user's RPC service.
func isolatedAria(t *testing.T) External {
	t.Helper()
	exe := os.Getenv("DOWNKYI_TEST_ARIA2C")
	if exe == "" {
		t.Skip("set DOWNKYI_TEST_ARIA2C to test a local engine")
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := listener.Addr().String()
	_, port, _ := net.SplitHostPort(addr)
	listener.Close()
	var key [16]byte
	rand.Read(key[:])
	ext := External{Endpoint: "http://" + addr + "/jsonrpc", Secret: hex.EncodeToString(key[:]), Split: 2, Allocation: "none"}
	cmd := exec.Command(exe, "--no-conf", "--enable-rpc", "--rpc-listen-all=false", "--rpc-listen-port="+port, "--rpc-secret="+ext.Secret, "--enable-dht=false", "--enable-dht6=false", "--disk-cache=16M", "--min-split-size=1M", "--max-tries=1")
	cmd.Dir = t.TempDir()
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { cmd.Process.Kill(); cmd.Wait() })
	for range 60 {
		if version, err := ext.Version(t.Context()); err == nil {
			t.Log("aria2", version)
			return ext
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatal("isolated engine unavailable")
	return ext
}

type pacedWriter struct {
	http.ResponseWriter
	sent *atomic.Int64
}

func (w pacedWriter) Write(p []byte) (int, error) {
	time.Sleep(6 * time.Millisecond)
	n, err := w.ResponseWriter.Write(p)
	if w.sent != nil {
		w.sent.Add(int64(n))
	}
	return n, err
}

func TestAriaEngine(t *testing.T) {
	ext := isolatedAria(t)
	ctx, cancel := context.WithTimeout(t.Context(), 55*time.Second)
	defer cancel()
	data := make([]byte, 12<<20)
	rand.Read(data)
	var expired, resumed atomic.Bool
	var sent atomic.Int64
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/old" && expired.Load() {
			w.WriteHeader(403)
			return
		}
		writer := pacedWriter{ResponseWriter: w}
		if r.URL.Path == "/new" {
			writer.sent = &sent
			var start int64
			if n, _ := fmt.Sscanf(r.Header.Get("Range"), "bytes=%d-", &start); n == 1 && start > 0 {
				resumed.Store(true)
			}
		}
		http.ServeContent(writer, r, "sample", time.Time{}, bytes.NewReader(data))
	}))
	defer server.Close()
	svc := New()
	work := t.TempDir()
	dest := filepath.Join(work, "video")
	track := stream{"video", []string{server.URL + "/old"}, "test"}
	read := func() ariaTask {
		var task ariaTask
		if err := readJSON(dest+".aria.json", &task); err != nil {
			t.Fatal(err)
		}
		return task
	}
	waitPaused := func(gid string) {
		for range 100 {
			if st, err := ext.status(ctx, gid); err == nil && st.Status == "paused" {
				return
			}
			time.Sleep(30 * time.Millisecond)
		}
		t.Fatal("pause not confirmed")
	}
	var original string
	for i := range 2 {
		run, stop := context.WithCancel(ctx)
		err := svc.ariaStream(run, ext, dest, track, func(n, total int64) {
			if n >= int64(i+1)<<20 && n < total {
				stop()
			}
		}, nil)
		stop()
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("pause %d: %v", i, err)
		}
		task := read()
		waitPaused(task.GID)
		if i == 1 && task.GID != original {
			t.Fatal("GID changed during normal resume")
		}
		if i == 0 {
			original = task.GID
			if err := ext.call(ctx, "unpause", nil, task.GID); err != nil {
				t.Fatal(err)
			}
			time.Sleep(200 * time.Millisecond)
			if err := ext.call(ctx, "forcePause", nil, task.GID); err != nil {
				t.Fatal(err)
			}
			waitPaused(task.GID)
		}
	}
	old := read()
	expired.Store(true)
	track.addresses = []string{server.URL + "/new"}
	report := func(int64, int64) {}
	if err := svc.ariaStream(ctx, ext, dest, track, report, nil); err != nil {
		t.Fatal(err)
	}
	fresh := read()
	if old.GID == fresh.GID || !resumed.Load() || sent.Load() >= int64(len(data)) {
		t.Fatal("expected new GID and range resume")
	}
	got, err := os.ReadFile(dest)
	if err != nil || !bytes.Equal(got, data) {
		t.Fatal("resumed file mismatch", err)
	}
	t.Logf("403 recovery and byte comparison passed, new source sent %d of %d bytes", sent.Load(), len(data))
	// Simulate losing the result before the application can mark completion.
	if err := ext.call(ctx, "removeDownloadResult", nil, fresh.GID); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(dest + ".json"); err != nil {
		t.Fatal(err)
	}
	if err := svc.ariaStream(ctx, ext, dest, track, report, nil); err != nil {
		t.Fatal(err)
	}
	if read().GID != fresh.GID {
		t.Fatal("downloaded again")
	}
	if err := CancelExternal(ctx, ext, work); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(dest + ".json"); err != nil {
		t.Fatal(err)
	}
	got[len(got)-1] ^= 1
	if err := os.WriteFile(dest, got, 0600); err != nil {
		t.Fatal(err)
	}
	if err := svc.ariaStream(ctx, ext, dest, track, report, nil); err == nil {
		t.Fatal("accepted corrupt tail")
	}
	t.Logf("verified missing GID recovery and rejected damaged tail (%d bytes)", len(data))
}

// Alternate RPC controls with application controls on one multi-connection
// transfer. Rewriting the URL on resume used to crash Motrix's write cache.
func TestAriaEngineMixedPause(t *testing.T) {
	ext := isolatedAria(t)
	ext.SpeedKiB = 1024
	ctx, cancel := context.WithTimeout(t.Context(), 60*time.Second)
	defer cancel()
	data := make([]byte, 32<<20)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/offline" {
			w.WriteHeader(503)
			return
		}
		http.ServeContent(pacedWriter{ResponseWriter: w}, r, "sample", time.Time{}, bytes.NewReader(data))
	}))
	defer server.Close()
	svc := New()
	work := t.TempDir()
	dest := filepath.Join(work, "video")
	track := stream{"video", []string{server.URL}, "v"}
	var gid string
	wait := func(want string) {
		t.Helper()
		for range 100 {
			st, err := ext.status(ctx, gid)
			if err != nil {
				t.Fatal(err)
			}
			if st.Status == want {
				return
			}
			time.Sleep(25 * time.Millisecond)
		}
		t.Fatalf("expected %s", want)
	}
	for i := range 24 {
		run, stop := context.WithTimeout(ctx, 250*time.Millisecond)
		err := svc.ariaStream(run, ext, dest, track, func(int64, int64) {}, nil)
		stop()
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("round %d pause: %v", i, err)
		}
		var task ariaTask
		if err := readJSON(dest+".aria.json", &task); err != nil {
			t.Fatal(err)
		}
		if i > 0 && gid != task.GID {
			t.Fatal("changed GID")
		}
		gid = task.GID
		wait("paused")
		if err := ext.call(ctx, "unpause", nil, gid); err != nil {
			t.Fatal(err)
		}
		wait("active")
		time.Sleep(100 * time.Millisecond)
		if err := ext.call(ctx, "forcePause", nil, gid); err != nil {
			t.Fatal(err)
		}
		wait("paused")
	}
	// Simulate an unreachable endpoint without disturbing the running engine.
	offline := ext
	offline.Endpoint = server.URL + "/offline"
	if err := CancelExternal(ctx, offline, work); err == nil {
		t.Fatal("unexpected cancellation")
	}
	wait("paused")
	for range 10 {
		if err := CancelExternal(ctx, ext, work); err == nil {
			break
		}
		time.Sleep(100 * time.Millisecond)
	}
	if _, err := ext.status(ctx, gid); !missingGID(err) {
		t.Fatalf("cancel not confirmed: %v", err)
	}
}

func TestAriaEngineEarlyTotal(t *testing.T) {
	ext := isolatedAria(t)
	ext.Split = 1
	data := make([]byte, 6<<20)
	rand.Read(data)
	for _, mode := range []string{"HEAD", "Range"} {
		t.Run(mode, func(t *testing.T) {
			var second atomic.Bool
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				payload := data
				if r.URL.Path == "/audio" {
					payload = data[:1<<20]
					if mode == "Range" && r.Method == "HEAD" {
						w.WriteHeader(405)
						return
					}
					if r.Method == "GET" && r.Header.Get("Range") != "bytes=0-0" {
						second.Store(true)
					}
				}
				http.ServeContent(pacedWriter{ResponseWriter: w}, r, "media", time.Time{}, bytes.NewReader(payload))
			}))
			defer server.Close()
			ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
			defer cancel()
			work := t.TempDir()
			var early bool
			tracks := []stream{{"video", []string{server.URL + "/video"}, "v"}, {"audio", []string{server.URL + "/audio"}, "a"}}
			n, err := New().fetchAriaStreams(ctx, work, tracks, ext, func(p Progress) {
				if !second.Load() && p.Estimated && p.Total == 7<<20 && p.Bytes > 0 && p.Bytes < 6<<20 {
					early = true
				}
			})
			if err != nil || !early || n != 7<<20 {
				t.Fatalf("early=%v size=%d err=%v", early, n, err)
			}
			for _, track := range tracks {
				got, err := os.ReadFile(filepath.Join(work, track.name))
				if err != nil || !bytes.Equal(got, data[:len(got)]) {
					t.Fatalf("%s mismatch: %v", track.name, err)
				}
			}
		})
	}
}

func TestAriaEngineMissingCheckpoint(t *testing.T) {
	ext := isolatedAria(t)
	found, err := ext.hasCheckpoint(t.Context(), testGID, filepath.Join(t.TempDir(), "absent"))
	if err != nil || found {
		t.Fatalf("absent checkpoint: %v %v", found, err)
	}
}
