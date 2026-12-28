package main

import (
	"archive/zip"
	"context"
	"debug/macho"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"

	"github.com/wailsapp/wails/v3/pkg/updater"
)

// The helper must run before the application reads profiles or opens its queue.
func handleUpdateHelper()   { updater.HandleHelperMode() }
func confirmUpdateStartup() {}

func runningBundle() string {
	exe, err := os.Executable()
	if err != nil || !strings.HasSuffix(exe, ".app/Contents/MacOS/DownKyi Next") {
		return ""
	}
	bundle := filepath.Dir(filepath.Dir(filepath.Dir(exe)))
	// Wails resolves the first .app in the path. Do not replace an enclosing app.
	if strings.Contains(filepath.Dir(bundle), ".app/") || strings.HasSuffix(filepath.Dir(bundle), ".app") {
		return ""
	}
	return bundle
}
func supportsInstall() bool { return runningBundle() != "" }

// Feed Wails exactly the file selected and downloaded by the existing Go
// release service. Wails rehashes it before extracting next to the application.
type localRelease struct{ u *updateSession }

func (localRelease) Name() string { return "downkyi" }
func (l localRelease) Check(context.Context, updater.CheckRequest) (*updater.Release, error) {
	l.u.mu.Lock()
	defer l.u.mu.Unlock()
	p := l.u.pending
	digest, err := hex.DecodeString(strings.TrimPrefix(p.pkg.Digest, "sha256:"))
	if err != nil || len(digest) != 32 {
		return nil, errUpdateDigest
	}
	return &updater.Release{Version: p.tag, Artifact: updater.Artifact{Filename: p.pkg.Name, Size: p.pkg.Size},
		Verification: &updater.Verification{DigestAlgo: "sha256", Digest: digest}}, nil
}

func (l localRelease) Download(ctx context.Context, r *updater.Release, dst io.Writer, _ func(int64, int64)) error {
	l.u.mu.Lock()
	p := l.u.pending
	l.u.mu.Unlock()
	if p.tag != r.Version || p.pkg.Name != r.Artifact.Filename {
		return errInstallExpired
	}
	f, err := os.Open(p.path)
	if err != nil {
		return errInstallExpired
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || st.Size() > maxUpdateBytes {
		return errInstallExpired
	}
	z, err := zip.NewReader(f, st.Size())
	if err != nil {
		return errInstallExpired
	}
	for _, entry := range z.File {
		name := strings.TrimSuffix(entry.Name, "/")
		if !fs.ValidPath(name) || !strings.HasPrefix(entry.Name, "DownKyi Next.app/") || !entry.Mode().IsRegular() && !entry.FileInfo().IsDir() {
			return errors.New("应用包结构异常，请手动安装")
		}
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	_, err = io.Copy(dst, io.NewSectionReader(f, 0, st.Size()))
	return err
}

func validateMacUpdate(ctx context.Context, bundle string, p pendingUpdate) error {
	bad := errors.New("新版应用标识、版本、架构或签名不匹配，已停止安装")
	v, ok := parseRelease(p.tag)
	if !ok || filepath.Base(bundle) != "DownKyi Next.app" {
		return bad
	}
	plist := filepath.Join(bundle, "Contents", "Info.plist")
	for k, want := range map[string]string{
		"CFBundleIdentifier":         "org.downkyi.next.wails",
		"CFBundleExecutable":         "DownKyi Next",
		"CFBundleShortVersionString": fmt.Sprintf("%d.%d.%d", v.major, v.minor, v.patch),
	} {
		b, err := exec.CommandContext(ctx, "/usr/bin/plutil", "-extract", k, "raw", "-o", "-", plist).Output()
		if err != nil || strings.TrimSpace(string(b)) != want {
			return bad
		}
	}
	b, err := exec.CommandContext(ctx, "/usr/bin/plutil", "-extract", "CFBundleVersion", "raw", "-o", "-", plist).Output()
	build, parseErr := strconv.Atoi(strings.TrimSpace(string(b)))
	if err != nil || parseErr != nil || build < 1 || !strings.Contains(p.pkg.Name, fmt.Sprintf("-build%d-macos-", build)) {
		return bad
	}
	binary, err := macho.Open(filepath.Join(bundle, "Contents", "MacOS", "DownKyi Next"))
	if err != nil {
		return bad
	}
	defer binary.Close()
	if binary.Type != macho.TypeExec || runtime.GOARCH == "arm64" && binary.Cpu != macho.CpuArm64 || runtime.GOARCH == "amd64" && binary.Cpu != macho.CpuAmd64 {
		return bad
	}
	if exec.CommandContext(ctx, "/usr/bin/codesign", "--verify", "--deep", "--strict", bundle).Run() != nil {
		return bad
	}
	return nil
}

func (s *DesktopService) startInstaller(ctx context.Context, p pendingUpdate, finish func()) error {
	target := runningBundle()
	if target == "" {
		return errInstallLocation
	}
	if _, err := os.Lstat(target + ".bak"); !errors.Is(err, os.ErrNotExist) {
		return errors.New("应用旁已有同名备份，请先检查备份或手动安装")
	}
	a := s.app.Updater
	if a.State() == updater.StateUnconfigured {
		if err := a.Init(updater.Config{CurrentVersion: currentBuild.Version, Providers: []updater.Provider{localRelease{&s.updates}}, Window: updater.WindowNone}); err != nil {
			return err
		}
	}
	if rel, err := a.Check(ctx); err != nil || rel == nil {
		return errInstallExpired
	}
	if err := a.DownloadAndInstall(ctx); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return errors.New("无法准备更新，请检查应用目录权限、可用空间或另存 ZIP 手动安装")
	}
	staged := a.DownloadedPath()
	handedOff := false
	defer func() {
		if !handedOff && filepath.Base(staged) == "DownKyi Next.app" {
			dir := filepath.Dir(staged)
			if filepath.Dir(dir) == filepath.Dir(target) && strings.HasPrefix(filepath.Base(dir), "wails-update-") {
				_ = os.RemoveAll(dir)
			}
		}
	}()
	if err := validateMacUpdate(ctx, staged, p); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return err
	}
	finish()
	if err := ctx.Err(); err != nil {
		return err
	}
	s.exit.approved.Store(true)
	if err := a.Restart(ctx); err != nil {
		return errors.New("无法启动更新助手，请另存 ZIP 后手动安装")
	}
	handedOff = true
	return nil
}
