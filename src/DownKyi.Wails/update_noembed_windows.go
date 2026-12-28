//go:build !downkyi_updater

package main

// Plain go test / go build does not require generated binaries.
var helperBinary []byte
