<p align="center">
  <img src="src/DownKyi.Wails/frontend/public/DownKyi.png" width="96" height="96" alt="DownKyi Next 应用图标">
</p>

<h1 align="center">DownKyi Next</h1>

<p align="center">跨平台哔哩哔哩下载工具，支持 macOS 与 Windows</p>

<p align="center">
  <a href="https://github.com/OCote5721/DownkyiNext/releases">下载 Beta 版</a> ·
  <a href="#使用说明">使用说明</a> ·
  <a href="#常见问题">常见问题</a> ·
  <a href="CHANGELOG.md">更新记录</a> ·
  <a href="https://github.com/OCote5721/DownkyiNext/issues">反馈问题</a>
</p>

DownKyi Next 用于解析和下载 B 站视频、番剧及课程，支持按分集挑选画质、编码与音质，并可顺带保存音频、封面、字幕和弹幕。下载支持暂停和跨重启续传；混流或保存出错时，已下好的文件会保留下来，修好问题就能直接重试。

项目基于 leiurayer 的 [DownKyi 1.6.1](https://github.com/leiurayer/downkyi) 重构，采用 Wails 3、Go、Vue 3 与 TypeScript 构建。

## 界面预览

macOS 版使用系统原生菜单和对话框，Windows 版采用 Fluent 2 风格的控件。两端的页面布局和下载流程一致，换台电脑也能按熟悉的方式选集、调整画质和管理下载任务。

| macOS | Windows |
| :---: | :---: |
| ![macOS 下载页，选择分集和画质](docs/screenshots/macos-download.webp) | ![Windows 下载页，选择分集和画质](docs/screenshots/windows-download.webp) |

<details>
<summary>查看下载队列和常规设置</summary>

| macOS | Windows |
| :---: | :---: |
| ![macOS 下载队列](docs/screenshots/macos-queue.webp) | ![Windows 下载队列](docs/screenshots/windows-queue.webp) |
| ![macOS 常规设置](docs/screenshots/macos-settings.webp) | ![Windows 常规设置](docs/screenshots/windows-settings.webp) |

</details>

## 下载与安装

打开 [GitHub Releases](https://github.com/OCote5721/DownkyiNext/releases)，展开对应版本的 **Assets**，按系统选对应的 ZIP：

| 平台 | 文件名后缀 | 说明 |
| --- | --- | --- |
| macOS 13+（Apple Silicon） | `macos-arm64.zip` | 适用于 Apple Silicon 系列 Mac |
| Windows x64（Intel / AMD） | `windows-amd64-full.zip` | **推荐**，内置 FFmpeg 和 FFprobe，解压即用 |
| Windows x64（Intel / AMD） | `windows-amd64.zip` | 标准版，适合本机已经装好 FFmpeg 的情况 |
| Windows 11（ARM） | `windows-arm64.zip` | 实验性支持，适用于 Win on ARM 电脑 |

推荐使用 Windows 11 x64。Windows 10 x64 和 Windows 11 ARM64 为实验性支持。Windows 10 使用实色背景，需要 WebView2。

- **macOS**：解压后把 `DownKyi Next.app` 拖进「应用程序」打开。Beta 版未做 Apple 公证，首次打开若被系统拦截，确认文件来自本仓库 Releases 后，按 [Apple 首次打开说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac) 在「系统设置 → 隐私与安全性」里点「仍要打开」即可。
- **Windows**：把 ZIP 完整解压到固定目录，运行 `DownKyiNext.exe`。程序未做代码签名，首次运行若弹出 SmartScreen 提示，点「更多信息 → 仍要运行」；若提示缺少 WebView2，先装一个 [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/en-us/microsoft-edge/webview2/)。
- **Windows x64 完整版注意事项**：程序同级目录下有个 `tools` 文件夹，里面放着自带的媒体工具，移动或覆盖更新时要一起保留。如果以前在设置里指过别的 FFmpeg，或者系统环境变量里已有旧版本，可以到「设置 → 视频」手动选随包的 `tools\ffmpeg.exe`，再点一下「测试 FFmpeg」。

### 配置 FFmpeg（非完整版）

macOS、Windows x64 标准版和 Windows ARM64 版不含媒体工具。因为 B 站的画面和声音是分开传输的，下完后需要靠 FFmpeg 合并成单个文件，第一次下载前最好先测通：

1. 进入「设置 → 视频 → FFmpeg」，点「测试 FFmpeg」。如果本机环境里已经能检测到，就可以直接用了。
2. 没检测到的话，去 [FFmpeg 官网](https://ffmpeg.org/download.html) 下载对应平台的发行包，解压放到固定位置。
3. 点「选择可执行文件…」，macOS 选中 `ffmpeg`，Windows 选中 `bin` 目录下的 `ffmpeg.exe`，再测一次。
4. 如果要用工具箱读取字幕轨，把 `ffprobe`（Windows 为 `ffprobe.exe`）和 `ffmpeg` 放在同一目录下。

## 使用说明

### 基本流程

1. 在「下载」页粘贴视频链接、BV 号或 AV 号，按回车或点「解析」。
2. 勾选需要的分集，分集多的时候可以先筛选再批量选。
3. 选好保存目录后，按默认偏好下载直接点「下载所选」就行；如果想给某一集单独指定画质、编码或音质，先点「解析所选分集」，再从该集实际可用的流里挑。
4. 入队后可以留在下载页继续选集。正在传输的任务数会显示在「查看下载队列」旁，点击按钮可查看各任务的速度和进度。任务完成后，可以直接「打开文件」，或在「文件操作」菜单里定位文件位置。

高画质或会员内容需要登录：点右上角的二维码图标，用 B 站手机端扫码即可。登录后图标会变成账号入口，具体能下到什么清晰度取决于账号权限和视频本身提供的播放流。

### 常见保存组合

- **视频、音频、字幕、弹幕合在一个文件里**：在「设置 → 常规」把封装格式设为 MKV，再到「设置 → 视频」选好字幕/弹幕格式并勾选封装选项。
- **MP4 + 外挂字幕/弹幕**：在「设置 → 常规」选 MP4，选中的字幕和弹幕会自动另存为独立文件。
- **只下音频、纯视频或附件**：在「设置 → 视频 → 画质与下载内容」调整「音视频」选项；如果只下附件，封面、字幕、弹幕里至少勾一项。
- **保留弹幕样式**：弹幕格式选 ASS，字号和行数可在「设置 → 弹幕」里调；SRT 只留纯文本和时间轴。
- **批量统一命名**：在「设置 → 视频 → 文件命名」改模板并实时预览，默认模板是 `[{id}] {title}{partSuffix}`。

> 字幕导出依赖 B 站提供的独立字幕轨，已经压进画面的硬字幕无法导出。

### 队列、续传与下载器

想晚点再下请点「暂停」，别点取消。取消会删掉中转文件，已经下完的进度也会丢。

- **暂停 / 继续**：保留中转文件，恢复时会校验已有数据；只有某条流校验不过、无法安全续传时才会重下那一条。
- **下载进度与通知**。macOS Dock 和 Windows 任务栏默认显示下载进度，可在「设置 → 常规 → 外观」关闭。如需在一批下载结束时收到成功和失败数量提醒，请在「设置 → 常规 → 下载完成」开启通知。
- **关闭主窗口**后下载继续。macOS 点 Dock 或菜单栏图标恢复窗口，Windows 点托盘图标恢复。右键点击菜单栏或托盘图标可打开下载队列、设置或退出应用。macOS 上把指针停在菜单栏图标上，还可以查看运行中的任务数和总下载速度。
- **退出应用**：自动暂停下载并记下队列，下次打开在原任务上点「继续」即可；工具箱里正在执行和排队的任务会一并取消。macOS 有任务在跑时，按住 `⌘Q` 约 1.2 秒确认退出（提前松手会取消）；Windows 右键托盘图标退出。
- **取消 / 清理任务**：「取消下载」会停掉任务并删中转文件（「取消全部下载」也会一并清掉已暂停的任务）；「移除失败任务」同样会清理残留文件，打算重试的话先留着；「清除已完成任务」只清列表记录，不动磁盘上的成品和附件。

在「设置 → 网络」可以调整内建下载器的总限速，正在下载的音视频流共享限额。用加减按钮或上下方向键每次调整 0.5 MB/s，也可直接输入小数并按回车确认。输入 `0` 解除限速。外部 Aria2 使用独立的单文件限速，调整后请点击「保存下载器设置」。

#### 连接外部 Aria2

默认的内建下载器开箱即用。如果你平时已经跑着 Aria2 或 Motrix，也能通过 JSON-RPC 接过来：

1. 到「设置 → 网络」切换为「外部 Aria2」，填好 RPC 地址和密钥。
2. 如果 Aria2 跑在别的机器或容器里，要保证两边能访问同一份中转目录，分别把「本机中转目录」和「Aria2 端共享目录」映射到对应路径。
3. 先点「测试 RPC 连接」，通了再点「保存下载器设置」。

应用不会代为启动外部 Aria2。如果中途 RPC 断了，留着原任务和中转文件，服务恢复后再继续就行；刚好断在取消中途的话，点原任务的「重试取消」。

### 账号与工具箱

右上角「更多」菜单里有两个常用入口：

- **B 站账号**：浏览自己的收藏夹、追番追剧、稍后再看、观看历史和投稿。
- **工具箱**：支持 AV/BV 互转、弹幕 UID 候选查询、提取音频/视频/字幕，以及把视频、音频和多条字幕混流为 MKV 或 MP4。其中音频提取是无损直拷原轨，不做重编码；如果把 ASS/SSA 字幕混进 MP4，会被转为纯文本，想保留样式请选 MKV。

## 常见问题

### Windows 背景或托盘菜单显示异常怎么办？

按住 Shift 右击托盘图标可临时打开系统菜单。如果问题持续，请先从托盘完全退出应用，再设置对应的环境变量并重启应用。

- `DOWNKYI_DISABLE_MICA=1` 可关闭主窗口和托盘的透明效果。
- `DOWNKYI_NATIVE_TRAY=1` 可让托盘始终使用系统菜单。

### 为什么默认选了 4K，实际下到的画质更低？

默认画质只是一个偏好值，直接点「下载所选」时会按该集实际可用的最高匹配档位来下。先看看是不是没登录，或者点「解析所选分集」确认这集实际有哪些画质、编码和音质。

### 进度都 100% 了，为什么还没看到成品文件？

下完后还要合并音视频并保存，先看队列里的当前阶段。如果报错说找不到 FFmpeg，按上面的步骤配好并测试通过，然后直接回到**原任务**点「重试」，这样会复用已经下好的音视频流，不用重下。

### 保存失败，换个目录需要重新下载吗？

不用。遇到原目录没权限、移动硬盘掉了或者磁盘满的情况，点「换目录重试…」即可，应用会优先复用校验通过的成品或源流。重试之前别删中转目录。

### 重复下载同一个视频会覆盖旧文件吗？

手动添加时会先查一遍队列和保存目录。确认继续下载后，如果目标文件名冲突，会自动在后面加编号，不会覆盖原来的文件。

### 更新版本时怎么保住已有队列和设置？

**从 0.1.3-beta 之前的版本升级时，需要手动安装一次。** 0.1.1-beta 和 0.1.2-beta 用户可在「设置 → 常规 → 软件更新」检查并下载新版。更早的版本请从 [GitHub Releases](https://github.com/OCote5721/DownkyiNext/releases) 下载。

**从 0.1.3-beta 更新到后续版本**时，下载完成并通过 SHA-256 校验后，点击「安装并重启」。应用会等下载和工具箱任务结束，保存队列，再替换程序并重启。等待时可以取消。也可以选择「另存 ZIP…」手动安装。Windows 还会核对包内主程序的架构，使用 x64 完整版时请继续选择完整版，以便一并更新媒体工具。

默认在启动后及持续运行期间每 24 小时检查更新。可在「设置 → 常规 → 软件更新」关闭自动检查。安装前需要你确认。

手动安装时，先正常退出旧版，Windows 用户请从托盘退出。macOS 替换整个 `.app`，Windows 将新版完整解压到原目录并替换同名文件。请保留自定义中转目录和以下配置目录。

- macOS：`~/Library/Application Support/DownKyiNext.Wails/`
- Windows：`%APPDATA%\DownKyiNext.Wails`

## 反馈问题

提问题前可以先翻一下 [更新记录](CHANGELOG.md) 和 [已有 Issues](https://github.com/OCote5721/DownkyiNext/issues)。如果确定能复现，欢迎 [新建 Issue](https://github.com/OCote5721/DownkyiNext/issues/new)，尽量带上这些信息方便定位：

- 「设置 → 关于」里的版本、渠道、Build 号，以及你的系统版本和芯片架构。
- 复现步骤、预期行为、实际结果和完整的报错文字。
- 跟下载有关的问题，顺带注明用的是内建下载器还是外部 Aria2、卡在哪个阶段，以及一个可公开访问的 BV 号和分集。

使用 0.1.1-beta 及后续版本时，可在退出前通过「设置 → 常规 → 问题反馈 → 导出脱敏日志…」保存本次运行的诊断信息。日志仅保存在本机，请先检查内容，再决定是否附到 Issue。

贴截图或日志前记得打码个人目录和账号信息，别上传登录二维码、Cookie、RPC 密钥或整个配置目录。

## 从源码运行

日常开发在 `dev` 分支，稳定基线在 `main`。本地需要 Go 1.26+、Node.js、npm 和 Wails CLI 3.0.0，macOS 另需装好 Xcode 命令行工具。完整环境要求和打包说明看 [Wails 工程说明](src/DownKyi.Wails/README.md)。

```sh
git clone --branch dev https://github.com/OCote5721/DownkyiNext.git
cd DownkyiNext/src/DownKyi.Wails
go install github.com/wailsapp/wails/v3/cmd/wails3@v3.0.0
wails3 dev
```

想看代码的话，可以从 [下载输入框](src/DownKyi.Wails/frontend/src/DownloadInput.vue) 入手，顺着 [桌面服务](src/DownKyi.Wails/desktopservice.go) → [任务队列](src/DownKyi.Wails/queue/queue.go) → [下载服务](src/DownKyi.Wails/download/service.go) 看完一次下载的完整流程。

其他项目文档：[项目架构](docs/ARCHITECTURE.md) · [产品规格](docs/SPEC.md) · [界面规范](docs/UI_STYLE.md) · [开发计划](docs/PLANS.md)

## 声明

本工具仅支持下载当前账号在 B 站可正常观看的视频，无法绕过任何权限校验，也无法下载需要额外付费、未获观看权限或受地区等条件限制的视频。

## 许可证

本项目按 [GNU General Public License v3.0](LICENSE) 开源。

Windows x64 完整版附带由 [FFmpeg-Builds](https://github.com/OCote5721/FFmpeg-Builds) 编译的精简版 FFmpeg 和 FFprobe，用于本地混流、提取轨道和字幕转换。对应许可、源码地址和编译参数见包内 `tools/FFmpeg-info/`。Releases 里的 `ffmpeg-*.tar.xz` 是对应的 FFmpeg 源码包，正常使用不用下载。
