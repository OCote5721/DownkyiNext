package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"runtime"
	"sync"
	"time"

	"downkyinext.local/app/queue"
	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/services/notifications"
)

type downloadNotifier struct {
	start    func() error
	service  *notifications.NotificationService
	requests chan noticeRequest
	stop     chan struct{}
}

type noticeRequest struct {
	result queue.BatchResult
	done   chan struct{}
}

func newDownloadNotifier(open func()) *downloadNotifier {
	n := &downloadNotifier{service: notifications.New(), requests: make(chan noticeRequest, 8), stop: make(chan struct{})}
	// Do not register a Windows activator, ask for permission or fail app
	// startup for users who have never opted in.
	n.start = sync.OnceValue(func() error {
		err := application.InvokeSyncWithError(func() error {
			return n.service.ServiceStartup(context.Background(), application.ServiceOptions{})
		})
		if err != nil {
			return errors.New("无法启用系统通知，请检查系统设置并重新启动应用")
		}
		n.service.OnNotificationResponse(func(r notifications.NotificationResult) {
			if r.Error == nil && r.Response.ID == "downloads" && (r.Response.ActionIdentifier == notifications.DefaultActionIdentifier || r.Response.ActionIdentifier == "com.apple.UNNotificationDefaultActionIdentifier") {
				application.InvokeAsync(open)
			}
		})
		go n.deliver()
		return nil
	})
	return n
}

// Only called when switching notifications on, never on launch or on completion.
func (s *DesktopService) RequestDownloadNotifications() error {
	n := s.notifier
	if err := n.start(); err != nil {
		return err
	}
	granted, err := n.service.RequestNotificationAuthorization()
	if err != nil || !granted {
		return errors.New("未获通知权限，请在系统设置中允许 DownKyi Next 发送通知")
	}
	return nil
}

func downloadNotice(r queue.BatchResult) notifications.NotificationOptions {
	msg := notifications.NotificationOptions{ID: "downloads", Title: "下载完成", Body: fmt.Sprintf("已保存 %d 项。", r.Completed)}
	if r.Failed > 0 {
		msg.Title = "下载失败"
		msg.Body = fmt.Sprintf("%d 项失败，请在下载队列中查看。", r.Failed)
		if r.Completed > 0 {
			msg.Title = "部分下载失败"
			msg.Body = fmt.Sprintf("已保存 %d 项，%d 项失败。请查看下载队列。", r.Completed, r.Failed)
		}
	}
	return msg
}

func (n *downloadNotifier) deliver() {
	// go-toast initialises WinRT on its first Push. Keep subsequent calls
	// on that thread, separate from the WebView's STA.
	if runtime.GOOS == "windows" {
		runtime.LockOSThread()
	}
	defer n.service.ServiceShutdown()
	for {
		select {
		case <-n.stop:
			return
		case r := <-n.requests:
			if err := n.service.SendNotification(downloadNotice(r.result)); err != nil {
				log.Print("下载系统通知未能发送")
			}
			close(r.done)
		}
	}
}

func (n *downloadNotifier) send(result queue.BatchResult) {
	if n.start() != nil {
		return
	}
	request := noticeRequest{result, make(chan struct{})}
	// Give the OS time to accept the notification before automatic quit.
	// An unavailable notification center must never prevent shutdown.
	timer := time.NewTimer(2 * time.Second)
	defer timer.Stop()
	select {
	case n.requests <- request:
	default:
		return
	}
	select {
	case <-request.done:
	case <-n.stop:
	case <-timer.C:
	}
}
