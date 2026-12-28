package main

import (
	"archive/zip"

	"downkyinext.local/app/internal/winupdate"
)

var errUpdateArch = winupdate.ErrArch

func checkUpdateArch(name string, archive *zip.Reader) error {
	return winupdate.CheckArch(name, archive)
}
