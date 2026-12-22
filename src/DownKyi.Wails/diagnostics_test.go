package main

import (
	"downkyinext.local/app/queue"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestWriteDiagnostics(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "诊断 日志.json")
	report := diagnosticReport{Build: currentBuild, Queue: queue.Open(t.TempDir(), nil).Diagnostics()}
	if err := writeDiagnostics(path, report); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	var saved diagnosticReport
	if err != nil || json.Unmarshal(data, &saved) != nil || saved.Build != currentBuild {
		t.Fatal("invalid diagnostic file", err)
	}
	if err := writeDiagnostics(dir, report); err == nil {
		t.Fatal("directory should not be replaced")
	}
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 1 {
		t.Fatal("left a temporary file")
	}
}
