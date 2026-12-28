package main

/*
#include <stdint.h>
void beginDownKyiUpdate(void*, uintptr_t, int);
void advanceDownKyiUpdate(uintptr_t, int64_t, int64_t, int);
void finishDownKyiUpdate(uintptr_t);
*/
import "C"

import (
	"context"
	"fmt"
	"runtime/cgo"

	"github.com/wailsapp/wails/v3/pkg/application"
)

// Unlike a destructive action, Return activates the update's primary button.
func (s *DesktopService) updateAlert(title, message, primary, cancel, alternative string) int {
	return s.presentAlert(title, message, primary, cancel, alternative, true, true)
}

// PresentUpdate keeps the Vue modal guard active while AppKit owns the sheets.
// Only use metadata from the last successful release check.
func (s *DesktopService) PresentUpdate(ctx context.Context, tag string) bool {
	s.updates.mu.Lock()
	info := s.updates.info
	s.updates.mu.Unlock()
	if tag == "" || info.Tag != tag {
		return false
	}

	title, detail, confirm, alternative := updatePrompt(info)
	for ctx.Err() == nil {
		action := s.updateAlert(title, detail, confirm, "稍后", alternative)
		if action == 0 {
			return true
		}
		if action == 2 || len(info.Packages) == 0 {
			for s.app.Browser.OpenURL(releasesPage+"/tag/"+tag) != nil {
				if s.updateAlert("无法打开 GitHub 发布页", "请检查默认浏览器后重试。", "重试", "关闭", "") != 1 {
					break
				}
			}
			return true
		}

		saved, err := s.downloadUpdate(ctx, tag, info.Packages[0].Name, s.beginUpdateProgress)
		if err != nil {
			title, detail, confirm = "下载更新失败", err.Error(), "重试"
			continue
		}
		if !saved || ctx.Err() != nil {
			return true
		}
		if info.Installable && !info.Preview {
			s.presentInstall(ctx)
			return true
		}
		message := "已通过 SHA-256 校验。\n\n按住 ⌘Q 退出 DownKyi Next，解压 ZIP 并替换原应用。默认位置的设置、登录状态和下载记录会保留。"
		if info.Preview {
			message = "已通过 SHA-256 校验。测试已完成，请勿安装旧版。\n\n正式更新时，按住 ⌘Q 退出应用，再解压 ZIP 并替换原应用。"
		}
		for s.updateAlert("更新包已下载", message, "打开所在文件夹", "关闭", "") == 1 {
			if s.RevealUpdate() == nil {
				break
			}
			message = "无法定位更新包，请检查文件是否已移动或删除。"
		}
		return true
	}
	return true
}

func updatePrompt(info UpdateInfo) (title, detail, confirm, alternative string) {
	title = "发现新版本 " + info.Tag
	if info.Preview {
		title = "更新测试 " + info.Tag
	}
	if len(info.Packages) == 0 {
		return title, "未找到适用于本机且附有 SHA-256 的更新包，请前往 GitHub 查看。", "前往 GitHub", ""
	}
	pkg := info.Packages[0]
	detail = pkg.Name
	if pkg.Size > 0 {
		detail += fmt.Sprintf("（%.1f MB）", float64(pkg.Size)/1e6)
	}
	if info.Preview {
		detail += "\n\n本次将下载已发布的旧版，仅用于测试。下载后自动校验 SHA-256，请勿安装。"
	} else if info.Installable {
		detail += "\n\n下载并校验 SHA-256 后，可选择安装并重启或另存 ZIP。"
	} else {
		detail += "\n\n下载后自动校验 SHA-256，需手动安装。"
	}
	return title, detail, "下载更新包", "查看 GitHub 发布页"
}

func (s *DesktopService) beginUpdateProgress(cancel context.CancelFunc) (updateProgress, func()) {
	return s.beginUpdateSheet(cancel, 0)
}

func (s *DesktopService) presentInstall(ctx context.Context) {
	message := "已通过 SHA-256 校验。安装会等待下载和工具箱任务结束，保存队列后重启应用。"
	for ctx.Err() == nil {
		switch s.updateAlert("更新已就绪", message, "安装并重启", "稍后", "另存 ZIP…") {
		case 1:
			err := s.installUpdate(ctx, func(cancel context.CancelFunc) func() {
				_, finish := s.beginUpdateSheet(cancel, 1)
				return finish
			})
			if err == nil {
				return
			}
			message = err.Error()
		case 2:
			ok, err := s.ExportUpdate()
			if err != nil {
				message = err.Error()
				continue
			}
			if ok {
				_ = s.RevealUpdate()
				return
			}
		default:
			return
		}
	}
}

func (s *DesktopService) beginUpdateSheet(cancel context.CancelFunc, install C.int) (updateProgress, func()) {
	result := make(chan int, 1)
	handle := cgo.NewHandle(result)
	id := C.uintptr_t(handle)
	done := make(chan struct{})
	application.InvokeSync(func() { C.beginDownKyiUpdate(s.window.NativeWindow(), id, install) })
	go func() {
		if <-result == 0 {
			cancel()
		}
		handle.Delete()
		close(done)
	}()
	progress := func(received, total int64, verifying bool) {
		var verify C.int
		if verifying {
			verify = 1
		}
		application.InvokeAsync(func() { C.advanceDownKyiUpdate(id, C.int64_t(received), C.int64_t(total), verify) })
	}
	finish := func() {
		application.InvokeAsync(func() { C.finishDownKyiUpdate(id) })
		// Wait for the sheet to detach before offering retry or revealing the ZIP.
		select {
		case <-done:
		case <-s.app.Context().Done():
		}
	}
	return progress, finish
}
