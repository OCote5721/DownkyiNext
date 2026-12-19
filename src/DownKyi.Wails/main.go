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

func windowsColorRef(r, g, b uint8) *uint32 {
	value := uint32(r) | uint32(g)<<8 | uint32(b)<<16
	return &value
}

func windowsTheme(mode string) application.Theme {
	switch mode {
	case "dark":
		return application.Dark
	case "light":
		return application.Light
	default:
		return application.SystemDefault
	}
}

func windowsThemeSettings() application.ThemeSettings {
	darkBar, darkText, darkMuted, darkBorder := windowsColorRef(0x2a, 0x29, 0x27), windowsColorRef(0xf1, 0xf0, 0xee), windowsColorRef(0xa9, 0xa6, 0xa2), windowsColorRef(0x39, 0x38, 0x36)
	lightBar, lightText, lightMuted, lightBorder := windowsColorRef(0xee, 0xed, 0xeb), windowsColorRef(0x24, 0x23, 0x21), windowsColorRef(0x57, 0x55, 0x53), windowsColorRef(0xd4, 0xd2, 0xcf)
	return application.ThemeSettings{
		DarkModeActive:    &application.WindowTheme{TitleBarColour: darkBar, TitleTextColour: darkText, BorderColour: darkBorder},
		DarkModeInactive:  &application.WindowTheme{TitleBarColour: darkBar, TitleTextColour: darkMuted, BorderColour: darkBorder},
		LightModeActive:   &application.WindowTheme{TitleBarColour: lightBar, TitleTextColour: lightText, BorderColour: lightBorder},
		LightModeInactive: &application.WindowTheme{TitleBarColour: lightBar, TitleTextColour: lightMuted, BorderColour: lightBorder},
	}
}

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
	desktop.forceQuit = func() {
		quitAnyway.Store(true)
		if desktop.tools != nil {
			desktop.tools.Shutdown()
		}
	}
	showWindow := func() {
		if window != nil {
			window.Show()
			window.Focus()
			desktop.app.Event.Emit("queue:check-files")
			desktop.app.Event.Emit("toolbox:changed")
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
				if desktop.tools != nil {
					desktop.tools.Shutdown()
				}
				return true
			}
			if desktop.tools != nil && desktop.tools.HasActive() {
				go func() {
					dialog := desktop.app.Dialog.Warning().SetTitle("工具箱有媒体任务正在处理").SetMessage("退出应用会取消当前处理并清空等待队列。")
					dialog.AddButton("留在应用").SetAsDefault().SetAsCancel().OnClick(showWindow)
					dialog.AddButton("取消并退出").OnClick(func() {
						quitAnyway.Store(true)
						desktop.tools.Shutdown()
						go desktop.app.Quit()
					})
					dialog.Show()
				}()
				return false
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
			if desktop.tools != nil {
				desktop.tools.Shutdown()
			}
			return true
		},
	})
	theme := jobs.Snapshot().Settings.Theme
	options := application.WebviewWindowOptions{
		Title: "DownKyi Next", Width: 780, Height: 560, MinWidth: 610, MinHeight: 420,
		URL:            "/",
		EnableFileDrop: true,
		Mac:            application.MacWindow{TitleBar: application.MacTitleBarHiddenInset},
		Windows: application.WindowsWindow{
			Theme:       windowsTheme(theme),
			DisableMenu: true,
			CustomTheme: windowsThemeSettings(),
		},
		BackgroundColour: initialBackgroundColour(theme),
	}
	desktop.mica = configureBackdrop(&options)
	window = app.Window.NewWithOptions(options)
	desktop.app, desktop.window = app, window
	desktop.tools = newToolQueue(func() { app.Event.Emit("toolbox:changed") })
	downloads.SetOnAccountExpired(func() { app.Event.Emit("account:changed") })
	jobs.SetOnChange(func() { app.Event.Emit("downloads:changed") })
	jobs.SetOnDrained(func() {
		if desktop.tools == nil || !desktop.tools.HasActive() {
			app.Quit()
		}
	})
	window.OnWindowEvent(events.Common.WindowFocus, func(*application.WindowEvent) {
		app.Event.Emit("queue:check-files")
		app.Event.Emit("toolbox:changed")
	})
	window.OnWindowEvent(events.Common.WindowFilesDropped, func(event *application.WindowEvent) {
		details := event.Context().DropTargetDetails()
		if details == nil {
			return
		}
		slot := details.Attributes["data-tool-drop"]
		if slot == "" {
			return
		}
		var dropped []string
		for _, path := range event.Context().DroppedFiles() {
			if regularFile(path) {
				dropped = append(dropped, filepath.Clean(path))
			}
		}
		if len(dropped) > 0 {
			app.Event.Emit("toolbox:files-dropped", map[string]any{"slot": slot, "files": dropped})
		}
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
	}
	desktop.installTray(showWindow)
	if err := app.Run(); err != nil {
		log.Fatal(err)
	}
}
