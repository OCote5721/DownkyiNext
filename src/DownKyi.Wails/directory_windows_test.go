package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"downkyinext.local/app/queue"
)

func TestManualSystemDirectoryDoesNotPrompt(t *testing.T) {
	dir := queue.DefaultDownloadsDirectory()
	if info, err := os.Stat(dir); err != nil || !info.IsDir() {
		t.Skip("system downloads directory unavailable")
	}
	for _, path := range []string{dir, filepath.ToSlash(dir), strings.ToUpper(dir) + "\\"} {
		got, err := (&DesktopService{}).ConfirmDownloadDirectory(path)
		if err != nil || got != path {
			t.Fatalf("expected unchanged download directory: %v", err)
		}
	}
}
