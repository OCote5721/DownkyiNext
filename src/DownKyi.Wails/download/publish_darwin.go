package download

import (
	"errors"
	"fmt"
	"golang.org/x/sys/unix"
	"os"
	"syscall"
)

func moveExclusive(from, to string) error {
	return unix.RenamexNp(from, to, unix.RENAME_EXCL)
}

func fileID(path string) (string, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() || info.Size() <= 0 {
		return "", errors.New("无效的成品文件")
	}
	stat := info.Sys().(*syscall.Stat_t)
	volume := volumeID(path)
	if volume == "" {
		volume = fmt.Sprint(stat.Dev)
	}
	return fmt.Sprintf("%s:%d:%d:%d:%d:%d", volume, stat.Ino, stat.Birthtimespec.Sec, stat.Birthtimespec.Nsec, info.Size(), info.ModTime().UnixNano()), nil
}
