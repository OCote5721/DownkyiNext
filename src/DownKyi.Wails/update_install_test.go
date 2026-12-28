package main

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func TestInstallSelection(t *testing.T) {
	platform := strings.ReplaceAll(runtime.GOOS, "darwin", "macos")
	if platform != "macos" && platform != "windows" {
		t.Skip()
	}
	pkg := UpdatePackage{Name: "DownKyiNext-0.2.0-beta-build88-" + platform + "-" + runtime.GOARCH + ".zip", Digest: fmt.Sprintf("sha256:%x", sha256.Sum256(nil))}
	dir := t.TempDir()
	p := pendingUpdate{tag: "0.2.0-beta", path: filepath.Join(dir, pkg.Name), dir: dir, pkg: pkg}
	info := UpdateInfo{Tag: p.tag, Packages: []UpdatePackage{pkg}, Installable: true}
	build := BuildInfo{"0.1.3", 58, "BETA"}
	if !p.valid(info, build) {
		t.Fatal("valid selection rejected")
	}
	if p.valid(info, BuildInfo{"0.1.3", 58, "DEV"}) {
		t.Fatal("DEV installation allowed")
	}
	for _, change := range []string{"preview", "digest", "tag", "old", "unsupported"} {
		candidate := info
		switch change {
		case "preview":
			candidate.Preview = true
		case "tag":
			candidate.Tag = "0.3.0-beta"
		case "digest":
			candidate.Packages = []UpdatePackage{{Name: pkg.Name, Digest: "bad"}}
		case "old":
			build.Version = "0.2.0"
		case "unsupported":
			candidate.Installable = false
			build.Version = "0.1.3"
		}
		if p.valid(candidate, build) {
			t.Fatal(change)
		}
	}
}

func TestExportUpdateIntegrity(t *testing.T) {
	dir := t.TempDir()
	p := pendingUpdate{path: filepath.Join(dir, "update.zip"), pkg: UpdatePackage{Digest: fmt.Sprintf("sha256:%x", sha256.Sum256([]byte("original")))}}
	dest := filepath.Join(dir, "manual.zip")
	for _, text := range []string{"original", "modified"} {
		if err := os.WriteFile(p.path, []byte(text), 0600); err != nil {
			t.Fatal(err)
		}
		err := exportVerified(p, dest)
		if (err == nil) != (text == "original") {
			t.Fatal(err)
		}
		if data, err := os.ReadFile(dest); err != nil || string(data) != "original" {
			t.Fatal("corrupt export replaced destination")
		}
	}
}

func TestInstallExit(t *testing.T) {
	for _, mode := range []string{"cancel download", "cancel toolbox", "save failed", "helper failed", "success"} {
		t.Run(mode, func(t *testing.T) {
			c, r, dir, _ := testExit(t)
			var media chan error
			if mode == "cancel download" {
				startDownload(t, c, r, dir)
			}
			if mode == "cancel toolbox" {
				media = startMedia(t, c.tools, dir)
			}
			if mode == "save failed" {
				path := filepath.Join(dir, "queue.json")
				if err := os.Remove(path); err != nil {
					t.Fatal(err)
				}
				if err := os.Mkdir(path, 0700); err != nil {
					t.Fatal(err)
				}
			}
			ctx, cancel := context.WithTimeout(t.Context(), time.Second)
			defer cancel()
			if strings.HasPrefix(mode, "cancel") {
				time.AfterFunc(60*time.Millisecond, cancel)
			}
			called := false
			err := c.install(ctx, func() error {
				called = true
				if mode == "helper failed" {
					return errors.New("test")
				}
				return nil
			})
			if called != (mode == "helper failed" || mode == "success") || (err == nil) != (mode == "success") {
				t.Fatalf("called %v err %v", called, err)
			}
			if mode == "success" {
				return
			}
			if c.approved.Load() || c.busy.Load() || c.tools.shuttingDwn {
				t.Fatal("stuck in shutdown")
			}
			if media != nil {
				if !c.tools.HasActive() {
					t.Fatal("cancelled media")
				}
				media <- nil
				c.tools.workers.Wait()
			}
			if mode == "cancel download" {
				if c.jobs.Snapshot().Jobs[0].Status != "running" {
					t.Fatal("interrupted download")
				}
				close(r.release)
				_ = c.jobs.Close()
			}
			if mode == "save failed" {
				if err := os.Remove(filepath.Join(dir, "queue.json")); err != nil {
					t.Fatal(err)
				}
			}
			if mode == "helper failed" || mode == "save failed" {
				if err := c.jobs.SaveSettings(c.jobs.Snapshot().Settings); err != nil {
					t.Fatal(err)
				}
			}
		})
	}
}

func TestInstallWaitsForBothQueues(t *testing.T) {
	c, r, dir, _ := testExit(t)
	startDownload(t, c, r, dir)
	media := startMedia(t, c.tools, dir)
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	result := make(chan error, 1)
	go func() { result <- c.install(ctx, func() error { return nil }) }()
	select {
	case err := <-result:
		t.Fatalf("started during download: %v", err)
	case <-time.After(60 * time.Millisecond):
	}
	close(r.release)
	select {
	case err := <-result:
		t.Fatalf("started during media processing: %v", err)
	case <-time.After(450 * time.Millisecond):
	}
	media <- nil
	if err := <-result; err != nil {
		t.Fatal(err)
	}
	if !c.busy.Load() || !c.tools.shuttingDwn {
		t.Fatal("new work allowed after handoff")
	}
}
