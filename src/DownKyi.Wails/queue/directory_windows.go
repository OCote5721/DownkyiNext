package queue

import (
	"os"
	"path/filepath"

	"golang.org/x/sys/windows"
)

func DefaultDownloadsDirectory() string {
	if path, err := windows.KnownFolderPath(windows.FOLDERID_Downloads, 0); err == nil && path != "" {
		return path
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Downloads")
}
