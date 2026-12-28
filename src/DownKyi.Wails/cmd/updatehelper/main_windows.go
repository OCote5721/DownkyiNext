//go:build windows

// Standalone, windowless helper. Does not link Wails or start the download service.
package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"downkyinext.local/app/internal/winupdate"
	"golang.org/x/sys/windows"
)

func main() {
	if err := run(); err != nil {
		fmt.Println("error:", err)
		os.Exit(1)
	}
}

func run() error {
	self, err := os.Executable()
	if err != nil {
		return err
	}
	workDir := filepath.Dir(self)
	slot := filepath.Base(workDir)
	dir := filepath.Dir(workDir)
	if !winupdate.Slot.MatchString(slot) {
		return winupdate.ErrLayout
	}
	// Derive the only allowed target from the running parent, never from a
	// frontend-supplied command line or a writable instruction file.
	parent, err := windows.OpenProcess(windows.SYNCHRONIZE|windows.PROCESS_QUERY_LIMITED_INFORMATION, false, uint32(os.Getppid()))
	if err != nil {
		return err
	}
	defer windows.CloseHandle(parent)
	var path [32768]uint16
	n := uint32(len(path))
	if err = windows.QueryFullProcessImageName(parent, 0, &path[0], &n); err != nil {
		return err
	}
	exe := windows.UTF16ToString(path[:n])
	if !strings.EqualFold(exe, filepath.Join(dir, winupdate.Program)) {
		return winupdate.ErrLayout
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	work, err := root.OpenRoot(slot)
	if err != nil {
		return err
	}
	defer work.Close()
	in := bufio.NewReader(io.LimitReader(os.Stdin, 65536))
	line, err := in.ReadBytes('\n')
	if err != nil {
		return err
	}
	var req winupdate.Request
	if err = json.Unmarshal(line, &req); err != nil {
		return err
	}
	files, err := stage(work, req)
	if err != nil {
		return err
	}
	if err = winupdate.Preflight(root, files); err != nil {
		return err
	}
	fmt.Println("ready")
	// Parent must explicitly commit after staging. A closed pipe is cancellation.
	if line, err := in.ReadString('\n'); err != nil || line != "install\n" {
		return errors.New("未确认更新")
	}
	if status, err := windows.WaitForSingleObject(parent, 30000); err != nil || status != windows.WAIT_OBJECT_0 {
		notify("应用未能退出，原文件未改动。请稍后重试。")
		return nil
	}
	err = winupdate.Apply(root, slot, files, func() error {
		cmd := exec.Command(exe)
		cmd.Dir = dir
		cmd.Env = append(os.Environ(), winupdate.ReadyEnv+"="+slot)
		if err := cmd.Start(); err != nil {
			return err
		}
		exited := make(chan struct{})
		go func() { _ = cmd.Wait(); close(exited) }()
		timer := time.NewTimer(60 * time.Second)
		defer timer.Stop()
		tick := time.NewTicker(150 * time.Millisecond)
		defer tick.Stop()
		for {
			select {
			case <-exited:
				return errors.New("新版未完成启动")
			case <-timer.C:
				return winupdate.ErrUnconfirmed
			case <-tick.C:
				if data, e := work.ReadFile("ready"); e == nil && string(data) == fmt.Sprint(cmd.Process.Pid) {
					return nil
				}
			}
		}
	})
	if errors.Is(err, winupdate.ErrUnconfirmed) || errors.Is(err, winupdate.ErrRecovery) {
		notify("无法确认更新结果，请检查应用。备份保留在\n" + filepath.Join(workDir, "old"))
		return nil
	}
	if err != nil {
		notify("更新未完成，已保留原版本。请检查文件占用或手动安装。")
		cmd := exec.Command(exe)
		cmd.Dir = dir
		cmd.Env = append(os.Environ(), winupdate.ReadyEnv+"="+slot)
		if cmd.Start() != nil {
			notify("请手动重新打开 DownKyi Next。")
			return nil
		}
		for range 100 {
			if _, e := work.Stat("ready"); e == nil {
				break
			}
			time.Sleep(100 * time.Millisecond)
		}
	}
	// Cleanup is confined to this fresh slot. The restarted app removes
	// the running helper after Windows releases its image.
	_ = work.RemoveAll("old")
	_ = work.RemoveAll("new")
	_ = work.Remove("ready")
	return nil
}

func stage(work *os.Root, req winupdate.Request) ([]string, error) {
	// Hold a read-only share while hashing and extracting the very same ZIP.
	name, err := windows.UTF16PtrFromString(req.Path)
	if err != nil {
		return nil, err
	}
	h, err := windows.CreateFile(name, windows.GENERIC_READ, windows.FILE_SHARE_READ, nil, windows.OPEN_EXISTING, windows.FILE_ATTRIBUTE_NORMAL, 0)
	if err != nil {
		return nil, err
	}
	f := os.NewFile(uintptr(h), req.Path)
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return nil, err
	}
	return winupdate.Stage(work, f, st.Size(), req.Digest, runtime.GOARCH, req.Full)
}

func notify(s string) {
	text, _ := windows.UTF16PtrFromString(s)
	title, _ := windows.UTF16PtrFromString("DownKyi Next 更新")
	_, _ = windows.MessageBox(0, text, title, windows.MB_ICONWARNING|windows.MB_OK)
}
