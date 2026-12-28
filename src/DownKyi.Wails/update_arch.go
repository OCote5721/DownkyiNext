package main

import (
	"archive/zip"
	"debug/pe"
	"encoding/binary"
	"errors"
	"io"
	"strings"
)

var errUpdateArch = errors.New("更新包中的 Windows 主程序缺失或架构不匹配，请前往 GitHub 查看")

// matchPackages has already selected the running architecture. Check that the
// attachment really contains that build before replacing an existing file.
func checkUpdateArch(name string, archive *zip.Reader) error {
	var want uint16
	switch {
	case strings.HasSuffix(name, "-windows-arm64.zip"):
		want = pe.IMAGE_FILE_MACHINE_ARM64
	case strings.HasSuffix(name, "-windows-amd64.zip"), strings.HasSuffix(name, "-windows-amd64-full.zip"):
		want = pe.IMAGE_FILE_MACHINE_AMD64
	default:
		return nil
	}

	var exe *zip.File
	for _, f := range archive.File {
		if strings.EqualFold(f.Name, "DownKyiNext.exe") {
			if exe != nil || !f.Mode().IsRegular() {
				return errUpdateArch
			}
			exe = f
		}
	}
	if exe == nil {
		return errUpdateArch
	}
	r, err := exe.Open()
	if err != nil {
		return errUpdateArch
	}
	defer r.Close()
	// Read only the DOS header and the start of the PE/COFF header. Cap
	// the offset so a malformed header cannot force a large decompression.
	var dos [64]byte
	if _, err := io.ReadFull(r, dos[:]); err != nil || string(dos[:2]) != "MZ" {
		return errUpdateArch
	}
	offset := int64(binary.LittleEndian.Uint32(dos[60:]))
	if offset < 64 || offset > 1<<20 {
		return errUpdateArch
	}
	if _, err := io.CopyN(io.Discard, r, offset-64); err != nil {
		return errUpdateArch
	}
	var header [6]byte
	if _, err := io.ReadFull(r, header[:]); err != nil || string(header[:4]) != "PE\x00\x00" ||
		binary.LittleEndian.Uint16(header[4:]) != want {
		return errUpdateArch
	}
	return nil
}
