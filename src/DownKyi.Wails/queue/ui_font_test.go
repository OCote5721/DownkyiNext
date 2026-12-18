package queue

import (
	"os"
	"path/filepath"
	"testing"
)

func TestUIFontRestart(t *testing.T) {
	for input, choice := range map[string]string{
		`{"theme":"dark"}`:                    "noto-sans-sc",
		`{"theme":"dark","uiFont":"unknown"}`: "family:Microsoft YaHei UI",
		`{"theme":"dark","uiFont":"family:"}`: "family:思源黑体",
	} {
		dir := t.TempDir()
		data := []byte(`{"settings":` + input + `,"jobs":[]}`)
		if err := os.WriteFile(filepath.Join(dir, "queue.json"), data, 0600); err != nil {
			t.Fatal(err)
		}
		q := Open(dir, nil)
		s := q.Snapshot().Settings
		if s.UIFont != "system" || s.Theme != "dark" {
			t.Fatalf("unexpected fallback: font=%q theme=%q", s.UIFont, s.Theme)
		}
		s.UIFont = choice
		if err := q.SaveSettings(s); err != nil {
			t.Fatal(err)
		}
		if err := q.Close(); err != nil {
			t.Fatal(err)
		}
		reopened := Open(dir, nil)
		got := reopened.Snapshot().Settings
		if got.UIFont != s.UIFont || got.Attachments.Style.Font != s.Attachments.Style.Font {
			t.Fatalf("font settings changed after restart: %q, %q", got.UIFont, got.Attachments.Style.Font)
		}
		if err := reopened.Close(); err != nil {
			t.Fatal(err)
		}
	}
}
