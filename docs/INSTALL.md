# DownKyi Next 运行说明

## macOS

需要 macOS 13 或更高版本。打开应用包即可运行。开发版文件名为 `DownKyiNext-Wails.app`，使用本机临时签名。Beta 和正式版使用 `DownKyi Next.app`。

关闭主窗口后下载继续。有任务时按住 `⌘Q` 约 1.2 秒退出，提前松开即可取消。退出会暂停并保存下载，取消工具箱正在处理和等待中的媒体任务。点击 Dock 图标或菜单栏的单色 DownKyi 图标恢复窗口。右击菜单栏图标（或按住 Control 点击）可打开下载队列、设置或退出应用。将指针停在图标上可查看运行任务数和可用的合计速度。

## Windows

Windows 11 需要 Microsoft Edge WebView2 Runtime。先完整解压 ZIP，再运行 `DownKyiNext.exe`。开发版程序名为 `DownKyiNext-Wails.exe`。

- **x64 完整版**（`windows-amd64-full.zip`）适用于 Intel 或 AMD 电脑。随附 FFmpeg、FFprobe 和所需 DLL，移动或升级时请保留程序旁的整个 `tools` 文件夹。
- **x64 标准版**（`windows-amd64.zip`）和 **ARM64 版**（`windows-arm64.zip`，实验性支持）需自行准备 FFmpeg 和 FFprobe。

关闭主窗口后应用继续在托盘运行。左击图标恢复窗口，右击可打开下载队列、设置或退出。按住 Shift 右击可临时使用原生菜单。若浮窗异常，完全退出应用后，设置环境变量 `DOWNKYI_NATIVE_TRAY=1` 再启动即可持续使用原生菜单。

## 开始下载

在「下载」页粘贴 B 站链接并解析，选择分集和保存目录，点击「下载所选」。入队后可继续选择分集，点击「查看下载队列」可查看进度。登录时使用工具栏的二维码入口。下载目录和封装格式可在「设置 → 常规」调整。

合并音视频需要 FFmpeg，工具箱读取字幕轨还需要 FFprobe。打开「设置 → 视频」，点击「测试 FFmpeg」。如需手动指定路径，点击「选择可执行文件…」。Windows x64 完整版可选择随包的 `tools\ffmpeg.exe`。其他版本请选择本机安装的 FFmpeg 可执行文件，并将 FFprobe 放在同一目录。

本项目基于 leiurayer 的 DownKyi 1.6.1 重构。许可证随包提供。
