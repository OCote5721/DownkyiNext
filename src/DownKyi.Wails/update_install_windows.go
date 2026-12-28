package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"downkyinext.local/app/internal/winupdate"
)

func (s *DesktopService) startInstaller(ctx context.Context, p pendingUpdate, finish func()) error {
	exe, err := os.Executable()
	if err != nil || !strings.EqualFold(filepath.Base(exe), winupdate.Program) || len(helperBinary) == 0 {
		return errors.New("当前程序不支持原位更新，请另存 ZIP 后手动安装")
	}
	dir, err := os.MkdirTemp(filepath.Dir(exe), winupdate.Prefix+"*")
	if err != nil {
		return errInstallLocation
	}
	keep := false
	defer func() {
		if !keep {
			_ = os.RemoveAll(dir)
		}
	}()
	helper := filepath.Join(dir, "Updater.exe")
	if os.WriteFile(helper, helperBinary, 0700) != nil {
		return errInstallLocation
	}
	cmd := exec.Command(helper)
	cmd.Dir = dir
	input, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	defer input.Close()
	output, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	defer output.Close()
	if err = cmd.Start(); err != nil {
		return errors.New("无法启动更新助手，请检查安全软件或手动安装")
	}
	defer func() {
		if !keep {
			_ = cmd.Process.Kill()
			_ = cmd.Wait()
		}
	}()
	req := winupdate.Request{Path: p.path, Digest: p.pkg.Digest, Full: strings.HasSuffix(p.pkg.Name, "-full.zip")}
	if err = json.NewEncoder(input).Encode(req); err != nil {
		return err
	}
	ready := make(chan string, 1)
	go func() { line, _ := bufio.NewReader(output).ReadString('\n'); ready <- strings.TrimSpace(line) }()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(90 * time.Second):
		return errors.New("准备更新超时，请手动安装")
	case line := <-ready:
		if line != "ready" {
			return errors.New("无法准备更新，请检查安装目录权限、磁盘空间及更新包完整性")
		}
	}
	finish()
	if err = ctx.Err(); err != nil {
		return err
	}
	if _, err = io.WriteString(input, "install\n"); err != nil {
		return err
	}
	keep = true
	go func() { _ = cmd.Wait() }()
	s.exit.approved.Store(true)
	go s.app.Quit()
	return nil
}

// Called only after Vue has read the initial queue and mounted the main view.
func confirmUpdateStartup() {
	slot := os.Getenv(winupdate.ReadyEnv)
	if !winupdate.Slot.MatchString(slot) {
		return
	}
	_ = os.Unsetenv(winupdate.ReadyEnv)
	exe, err := os.Executable()
	if err != nil {
		return
	}
	dir := filepath.Join(filepath.Dir(exe), slot)
	if st, err := os.Lstat(dir); err != nil || !st.IsDir() {
		return
	}
	work, err := os.OpenRoot(dir)
	if err != nil {
		return
	}
	defer work.Close()
	f, err := work.OpenFile("ready", os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return
	}
	_, err = fmt.Fprint(f, os.Getpid())
	if f.Close() != nil || err != nil {
		return
	}
	for range 120 {
		time.Sleep(500 * time.Millisecond)
		if _, err := work.Stat("ready"); errors.Is(err, os.ErrNotExist) && work.Remove("Updater.exe") == nil {
			_ = work.Close()
			_ = os.Remove(dir)
			return
		}
	}
}

func handleUpdateHelper() {}
func supportsInstall() bool {
	exe, err := os.Executable()
	return err == nil && len(helperBinary) != 0 && strings.EqualFold(filepath.Base(exe), winupdate.Program)
}
