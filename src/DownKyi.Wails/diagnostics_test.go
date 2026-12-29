package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"downkyinext.local/app/download"
	"downkyinext.local/app/queue"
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

func TestRPCDiagnostics(t *testing.T) {
	s := &DesktopService{jobs: queue.Open(t.TempDir(), nil)}
	for _, tc := range []struct {
		status int
		kind   string
		body   string
	}{
		{503, "http", "PRIVATE"},
		{504, "timeout", "PRIVATE"},
		{400, "aria2", `{"id":"downkyi","error":{"code":1,"message":"PRIVATE"}}`},
		{200, "aria2", `{"id":"downkyi","error":{"code":1,"message":"PRIVATE"}}`},
		{0, "network", ""},
	} {
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.WriteHeader(tc.status)
			io.WriteString(w, tc.body)
		}))
		if tc.status == 0 {
			server.Close()
		}
		_, err := s.TestRPC(t.Context(), download.External{Endpoint: server.URL + "/PRIVATE", Secret: "PRIVATE"})
		server.Close()
		if err == nil {
			t.Fatal("expected RPC failure")
		}
		path := filepath.Join(t.TempDir(), "report.json")
		if err := writeDiagnostics(path, diagnosticReport{Build: currentBuild, Queue: s.jobs.Diagnostics()}); err != nil {
			t.Fatal(err)
		}
		data, err := os.ReadFile(path)
		var saved diagnosticReport
		if err != nil || json.Unmarshal(data, &saved) != nil || len(saved.Queue.Events) == 0 || bytes.Contains(data, []byte("PRIVATE")) || bytes.Contains(data, []byte(server.URL)) {
			t.Fatalf("invalid or unsafe report: %s %v", data, err)
		}
		event := saved.Queue.Events[len(saved.Queue.Events)-1]
		if event.Action != "test-aria2" || event.Source != "aria2-rpc" || event.HTTPStatus != tc.status || event.Failure != tc.kind || event.APICode != nil {
			t.Fatalf("unexpected diagnostic: %+v", event)
		}
	}
}
