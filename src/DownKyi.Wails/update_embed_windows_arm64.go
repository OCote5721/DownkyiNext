//go:build downkyi_updater

package main

import _ "embed"

//go:embed build/windows/helper-arm64.exe
var helperBinary []byte
