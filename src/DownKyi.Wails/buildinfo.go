package main

import (
	_ "embed"
	"encoding/json"
)

//go:embed build/version.json
var buildMetadata []byte

type BuildInfo struct {
	Version string `json:"version"`
	Build   int    `json:"build"`
	Channel string `json:"channel"`
}

var currentBuild = func() BuildInfo {
	var build BuildInfo
	if err := json.Unmarshal(buildMetadata, &build); err != nil {
		panic(err)
	}
	return build
}()

// Keep local build details out of diagnostics and update requests.
type AboutInfo struct {
	BuildInfo
	Revision string `json:"revision"`
	BuiltAt  string `json:"builtAt"`
}

var revision, builtAt string // Injected by the linker for DEV only.

func (*DesktopService) BuildInfo() AboutInfo {
	info := AboutInfo{BuildInfo: currentBuild}
	if info.Channel == "DEV" {
		info.Revision, info.BuiltAt = revision, builtAt
	}
	return info
}
