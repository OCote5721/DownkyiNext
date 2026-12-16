//go:build !windows

package queue

import (
	"os"
	"path/filepath"
)

func DefaultDownloadsDirectory() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Downloads")
}
