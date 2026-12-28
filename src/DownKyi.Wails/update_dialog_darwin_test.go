package main

import (
	"strings"
	"testing"
)

func TestMacUpdatePrompt(t *testing.T) {
	info := UpdateInfo{Tag: "0.1.0-beta"}
	_, detail, primary, alt := updatePrompt(info)
	if primary != "前往 GitHub" || alt != "" || !strings.Contains(detail, "SHA-256") {
		t.Fatal("missing digest must not offer download")
	}
	info.Packages = []UpdatePackage{{Name: "DownKyiNext-0.1.0-beta-build50-macos-arm64.zip", Size: 9143269}}
	title, detail, primary, alt := updatePrompt(info)
	if title != "发现新版本 "+info.Tag || !strings.Contains(detail, info.Packages[0].Name) || !strings.Contains(detail, "9.1 MB") || primary != "下载更新包" || alt != "查看 GitHub 发布页" {
		t.Fatalf("unexpected update prompt %q %q %q %q", title, detail, primary, alt)
	}
	info.Installable = true
	_, detail, _, _ = updatePrompt(info)
	if !strings.Contains(detail, "安装并重启") || !strings.Contains(detail, "另存 ZIP") {
		t.Fatal(detail)
	}
	info.Preview = true
	info.Packages[0].Size = 0
	title, detail, _, _ = updatePrompt(info)
	if !strings.Contains(title, "更新测试") || !strings.Contains(detail, "请勿安装") || strings.Contains(detail, "0.0 MB") {
		t.Fatalf("unexpected test prompt %q %q", title, detail)
	}
}
