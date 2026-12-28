// Package winupdate restricts portable Windows updates to the files shipped
// by DownKyi Next. The rest of the installation directory belongs to the user.
package winupdate

import (
	"archive/zip"
	"crypto/sha256"
	"debug/pe"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"regexp"
	"slices"
	"strings"
)

const Program = "DownKyiNext.exe"
const Prefix = ".downkyi-update-"
const ReadyEnv = "DOWNKYI_UPDATE_SLOT"

var Slot = regexp.MustCompile("^\\.downkyi-update-[0-9]+$")
var libraries = []string{"avcodec", "avformat", "avfilter", "avutil", "swresample", "swscale"}
var dll = regexp.MustCompile("^tools/(" + strings.Join(libraries, "|") + ")-[0-9]{1,3}\\.dll$")
var mediaFiles = []string{
	"tools/ffmpeg.exe", "tools/ffprobe.exe", "tools/FFmpeg-info/build.sh", "tools/FFmpeg-info/COPYING.LGPLv2.1",
	"tools/FFmpeg-info/LICENSE.md", "tools/FFmpeg-info/SOURCE.txt",
}
var ErrArch = errors.New("更新包中的 Windows 主程序缺失或架构不匹配，请前往 GitHub 查看")
var ErrLayout = errors.New("更新包文件布局与当前版本不兼容，请手动安装")

// CheckArch caps the PE header offset even for a compressed input.
func CheckArch(name string, archive *zip.Reader) error {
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
		if strings.EqualFold(f.Name, Program) {
			if exe != nil || !f.Mode().IsRegular() {
				return ErrArch
			}
			exe = f
		}
	}
	if exe == nil {
		return ErrArch
	}
	r, err := exe.Open()
	if err != nil {
		return ErrArch
	}
	defer r.Close()
	var dos [64]byte
	if _, err = io.ReadFull(r, dos[:]); err != nil || string(dos[:2]) != "MZ" {
		return ErrArch
	}
	offset := int64(binary.LittleEndian.Uint32(dos[60:]))
	if offset < 64 || offset > 1<<20 {
		return ErrArch
	}
	if _, err = io.CopyN(io.Discard, r, offset-64); err != nil {
		return ErrArch
	}
	var header [6]byte
	if _, err = io.ReadFull(r, header[:]); err != nil || string(header[:4]) != "PE\x00\x00" || binary.LittleEndian.Uint16(header[4:]) != want {
		return ErrArch
	}
	return nil
}

func allowed(name string, full bool) bool {
	if name == Program || name == "LICENSE" {
		return true
	}
	if !full {
		return false
	}
	return slices.Contains(mediaFiles, name) || dll.MatchString(name)
}

// Stage verifies the bytes read by the helper itself. Only write into a new
// directory and finish all decompression before asking the parent to quit.
func Stage(work *os.Root, src io.ReaderAt, size int64, digest, arch string, full bool) ([]string, error) {
	if size <= 0 || size > 512<<20 || (arch != "amd64" && arch != "arm64") || full && arch != "amd64" {
		return nil, ErrLayout
	}
	h := sha256.New()
	if _, err := io.Copy(h, io.NewSectionReader(src, 0, size)); err != nil || fmt.Sprintf("sha256:%x", h.Sum(nil)) != digest {
		return nil, errors.New("更新包 SHA-256 校验失败")
	}
	z, err := zip.NewReader(src, size)
	if err != nil || len(z.File) > 40 {
		return nil, ErrLayout
	}
	if err := CheckArch("-windows-"+arch+".zip", z); err != nil {
		return nil, err
	}
	if err := work.Mkdir("new", 0700); err != nil {
		return nil, err
	}
	seen := map[string]bool{}
	var files []string
	remaining := int64(1 << 30)
	for _, f := range z.File {
		name := f.Name
		if full && (name == "tools/" || name == "tools/FFmpeg-info/") && f.Mode().IsDir() {
			continue
		}
		if !allowed(name, full) || seen[name] || !f.Mode().IsRegular() || f.UncompressedSize64 == 0 || f.UncompressedSize64 > uint64(remaining) {
			return nil, ErrLayout
		}
		if match := dll.FindStringSubmatch(name); match != nil {
			if seen[match[1]] {
				return nil, ErrLayout
			}
			seen[match[1]] = true
		}
		seen[name] = true
		remaining -= int64(f.UncompressedSize64)
		if err := extract(work, f); err != nil {
			return nil, err
		}
		if name != Program {
			files = append(files, name)
		}
	}
	if !seen[Program] || !seen["LICENSE"] {
		return nil, ErrLayout
	}
	if full {
		for _, name := range slices.Concat(libraries, mediaFiles) {
			if !seen[name] {
				return nil, ErrLayout
			}
		}
	}
	return append(files, Program), nil
}

func extract(work *os.Root, f *zip.File) error {
	r, err := f.Open()
	if err != nil {
		return err
	}
	defer r.Close()
	name := "new/" + f.Name
	if err := work.MkdirAll(path.Dir(name), 0700); err != nil {
		return err
	}
	out, err := work.OpenFile(name, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	n, err := io.Copy(out, io.LimitReader(r, int64(f.UncompressedSize64)+1))
	if err == nil {
		err = out.Sync()
	}
	closeErr := out.Close()
	if err != nil || n != int64(f.UncompressedSize64) {
		return ErrLayout
	}
	return closeErr
}

// Request is sent over a private stdin pipe. It cannot specify an install target.
type Request struct {
	Path   string
	Digest string
	Full   bool
}
