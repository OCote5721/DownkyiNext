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

func (*DesktopService) BuildInfo() BuildInfo {
	return currentBuild
}
