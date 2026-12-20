<p align="center">
  <img src="src/DownKyi.Wails/frontend/public/DownKyi.png" width="96" height="96" alt="DownKyi Next 应用图标">
</p>

<h1 align="center">DownKyi Next</h1>

<p align="center">适用于 macOS 和 Windows 的哔哩哔哩下载工具</p>

<p align="center">
  <a href="https://github.com/OCote5721/DownkyiNext/releases">下载 Beta 版</a> ·
  <a href="#第一次下载">第一次下载</a> ·
  <a href="#常见问题">常见问题</a> ·
  <a href="CHANGELOG.md">更新记录</a> ·
  <a href="https://github.com/OCote5721/DownkyiNext/issues">反馈问题</a>
</p>

DownKyi Next 支持解析 B 站视频、番剧和课程，按分集选择画质、编码与音质，批量下载视频、音频、封面、字幕和弹幕。下载可以暂停，退出后可以从队列继续。混流或保存失败时，应用会保留可复用的文件，方便修复后重试。

项目基于 leiurayer 的 [DownKyi 1.6.1](https://github.com/leiurayer/downkyi) 重构，使用 Wails 3、Go、Vue 3 和 TypeScript 开发。

## 下载与安装

在 [GitHub Releases](https://github.com/OCote5721/DownkyiNext/releases) 中展开对应版本的 **Assets**，按下表选择 ZIP。以 `0.1.0-beta-build50` 为例，文件名末尾标明系统和处理器架构。GitHub 自动生成的 **Source code** 是源码，无法直接启动。

| 你的设备 | 选择文件名以此结尾的包 | 说明 |
| --- | --- | --- |
| macOS 13 及以上，Apple 芯片 | `macos-arm64.zip` | 适用于 M 系列 Mac，当前未提供 Intel 版 |
| Windows 11，Intel 或 AMD 处理器 | `windows-amd64-full.zip` | **推荐 · x64 完整版**，随附 FFmpeg 和 FFprobe |
| Windows 11，Intel 或 AMD 处理器 | `windows-amd64.zip` | x64 标准版，适合已有 FFmpeg 的用户 |
| Windows 11，ARM 处理器 | `windows-arm64.zip` | 实验性支持，尚未在 ARM64 设备上实测 |

**macOS**　解压后将 `DownKyi Next.app` 拖入「应用程序」，双击打开。当前 Beta 未经 Apple 公证。如果系统提示无法验证开发者，请先确认文件来自本项目的 Releases，再按 [Apple 的首次打开说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac) 操作。

**Windows**　将 ZIP 完整解压到一个固定目录，双击 `DownKyi Next.exe`。如果启动时提示缺少 WebView2，请安装 [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/en-us/microsoft-edge/webview2/) 后重新打开。

**Windows x64 完整版**　保留 `DownKyi Next.exe` 旁的整个 `tools` 文件夹，通常可以直接[开始下载](#第一次下载)。更新或移动应用时请一起复制该目录。如果之前配置过其他版本，或系统已有 FFmpeg，可在「设置 → 视频」中手动选择随包的 `tools\ffmpeg.exe`，再点「测试 FFmpeg」。

### 为其他版本配置 FFmpeg

macOS、Windows x64 标准版和 Windows ARM64 版均需自行准备媒体工具。

B 站的许多视频将画面和声音分开传输。DownKyi Next 用 FFmpeg 把它们合成一个可播放的文件。**建议在第一次下载前先点一次「测试 FFmpeg」。**

1. 打开「设置 → 视频 → FFmpeg」，点击「测试 FFmpeg」。检测通过就可以开始下载。
2. 如果未检测到，从 [FFmpeg 下载页](https://ffmpeg.org/download.html) 选择对应系统的可执行版本，解压后保留在固定位置。
3. 点击「选择可执行文件…」，在 macOS 上选 `ffmpeg`，在 Windows 上选 `bin` 目录中的 `ffmpeg.exe`，再测试一次。
4. 如果要用工具箱查看字幕轨，请将 `ffprobe` 或 `ffprobe.exe` 与 FFmpeg 放在同一目录。FFprobe 用来读取媒体轨道信息。

## 第一次下载

1. 在「下载」页粘贴视频链接或 BV、AV 号，按 Enter 或点击「解析」。
2. 勾选需要的分集。分集较多时可以先筛选，再批量选择。
3. 确认保存目录。想按默认偏好下载，直接点「下载所选」。想为某一集指定画质，先点「解析所选分集」，从该集实际提供的画质、编码和音质中选择。
4. 在「下载队列」查看速度和进度。等任务显示「已完成」后，可以点击「打开文件」，或从「文件操作」菜单定位到所在目录。

部分内容或清晰度需要登录。点击右上角的二维码图标，用哔哩哔哩客户端扫码确认。登录后图标会变为账号入口，能下载的内容和清晰度取决于账号权限与视频实际提供的播放流。

### 选择要保存的内容

| 想要的结果 | 设置方法 |
| --- | --- |
| 视频、声音、字幕和弹幕都在一个文件中 | 在「设置 → 常规」选择 MKV，在「设置 → 视频」选择字幕和弹幕格式，再勾选对应的封装选项。 |
| 视频用 MP4，字幕单独保存 | 在「设置 → 常规」选择 MP4。下载任务会将选中的字幕和弹幕保存为独立文件。 |
| 只下载音频、视频或附件 | 在「设置 → 视频 → 画质与下载内容」调整「音视频」。仅下载附件时，至少选中封面、字幕或弹幕中的一项。 |
| 保留弹幕样式 | 选择 ASS，在「设置 → 弹幕」调整字号和行数。SRT 只保留文字与时间。 |
| 为多集视频统一命名 | 在「设置 → 视频 → 文件命名」修改模板并查看预览。默认模板为 `[{id}] {title}{partSuffix}`。 |

字幕取决于视频是否提供可下载的字幕轨。已经压在画面里的文字无法作为独立字幕导出。

## 下载队列与断点续传

**打算稍后继续时，请用「暂停」。** 取消任务会清理中转文件，可能丢失已有进度。

| 操作 | 对任务和文件的影响 |
| --- | --- |
| 暂停、继续 | 保留中转文件。恢复时校验已有数据，如果某条音轨或视频流无法安全续传，可能重新下载该条流。 |
| 关闭主窗口 | 应用留在后台继续下载。macOS 从 Dock 或菜单栏恢复窗口，Windows 从通知区域的托盘图标恢复。 |
| 退出应用 | 暂停下载并保存队列。下次启动后，在原任务上点「继续」。工具箱中正在处理和等待的任务会取消。 |
| 取消下载 | 停止任务并清理中转文件。「取消全部下载」也包含已暂停的任务。 |
| 移除失败任务 | 删除任务记录并清理剩余中转文件。如果还要重试，请保留该任务。 |
| 清除已完成任务 | 移除完成记录，磁盘上的成品和附件会保留。 |

macOS 有任务运行时，按住 `⌘Q` 约 1.2 秒确认退出，提前松开可取消。Windows 可右击托盘图标选择退出。

### 使用外部 Aria2

默认的内建下载器可以直接使用。如果你已有运行中的 Aria2 或 Motrix，可通过 JSON-RPC 连接。

1. 在「设置 → 网络」选择「外部 Aria2」，填写服务的 RPC 地址和密钥。
2. 如果 Aria2 在另一台设备上运行，确保两端能访问同一份中转文件。将「本机中转目录」设为本机看到的路径，将「Aria2 端共享目录」设为服务端看到的对应路径。
3. 点击「测试 RPC 连接」。通过后再点击「保存下载器设置」。

应用不负责启动外部服务。RPC 断开时请保留原任务和中转文件，恢复连接后再继续。如果中断发生在取消过程中，请在原任务上点击「重试取消」。

## 账号与工具箱

通过右上角「更多」进入以下页面。

- **B 站账号**支持查看收藏夹、追番追剧、稍后再看、观看历史和投稿。
- **工具箱**支持 AV/BV 号互转、弹幕 UID 候选查询、提取音频、视频或字幕，以及将视频、音频和多条字幕合并为 MKV 或 MP4。提取音频时直接复制原音轨，无需重新编码。将 ASS/SSA 字幕混入 MP4 时会转为纯文本，若要保留样式请选择 MKV。

## 常见问题

### 为什么选了 4K，下载到的清晰度却更低？

默认画质是偏好值。直接下载时，应用会按该集可用的播放流选择档位。请先确认登录状态，再点击「解析所选分集」查看实际可选的画质、编码和音质。

### 下载进度已经到 100%，为什么还没有成品？

传输结束后，应用还需要合并音视频并保存文件。先查看任务当前阶段。若提示找不到 FFmpeg，请按上面的步骤配置并测试，然后在**原任务**上点击「重试」，以便复用已经下载好的音视频。

### 保存失败，换个目录需要重新下载吗？

如果原目录不可写、移动硬盘断开或剩余空间不足，可以点击「换目录重试…」。应用会优先使用能校验通过的成品或源流。重试前请保留中转目录。

### 重复下载会覆盖原文件吗？

手动添加时会检查队列和保存目录。确认继续后，如果成品重名，应用会给新文件追加编号，保留原文件。

### 更新版本时如何保留队列？

先正常退出应用，再替换应用或解压新版本。默认配置目录沿用开发版的名称，升级时请保留它以及自己指定的中转目录。

| 系统 | 默认配置目录 |
| --- | --- |
| macOS | `~/Library/Application Support/DownKyiNext.Wails/` |
| Windows | `%APPDATA%\DownKyiNext.Wails` |

## 反馈问题

请先查阅[更新记录](CHANGELOG.md)和[已有问题](https://github.com/OCote5721/DownkyiNext/issues)。如果仍能复现，请[提交 Issue](https://github.com/OCote5721/DownkyiNext/issues/new)，尽量附上以下信息。

- 「设置 → 关于」中的版本、渠道和 Build 号，以及系统版本与处理器架构。
- 出问题的步骤、预期结果、实际表现和完整错误提示。
- 下载问题请注明使用内建下载器还是外部 Aria2、失败阶段，以及可公开访问的 BV 号和分集编号。

截图或日志请遮盖个人路径和账号信息。请勿上传登录二维码、Cookie、RPC 密钥或完整配置目录。

## 从源码运行

日常开发使用 `dev` 分支，稳定基线保存在 `main`。准备 Go 1.26 或更新版本、Node.js、npm 和 Wails CLI 3.0.0。macOS 还需安装 Xcode 命令行工具。完整环境要求和打包步骤见 [Wails 工程说明](src/DownKyi.Wails/README.md)。

```sh
git clone --branch dev https://github.com/OCote5721/DownkyiNext.git
cd DownkyiNext/src/DownKyi.Wails
go install github.com/wailsapp/wails/v3/cmd/wails3@v3.0.0
wails3 dev
```

首次阅读源码可以从[下载输入框](src/DownKyi.Wails/frontend/src/DownloadInput.vue)开始，沿着[桌面服务](src/DownKyi.Wails/desktopservice.go)、[任务队列](src/DownKyi.Wails/queue/queue.go)和[下载服务](src/DownKyi.Wails/download/service.go)了解一次下载的完整流程。

[项目架构](docs/ARCHITECTURE.md) · [产品规格](docs/SPEC.md) · [界面规范](docs/UI_STYLE.md) · [开发计划](docs/PLANS.md) · [运行说明](docs/INSTALL.md)

## 许可证

本项目采用 [GNU General Public License v3.0](LICENSE)。

Windows x64 完整版随附由 [FFmpeg-Builds](https://github.com/OCote5721/FFmpeg-Builds) 编译的精简版 FFmpeg 和 FFprobe，用于本地混流、轨道提取和字幕转换。许可、源码地址和编译参数见包内 `tools/FFmpeg-info/`。发布附件中的 `ffmpeg-*.tar.xz` 是对应源码，运行应用无需下载。
