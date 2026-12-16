//go:build darwin && !cgo

package download

func volumeID(string) string { return "" }
