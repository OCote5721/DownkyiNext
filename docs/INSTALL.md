# DownKyi Next 运行说明

## macOS

需要 macOS 13 或更高版本。打开应用包即可运行。开发版文件名为 `DownKyiNext-Wails.app`，使用本机临时签名。Beta 和正式版使用 `DownKyi Next.app`。

关闭主窗口后下载继续。有任务时按住 `⌘Q` 约 1.2 秒退出，提前松开即可取消。退出会暂停并保存下载，取消工具箱正在处理和等待中的媒体任务。点击 Dock 图标或菜单栏的单色 DownKyi 图标恢复窗口。右击菜单栏图标（或按住 Control 点击）可打开下载队列、设置或退出应用。将指针停在图标上可查看运行任务数和可用的合计速度。

## Windows

面向 Windows 11 x64，需要 Microsoft Edge WebView2 Runtime。先完整解压 ZIP，再启动其中的可执行文件。开发版文件名为 `DownKyiNext-Wails.exe`，Beta 和正式版使用 `DownKyi Next.exe`。

关闭主窗口后应用继续在托盘运行。左击图标恢复窗口，右击可打开下载队列、设置或退出。按住 Shift 右击可临时使用原生菜单。若浮窗异常，完全退出应用后，设置环境变量 `DOWNKYI_NATIVE_TRAY=1` 再启动即可持续使用原生菜单。

## 开始下载

在「下载」页粘贴 B 站链接并解析，选择分集和保存目录，点击「下载所选」。登录时使用工具栏的二维码入口。下载目录和封装格式可在「设置 → 常规」调整。

混流和工具箱需要 FFmpeg。可在「设置 → 视频」指定并测试 FFmpeg 路径。查看字幕轨还需要 FFprobe。

本项目基于 leiurayer 的 DownKyi 1.6.1 重构。许可证随包提供。
