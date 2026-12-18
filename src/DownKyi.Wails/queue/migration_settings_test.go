package queue

import (
	"os"
	"path/filepath"
	"testing"
)

func TestWindowsPreferenceImportRestart(t *testing.T) {
	for _, tc := range []struct {
		name, data, theme, container, subtitle, danmaku string
	}{
		{"unknown", `{"theme":"future","container":"avi","subtitleFormat":"vtt","saveSubtitle":true,"danmakuFormat":"xml","saveDanmaku":true}`, "system", "mkv", "srt", "ass"},
		{"mixed case", `{"theme":"Dark","container":"MP4","subtitleFormat":"ASS","danmakuFormat":"SRT"}`, "dark", "mp4", "ass", "srt"},
		{"numeric", `{"theme":1,"container":1,"subtitleFormat":2,"danmakuFormat":1}`, "light", "mp4", "srt", "ass"},
		{"configured", `{"configuredAppearance":" LIGHT ","theme":"dark","configuredVideoContainer":"invalid","container":"MP4","configuredSubtitleFormat":"None","saveSubtitle":true}`, "light", "mp4", "none", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			profile, native := t.TempDir(), t.TempDir()
			path := filepath.Join(native, "settings.json")
			if err := os.WriteFile(path, []byte(tc.data), 0600); err != nil {
				t.Fatal(err)
			}
			q := Open(profile, nil)
			if result, err := q.ImportNative(native, "windows"); err != nil || !result.Settings {
				t.Fatalf("import: %+v, %v", result, err)
			}
			if err := q.Close(); err != nil {
				t.Fatal(err)
			}
			reopened := Open(profile, nil)
			snap := reopened.Snapshot()
			if snap.Error != "" {
				t.Fatal(snap.Error)
			}
			s := snap.Settings
			if s.Theme != tc.theme || s.Container != tc.container || s.Attachments.Subtitle != tc.subtitle || s.Attachments.Danmaku != tc.danmaku {
				t.Fatalf("unexpected settings: %q %q %q %q", s.Theme, s.Container, s.Attachments.Subtitle, s.Attachments.Danmaku)
			}
			if data, err := os.ReadFile(path); err != nil || string(data) != tc.data {
				t.Fatal("original preferences changed")
			}
		})
	}
}

func TestInvalidLegacyQueueDoesNotPartiallyImportSettings(t *testing.T) {
	profile, native := t.TempDir(), t.TempDir()
	for name, data := range map[string]string{"settings.json": `{"theme":"dark"}`, "queue.json": `{"rows":[`} {
		if err := os.WriteFile(filepath.Join(native, name), []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	q := Open(profile, nil)
	if _, err := q.ImportNative(native, "windows"); err == nil {
		t.Fatal("expected damaged queue to be rejected")
	}
	if q.Snapshot().Settings.Theme != "system" {
		t.Fatal("failed import changed active preferences")
	}
	if _, err := os.Stat(filepath.Join(profile, "queue.json")); !os.IsNotExist(err) {
		t.Fatalf("unexpected destination after failed import: %v", err)
	}
}
