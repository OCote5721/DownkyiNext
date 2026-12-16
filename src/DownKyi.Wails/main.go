package main

import (
	"crypto/sha256"
	_ "embed"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"runtime"
	"sync/atomic"

	"downkyinext.local/app/download"
	"downkyinext.local/app/queue"
	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/events"
)

//go:embed build/windows/DownKyi.ico
var appIcon []byte

func main() {
	config, err := os.UserConfigDir()
	if err != nil {
		log.Fatal(err)
	}
	profile := filepath.Join(config, "DownKyiNext.Wails")
	if override := os.Getenv("DOWNKYI_WAILS_PROFILE"); filepath.IsAbs(override) {
		profile = filepath.Clean(override)
	}
	profileID := sha256.Sum256([]byte(profile))
	downloads := download.New()
	if err := downloads.LoadSession(profile); err != nil {
		log.Printf("读取登录会话：%v", err)
	}
	jobs := queue.Open(profile, downloads)
	downloads.ConfigureNetwork(jobs.Snapshot().Settings.Network)
	desktop := &DesktopService{downloads: downloads, jobs: jobs, profile: profile}
	var window *application.WebviewWindow
	var quitAnyway atomic.Bool
	showWindow := func() {
		if window != nil {
			window.Show()
			window.Focus()
			desktop.app.Event.Emit("queue:check-files")
		}
	}
	var icon []byte
	if runtime.GOOS != "darwin" {
		icon = appIcon
	}
	app := application.New(application.Options{
		Name: "DownKyi Next", Description: "B 站下载工具", Icon: icon,
		Services: []application.Service{
			application.NewService(&PreviewService{downloads: downloads}),
			application.NewService(desktop),
		},
		Assets:  application.AssetOptions{Handler: application.AssetFileServerFS(assets)},
		Windows: application.WindowsOptions{DisableQuitOnLastWindowClosed: true},
		SingleInstance: &application.SingleInstanceOptions{
			UniqueID: fmt.Sprintf("org.downkyi.next.wails.profile%x", profileID[:8]), OnSecondInstanceLaunch: func(application.SecondInstanceData) { showWindow() },
		},
		ShouldQuit: func() bool {
			if quitAnyway.Load() {
				return true
			}
			if err := jobs.Close(); err != nil {
				jobs.Reopen()
				go func() {
					dialog := desktop.app.Dialog.Warning().SetTitle("无法保存下载队列").SetMessage(err.Error())
					dialog.AddButton("重试").SetAsDefault().OnClick(func() { go desktop.app.Quit() })
					dialog.AddButton("留在应用").SetAsCancel().OnClick(showWindow)
					dialog.AddButton("仍然退出").OnClick(func() { quitAnyway.Store(true); go desktop.app.Quit() })
					dialog.Show()
				}()
				return false
			}
			return true
		},
	})
	window = app.Window.NewWithOptions(application.WebviewWindowOptions{
		Title: "DownKyi Next", Width: 780, Height: 560, MinWidth: 610, MinHeight: 420,
		URL: "/", Frameless: runtime.GOOS == "windows",
		Mac:              application.MacWindow{TitleBar: application.MacTitleBarHiddenInset},
		BackgroundColour: application.NewRGB(34, 33, 32),
	})
	desktop.app, desktop.window = app, window
	downloads.SetOnAccountExpired(func() { app.Event.Emit("account:changed") })
	jobs.SetOnChange(func() { app.Event.Emit("downloads:changed") })
	jobs.SetOnDrained(app.Quit)
	window.OnWindowEvent(events.Common.WindowFocus, func(*application.WindowEvent) {
		app.Event.Emit("queue:check-files")
	})
	window.RegisterHook(events.Common.WindowClosing, func(event *application.WindowEvent) {
		event.Cancel()
		window.Hide()
	})
	if runtime.GOOS == "darwin" {
		more := app.ContextMenu.New()
		more.Add("B 站账号").OnClick(func(*application.Context) { app.Event.Emit("navigation:open", "account") })
		more.Add("工具箱").OnClick(func(*application.Context) { app.Event.Emit("navigation:open", "tools") })
		more.AddSeparator()
		more.Add("退出 DownKyi Next").OnClick(func(*application.Context) { app.Quit() })
		app.ContextMenu.Add("toolbar-more", more)

		menu := app.NewMenu()
		applicationMenu := menu.AddSubmenu("DownKyi Next")
		applicationMenu.Add("隐藏 DownKyi Next").SetAccelerator("CmdOrCtrl+h").SetRole(application.Hide)
		applicationMenu.Add("退出 DownKyi Next").OnClick(func(*application.Context) { app.Quit() })
		fileMenu := menu.AddSubmenu("文件")
		fileMenu.Add("显示主窗口").OnClick(func(*application.Context) { showWindow() })
		fileMenu.Add("关闭窗口").OnClick(func(*application.Context) { window.Hide() })
		editMenu := menu.AddSubmenu("编辑")
		editMenu.AddRole(application.Undo).AddRole(application.Redo)
		editMenu.AddRole(application.Cut).AddRole(application.Copy).AddRole(application.Paste).AddRole(application.SelectAll)
		app.Menu.SetApplicationMenu(menu)
		app.Event.OnApplicationEvent(events.Mac.ApplicationDidBecomeActive, func(*application.ApplicationEvent) {
			app.Event.Emit("queue:check-files")
		})
		app.Event.OnApplicationEvent(events.Mac.ApplicationShouldHandleReopen, func(*application.ApplicationEvent) { showWindow() })
	} else if runtime.GOOS == "windows" {
		menu := app.NewMenu()
		menu.Add("显示主窗口").OnClick(func(*application.Context) { showWindow() })
		menu.Add("退出").OnClick(func(*application.Context) { app.Quit() })
		tray := app.SystemTray.New().SetIcon(appIcon).SetMenu(menu).OnClick(showWindow)
		tray.SetTooltip("DownKyi Next")
	}
	if err := app.Run(); err != nil {
		log.Fatal(err)
	}
}
