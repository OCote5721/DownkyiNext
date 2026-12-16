package download

import "testing"

func TestNamePreview(t *testing.T) {
	for _, tc := range []struct{ pattern, content, container, want string }{
		{"", "both", "mkv", "[BV1xx411c7mD] 旅行日记 - P2 海边日出.mkv"},
		{" {number}/{part} ", "video", "mp4", "2_海边日出.mp4"},
		{"{av}-{cid}", "audio", "mp4", "123456-987654.m4a"},
		{"{title}", "attachments", "mkv", "旅行日记"},
	} {
		if got := PreviewName(tc.pattern, tc.content, tc.container); got != tc.want {
			t.Errorf("PreviewName(%q,%q,%q) = %q, want %q", tc.pattern, tc.content, tc.container, got, tc.want)
		}
	}
}
