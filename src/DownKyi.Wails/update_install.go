package main

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

var errInstallLocation = errors.New("无法写入应用所在目录，请另存 ZIP 后手动安装")
var errInstallExpired = errors.New("更新包已失效，请重新检查更新")

type pendingUpdate struct {
	tag, path, dir string
	pkg            UpdatePackage
}

func (p *pendingUpdate) remove() {
	if p.dir != "" {
		_ = os.RemoveAll(p.dir)
	}
	*p = pendingUpdate{}
}

func (p pendingUpdate) valid(info UpdateInfo, build BuildInfo) bool {
	if build.Channel == "DEV" || !info.Installable || info.Preview || p.dir == "" || p.tag != info.Tag || p.path != filepath.Join(p.dir, p.pkg.Name) {
		return false
	}
	for _, pkg := range info.Packages {
		if pkg != p.pkg {
			continue
		}
		result, err := availableRelease(build, []githubRelease{{Tag: p.tag, Assets: []UpdatePackage{pkg}}})
		return err == nil && !result.Preview && len(result.Packages) == 1
	}
	return false
}

func (s *DesktopService) updateSavePath(name string) (string, error) {
	path, err := s.app.Dialog.SaveFile().AttachToWindow(s.window).SetFilename(name).AddFilter("ZIP 更新包", "*.zip").PromptForSingleSelection()
	if err != nil {
		return "", errors.New("无法打开保存窗口")
	}
	if path != "" && !strings.EqualFold(filepath.Ext(path), ".zip") {
		return "", errors.New("请使用 .zip 扩展名")
	}
	return path, nil
}

// ExportUpdate keeps a manual install available without a second download.
func (s *DesktopService) ExportUpdate() (bool, error) {
	u := &s.updates
	u.mu.Lock()
	if u.pending.dir == "" || u.cancel != nil || u.stopped {
		u.mu.Unlock()
		return false, errInstallExpired
	}
	p := u.pending
	u.mu.Unlock()
	path, err := s.updateSavePath(p.pkg.Name)
	if err != nil || path == "" {
		return false, err
	}
	if err = exportVerified(p, path); err != nil {
		return false, err
	}
	u.mu.Lock()
	u.saved = path
	u.mu.Unlock()
	return true, nil
}

func exportVerified(p pendingUpdate, path string) error {
	src, err := os.Open(p.path)
	if err != nil {
		return errInstallExpired
	}
	defer src.Close()
	f, err := os.CreateTemp(filepath.Dir(path), ".downkyi-export-*")
	if err != nil {
		return errUpdateWrite
	}
	defer os.Remove(f.Name())
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(f, h), io.LimitReader(src, maxUpdateBytes+1))
	if f.Close() != nil || err != nil {
		return errUpdateWrite
	}
	if n > maxUpdateBytes || fmt.Sprintf("sha256:%x", h.Sum(nil)) != p.pkg.Digest {
		return errUpdateDigest
	}
	if os.Rename(f.Name(), path) != nil {
		return errUpdateWrite
	}
	return nil
}

// InstallUpdate never accepts an arbitrary path, executable or digest from Vue.
func (s *DesktopService) InstallUpdate(ctx context.Context) error {
	return s.installUpdate(ctx, nil)
}

func (s *DesktopService) installUpdate(ctx context.Context, begin func(context.CancelFunc) func()) error {
	u := &s.updates
	u.mu.Lock()
	p := u.pending
	if u.cancel != nil || u.stopped || !p.valid(u.info, currentBuild) || !supportsInstall() {
		u.mu.Unlock()
		return errInstallExpired
	}
	ctx, cancel := context.WithCancel(ctx)
	u.cancel = cancel
	u.done = make(chan struct{})
	u.installing = true
	u.mu.Unlock()
	defer func() {
		cancel()
		u.mu.Lock()
		u.cancel = nil
		u.installing = false
		close(u.done)
		u.done = nil
		u.mu.Unlock()
	}()
	finish := func() {}
	if begin != nil {
		finish = sync.OnceFunc(begin(cancel))
		defer finish()
	}
	err := s.exit.install(ctx, func() error { return s.startInstaller(ctx, p, finish) })
	if errors.Is(err, context.Canceled) {
		return nil
	}
	return err
}

// ConfirmUpdateStartup is called by the main view after loading the queue.
func (*DesktopService) ConfirmUpdateStartup() { go confirmUpdateStartup() }

// Wait without taking ownership of normal queue shutdown or cancelling jobs.
// Once both queues are idle, block new work until handoff or an error.
func (c *exitCoordinator) install(ctx context.Context, start func() error) error {
	if !c.busy.CompareAndSwap(false, true) {
		return errors.New("正在退出，请稍后再试")
	}
	success := false
	defer func() {
		if !success {
			c.approved.Store(false)
			c.resumeTools()
		}
	}()
	ticker := time.NewTicker(400 * time.Millisecond)
	defer ticker.Stop()
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		q := c.tools
		q.mu.Lock()
		idle := !q.running && len(q.pending) == 0
		if idle {
			q.shuttingDwn = true
		}
		q.mu.Unlock()
		if idle {
			closed, err := c.jobs.CloseForUpdate()
			if closed {
				if err == nil {
					err = ctx.Err()
				}
				if err == nil {
					err = start()
				}
				if err != nil {
					c.jobs.Reopen()
					return err
				}
				success = true
				return nil
			}
			if err != nil {
				return err
			}
			q.mu.Lock()
			q.shuttingDwn = false
			q.mu.Unlock()
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-ticker.C:
		}
	}
}
