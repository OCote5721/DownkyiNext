package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestAboutBuildDetails(t *testing.T) {
	original, rev, timestamp := currentBuild, revision, builtAt
	t.Cleanup(func() { currentBuild, revision, builtAt = original, rev, timestamp })
	revision, builtAt = "abcdef1-dirty", "2026-12-22T10:00:00Z"
	for _, channel := range []string{"DEV", "BETA", "RELEASE"} {
		currentBuild.Channel = channel
		info := new(DesktopService).BuildInfo()
		if info.BuildInfo != currentBuild {
			t.Fatal("unexpected build metadata")
		}
		if channel == "DEV" {
			if info.Revision != revision || info.BuiltAt != builtAt {
				t.Fatal("missing DEV details")
			}
		} else if info.Revision != "" || info.BuiltAt != "" {
			t.Fatalf("unexpected build details in %s", channel)
		}
	}
	data, err := json.Marshal(currentBuild)
	if err != nil || strings.Contains(string(data), "builtAt") || strings.Contains(string(data), "revision") {
		t.Fatalf("unexpected diagnostic metadata: %s, %v", data, err)
	}
}
