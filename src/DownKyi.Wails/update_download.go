package main

import (
	"archive/zip"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"
)

type updateSession struct {
	mu         sync.Mutex
	info       UpdateInfo
	cancel     context.CancelFunc
	done       chan struct{}
	saved      string
	pending    pendingUpdate
	stopped    bool
	installing bool
}

func (u *updateSession) stop() {
	u.mu.Lock()
	u.stopped = true
	done := u.done
	// Restart requests shutdown synchronously on macOS. The helper has
	// already staged its own copy, so do not wait for that call to return.
	if u.installing {
		done = nil
	}
	if u.cancel != nil {
		u.cancel()
	}
	u.mu.Unlock()
	if done != nil {
		select {
		case <-done:
		case <-time.After(2 * time.Second):
			return
		}
	}
	u.mu.Lock()
	u.pending.remove()
	u.mu.Unlock()
}

func (s *DesktopService) CancelUpdateDownload() {
	u := &s.updates
	u.mu.Lock()
	defer u.mu.Unlock()
	if u.cancel != nil {
		u.cancel()
	}
}

func (s *DesktopService) RevealUpdate() error {
	u := &s.updates
	u.mu.Lock()
	path := u.saved
	u.mu.Unlock()
	if info, err := os.Stat(path); err != nil || !info.Mode().IsRegular() {
		return errors.New("未找到已保存的更新包")
	}
	return s.app.Env.OpenFileManager(path, true)
}

type updateProgress func(received, total int64, verifying bool)
type beginProgress func(context.CancelFunc) (updateProgress, func())

func (s *DesktopService) DownloadUpdate(ctx context.Context, tag, name string) (bool, error) {
	return s.downloadUpdate(ctx, tag, name, func(context.CancelFunc) (updateProgress, func()) {
		return func(received, total int64, verifying bool) {
			s.app.Event.Emit("updates:progress", map[string]any{"received": received, "total": total, "verifying": verifying})
		}, func() {}
	})
}

func (s *DesktopService) downloadUpdate(ctx context.Context, tag, name string, begin beginProgress) (bool, error) {
	u := &s.updates
	u.mu.Lock()
	if u.cancel != nil || u.stopped {
		u.mu.Unlock()
		return false, errors.New("已有更新包正在下载")
	}
	var pkg UpdatePackage
	if u.info.Tag == tag {
		for _, a := range u.info.Packages {
			if a.Name == name {
				pkg = a
				break
			}
		}
	}
	if pkg.Name == "" {
		u.mu.Unlock()
		return false, errors.New("更新信息已失效，请重新检查更新")
	}
	automatic := u.info.Installable && !u.info.Preview
	if automatic && u.pending.pkg == pkg && u.pending.tag == tag {
		// A changed cache entry must be downloadable again after a failed install.
		if cachedPackageOK(u.pending) {
			u.mu.Unlock()
			return true, nil
		}
		u.pending.remove()
	}
	ctx, cancel := context.WithCancel(ctx)
	u.cancel = cancel
	u.done = make(chan struct{})
	u.mu.Unlock()
	defer func() {
		cancel()
		u.mu.Lock()
		close(u.done)
		u.cancel = nil
		u.done = nil
		u.mu.Unlock()
	}()

	var path, dir string
	var err error
	if automatic {
		dir, err = os.MkdirTemp("", "downkyi-package-*")
		if err != nil {
			return false, errUpdateWrite
		}
		defer func() {
			if dir != "" {
				_ = os.RemoveAll(dir)
			}
		}()
		path = filepath.Join(dir, pkg.Name)
	} else {
		path, err = s.updateSavePath(pkg.Name)
		if err != nil || path == "" || ctx.Err() != nil {
			return false, err
		}
	}
	progress, finish := begin(cancel)
	err = saveUpdate(ctx, updateClient(), tag, pkg, path, progress)
	finish()
	if err != nil && ctx.Err() != nil {
		return false, nil
	}
	s.jobs.RecordOperation("updates", err)
	if err != nil {
		return false, err
	}
	u.mu.Lock()
	u.pending.remove()
	u.saved = path
	if automatic {
		u.pending = pendingUpdate{tag: tag, pkg: pkg, path: path, dir: dir}
		dir = ""
		u.saved = ""
	}
	u.mu.Unlock()
	return true, nil
}

func updateClient() *http.Client {
	return &http.Client{
		Timeout: 15 * time.Minute,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) > 4 || req.URL.Scheme != "https" || req.URL.User != nil {
				return http.ErrUseLastResponse
			}
			switch req.URL.Host {
			case "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com":
				return nil
			}
			return http.ErrUseLastResponse
		},
	}
}

var errUpdateWrite = errors.New("无法保存更新包，请检查目录权限和可用空间")
var errUpdateDigest = errors.New("SHA-256 校验失败，已丢弃本次下载，请重试")

func saveUpdate(ctx context.Context, client *http.Client, tag string, pkg UpdatePackage, path string, progress updateProgress) error {
	resp, err := releaseRequest(ctx, client, currentBuild, releasesPage+"/download/"+tag+"/"+pkg.Name, "application/octet-stream")
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("下载更新失败（HTTP %d），请重试或前往 GitHub", resp.StatusCode)
	}
	total := resp.ContentLength
	if pkg.Size > 0 {
		total = pkg.Size
	}
	if total > maxUpdateBytes || resp.ContentLength > maxUpdateBytes {
		return errors.New("更新包过大，请前往 GitHub 查看")
	}
	if pkg.Size > 0 && resp.ContentLength > 0 && pkg.Size != resp.ContentLength {
		return errUpdateDigest
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".downkyi-update-*.part")
	if err != nil {
		return errUpdateWrite
	}
	defer os.Remove(f.Name())
	defer f.Close()
	buf := make([]byte, 128<<10)
	var received int64
	last := time.Now()
	progress(0, total, false)
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		n, readErr := resp.Body.Read(buf)
		if n > 0 {
			received += int64(n)
			if received > maxUpdateBytes || total > 0 && received > total {
				return errUpdateDigest
			}
			if _, err = f.Write(buf[:n]); err != nil {
				return errUpdateWrite
			}
			if time.Since(last) >= 100*time.Millisecond {
				progress(received, total, false)
				last = time.Now()
			}
		}
		if readErr == io.EOF {
			break
		}
		if readErr != nil {
			return errors.New("更新包下载中断，请检查网络后重试")
		}
	}
	if received == 0 || total > 0 && received != total {
		return errUpdateDigest
	}
	progress(received, received, true)
	if f.Sync() != nil {
		return errUpdateWrite
	}
	hash := sha256.New()
	if _, err = f.Seek(0, io.SeekStart); err != nil {
		return errUpdateWrite
	}
	if _, err = io.Copy(hash, f); err != nil {
		return errUpdateWrite
	}
	if fmt.Sprintf("sha256:%x", hash.Sum(nil)) != pkg.Digest {
		return errUpdateDigest
	}
	z, err := zip.NewReader(f, received)
	if err != nil || len(z.File) == 0 {
		return errors.New("更新包格式无效，请前往 GitHub 查看")
	}
	if err := checkUpdateArch(pkg.Name, z); err != nil {
		return err
	}
	if f.Close() != nil {
		return errUpdateWrite
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if os.Rename(f.Name(), path) != nil {
		return errUpdateWrite
	}
	return nil
}

func cachedPackageOK(p pendingUpdate) bool {
	st, err := os.Lstat(p.path)
	if err != nil || !st.Mode().IsRegular() || st.Size() > maxUpdateBytes {
		return false
	}
	f, err := os.Open(p.path)
	if err != nil {
		return false
	}
	defer f.Close()
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(f, maxUpdateBytes+1))
	return err == nil && n == st.Size() && fmt.Sprintf("sha256:%x", h.Sum(nil)) == p.pkg.Digest
}
