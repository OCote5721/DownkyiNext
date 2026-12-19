package download

import (
	"os"
	"path/filepath"
	"testing"
)

func TestNamePreview(t *testing.T) {
	for _, tc := range []struct{ pattern, content, container, want string }{
		{"", "both", "mkv", "[ep289987] 犬夜叉 - P2 抢夺四魂之玉的妖怪.mkv"},
		{" {number}/{part} ", "video", "mp4", "2_抢夺四魂之玉的妖怪.mp4"},
		{"{bv}-{av}-{cid}", "audio", "mp4", "BV18Q4y1v7Ra-719339486-126446040.m4a"},
		{"{title}", "attachments", "mkv", "犬夜叉"},
	} {
		if got := PreviewName(tc.pattern, tc.content, tc.container); got != tc.want {
			t.Errorf("PreviewName(%q,%q,%q) = %q, want %q", tc.pattern, tc.content, tc.container, got, tc.want)
		}
	}
}

func TestEpisodeNameCompatibility(t *testing.T) {
	part := Part{Page: 2, Episode: 11, Title: "2 · 示例", AID: 42, BVID: "BV18Q4y1v7Ra"}
	v := Video{Kind: "season", Title: "剧集", Parts: []Part{{Page: 1}, part}}
	for _, old := range []string{"[ep11] 剧集 - P2 2 · 示例 (2).mkv", "0-2 · 示例.mp4"} {
		dir := t.TempDir()
		if err := os.WriteFile(filepath.Join(dir, old), nil, 0600); err != nil {
			t.Fatal(err)
		}
		got, err := ExistingParts(v, dir, "{av}-{part}", []int{2})
		if err != nil || len(got) != 1 || got[0] != 2 {
			t.Fatalf("missed legacy name %q: %v %v", old, got, err)
		}
	}
	for _, title := range []string{"SP · 特别篇", "12 · 不同集号", "2 次旅行"} {
		part.Title = title
		if got := outputNameFor(v, part, "{part}"); got != title {
			t.Fatalf("changed %q to %q", title, got)
		}
	}
}
