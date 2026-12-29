package queue

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"downkyinext.local/app/download"
)

func TestDiagnosticsAllowlist(t *testing.T) {
	const private = "PRIVATE_MARKER"
	q := Open(t.TempDir(), nil)
	q.state.Settings.Network = download.Network{ProxyURL: "http://" + private, UserAgent: private, SpeedKiB: 64}
	q.state.Settings.Directory = "/Users/" + private
	q.state.Settings.External.Secret = private
	q.state.Error = private
	q.state.Jobs = []Job{{Status: Failed, Title: private, ID: private, Stage: private, Error: private, Work: private,
		Request: download.Request{Input: "https://example.test/?token=" + private}}, {Status: private}}
	for range 110 {
		q.RecordOperation("preview", errors.New("Cookie: "+private))
	}
	q.RecordOperation(private, nil)
	q.RecordOperation("playback", &os.PathError{Op: "read", Path: private, Err: os.ErrPermission})
	report := q.Diagnostics()
	data, err := json.Marshal(report)
	if err != nil || strings.Contains(string(data), private) || len(report.Events) != 100 || report.Events[99].Failure != "permission" ||
		report.Events[98].Action != "preview" || !report.Proxy || !report.StorageError || report.LimitKiB != 64 || report.Counts[Failed] != 1 {
		t.Fatalf("unsafe or invalid report: %s %v", data, err)
	}
}

func TestDiagnosticLifecycle(t *testing.T) {
	profile := t.TempDir()
	q := Open(profile, testRunner(func(_ context.Context, _ download.Request, _ string, report func(download.Progress)) (download.Result, error) {
		report(download.Progress{Stage: "downloading"})
		report(download.Progress{Stage: "downloading", Bytes: 12})
		return download.Result{}, context.DeadlineExceeded
	}))
	defer q.Close()
	v := download.Video{AID: 1, Title: "private", Parts: []download.Part{{CID: 5, Page: 1}}}
	if _, err := q.Enqueue(v, "av1", t.TempDir(), []int{1}, nil, false); err != nil {
		t.Fatal(err)
	}
	q.finished.Wait()
	d := q.Diagnostics()
	if len(d.Events) != 3 || d.Events[0].Run != 1 || d.Events[1].Action != "downloading" || d.Events[2].Action != Failed ||
		d.Events[2].Failure != "timeout" || d.Events[2].Run != 1 || d.Events[2].At.IsZero() {
		t.Fatalf("%+v", d)
	}
	if len(Open(profile, nil).Diagnostics().Events) != 0 {
		t.Fatal("event history should not persist")
	}
}

func TestNewPreferencesUpgrade(t *testing.T) {
	profile := t.TempDir()
	path := filepath.Join(profile, "queue.json")
	if err := os.WriteFile(path, []byte(`{"settings":{"network":{"userAgent":"old"}},"jobs":[]}`), 0600); err != nil {
		t.Fatal(err)
	}
	q := Open(profile, nil)
	snap := q.Snapshot()
	settings := snap.Settings
	if snap.Error != "" || settings.DownloadNotifications || !settings.ShowSystemProgress || !settings.AutoUpdateCheck || settings.Network.SpeedKiB != 0 || settings.Network.UserAgent != "old" {
		t.Fatal("old settings not preserved", snap.Error)
	}
	settings.AutoUpdateCheck = false
	settings.ShowSystemProgress = false
	settings.Network.SpeedKiB = 256
	if err := q.SaveSettings(settings); err != nil {
		t.Fatal(err)
	}
	restored := Open(profile, nil).Snapshot()
	if restored.Error != "" || restored.Settings.AutoUpdateCheck || restored.Settings.ShowSystemProgress || restored.Settings.Network.SpeedKiB != 256 {
		t.Fatal("preferences did not persist")
	}
}
