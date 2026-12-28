# DownKyi Next · Wails 3

在这里开发 macOS 和 Windows 共用的桌面应用。日常使用 `dev` 分支，提交和标签见 [Git 工作流程](../../AGENTS.md#git-工作流程)。`frontend/` 是 Vue 与 TypeScript 界面，`download/` 是 Go 后端，`cmd/downkyi/` 提供独立的解析与下载验证入口。

## 开发环境

需要 Go 1.26 或更新版本、支持项目 Vite 版本的 Node.js 和 npm。当前使用 Wails CLI 3.0.0，macOS 需要 Xcode 命令行工具，Windows 运行需要 WebView2。完整媒体测试需要 FFmpeg 和 FFprobe。

```sh
go install github.com/wailsapp/wails/v3/cmd/wails3@v3.0.0
cd src/DownKyi.Wails
wails3 dev
```

从仓库根目录执行上面的 `cd`。开发模式会启动 Vite。编辑 `frontend/src/` 下的组件时可用热更新。前端绑定由 Go 服务生成，入口在 `frontend/bindings/downkyinext.local/app/`。`PreviewService.Parse` 接收 `demo` 返回本地示例，也支持真实的普通视频输入。

## 从输入框开始读源码

1. [DownloadInput.vue](frontend/src/DownloadInput.vue) 的 `v-model` 保存输入，`@submit.prevent` 让回车和点击走同一个 `submit()`。
2. `submit()` 调用 Wails 生成的 `PreviewService.Parse`。对应 Go 方法在 [previewservice.go](previewservice.go)。输入 `demo` 可观察示例结果。
3. 点击「下载所选」会进入 [desktopservice.go](desktopservice.go) 的 `Enqueue`。它将分集交给 [queue.go](queue/queue.go)。队列先保存任务，再启动下载。
4. [service.go](download/service.go) 的 `Run` 处理播放流、续传与混流，队列用事件通知 [App.vue](frontend/src/App.vue) 重新读取快照。

生成的 TypeScript 文件位于 `frontend/bindings/`，以 Go 类型和方法为准。改动 Go 导出接口后，开发构建会重新生成绑定。

## 构建和打包

在本目录运行。成品写入项目根目录的 `tmp/wails-build/bin/`。

| 命令 | 产物 |
| --- | --- |
| `wails3 build` | 当前平台的桌面可执行文件。 |
| `wails3 package` | 在 macOS 生成本地签名的 `.app`。在 Windows 生成含主程序和许可的标准 ZIP。按[验收计划](../../docs/PLANS.md)分架构记录打包检查和实机结果。 |
| `wails3 build GOOS=windows GOARCH=amd64` | 在 macOS 交叉编译 Windows x64 桌面可执行文件。 |

两端打包和应用「关于」共用 [build/version.json](build/version.json)。交付新一批成品时增加 `build`，在应用内部和构建记录中标明编号。日常 DEV 只构建 macOS，交付签名验证通过的 `release/DownKyiNext-Wails.app` 和对应 ZIP，包内随附项目许可，安装与运行说明见仓库 README。仅在 Windows 实机测试或准备发布时构建 Windows 版。

打包时由 `build/metadata.mjs` 根据渠道和目标平台确定名称。DEV 沿用 `DownKyiNext-Wails`。Beta 和正式版在两端显示为 `DownKyi Next`，macOS 使用 `DownKyi Next.app`，Windows 使用 `DownKyiNext.exe`。分发 ZIP 统一使用 `DownKyiNext-` 前缀。保留应用标识和原数据目录，避免升级后切换到空白配置。

### Windows 兼容性检查

在本目录执行 `go test ./...`，覆盖材质选择、窗口最小尺寸换算、托盘定位和 Windows 更新包架构匹配。使用 Node.js 22.12 及以上运行 `node --experimental-strip-types --test frontend/tests/flyout.test.mjs`，检查分数缩放下的弹出位置和跨屏关闭逻辑。

在 Mac 上用 `CGO_ENABLED=0 GOOS=windows GOARCH=arm64 go vet ./...` 检查平台代码，换成 `amd64` 检查 x64。可用 `go test -c` 交叉编译测试程序，输出指定到根目录 tmp 下的架构子目录。交叉编译无法验证实际 DWM、WebView2 或多显示器行为。

### 本地 DEV 交付

从当前工程目录执行。运行测试并提交本次源码后重新打包，再交付。只编译或调试时省略交付步骤。

```sh
wails3 package
node build/promote.mjs
```

- [stamp.mjs](build/stamp.mjs) 为 DEV 写入构建时间和可用的 Git 短提交号。源码目录有改动时追加 `-dirty`，可调试，交付前先提交并重新打包。无可用 Git 信息时只记录时间。
- [promote.mjs](build/promote.mjs) 核对打包记录和产物摘要。在 macOS 核对应用身份、版本、架构、签名并创建和测试 ZIP。在 Windows 用系统 tar 检查标准 ZIP 和 EXE，打完一个架构即交付，再打下一架构。BETA、RELEASE 和完整版另行处理。脚本不发布到 GitHub。
- 新 Build 在临时目录验证后整批归档上一版并更新链接。补同批其他平台沿用原命令。同目标复打加 `--replace`，保留其他平台。通过 `--checks "实际检查结果"` 补充验证范围。核对关于页、`release/BUILD_INFO.md` 和上一批链接。保留记录首行和平台二级标题。
- 交付时避免同时运行同步。遇到归档冲突或版本倒退先核对历史。若交付中断，先检查 release、archive 与 tmp/promote-*，确认没有运行中的交付任务后再移除残留的 tmp/promote.lock 目录。

### 更新助手与构建

使用项目 Taskfile 构建。Windows 任务将包含 `asInvoker` 清单的同架构资源文件复制到 `cmd/updatehelper`，编译助手后以 `downkyi_updater` 构建标签嵌入主程序。在对应架构的 Windows 上构建后，运行 `go test -tags downkyi_updater -run TestEmbeddedUpdateHelper .` 核对内嵌助手的架构和权限清单。生成的 `build/windows/helper-*.exe` 不入库，无需随 ZIP 单独分发。直接 `go build` 不会生成助手。macOS 使用 Wails 自身的辅助进程模式。

原位安装面向标准命名的发行版。DEV 和预览包保留手动下载。验收时使用隔离副本，检查两个架构是否嵌入正确的助手，并在更改 FFmpeg 压缩包布局时同步检查 [Windows 文件范围](internal/winupdate/package.go)。详见[安装流程与恢复范围](../../docs/ARCHITECTURE.md#应用内更新)。

### 更新测试包

仅在独立 DEV 测试包编译时给 Go 链接器增加 `-X main.updatePreviewTag=0.1.0-beta`，Windows 同时保留 `-H windowsgui`。不要改写 `build/version.json` 或加入常规打包参数。测试包单独命名为 `DownKyiNext-UpdateTest`，在配置目录名后追加 `.UpdateTest`，使用独立的单实例标识。仅版本比较使用模拟基线，并限定到指定的真实 Release。检查、下载、校验均使用正常流程。测试止于校验和查看安装步骤，勿安装旧包。

### Windows x64 完整版

`wails3 package` 生成标准包。完整版与标准版共用同一个应用程序和 Build 号，另行组合分发。

1. 从 [FFmpeg-Builds](https://github.com/OCote5721/FFmpeg-Builds) 选择已通过 Windows 验收的 `ffmpeg-windows-x64-shared` 构建。Build 50 使用 FFmpeg 8.1.4。
2. 以 x64 标准包为基础，在 EXE 同级放置完整的 `tools/` 目录，包含 FFmpeg、FFprobe 和配套 DLL。将构建产物中的 `COPYING.LGPLv2.1`、`LICENSE.md`、`SOURCE.txt` 和 `build.sh` 放入 `tools/FFmpeg-info/`，保留应用自身的 `LICENSE`。
3. 将新包命名为 `DownKyiNext-<版本标识>-windows-amd64-full.zip`。按 `SOURCE.txt` 核对上游源码包的 SHA-256，随发布单独提供对应的 `ffmpeg-<版本>.tar.xz`。在本机 `release/BUILD_INFO.md` 记录校验值、构建和验收链接，区分媒体工具自动化验证与应用实机验收。

## 验证 Go 后端

首次检出后先在本目录运行 `wails3 build` 生成前端资源。日常验证使用 `go test ./...` 和 `go vet ./...`。以下命令用于竞态检查和按需联网测试。命令行通过标准输出返回 JSON，通过标准错误输出下载阶段和传输字节数。

```sh
mkdir -p ../../tmp/wails-tests/live
TMPDIR="$PWD/../../tmp/wails-tests" go test -race ./...
go run ./cmd/downkyi av170001
go run ./cmd/downkyi -dir ../../tmp/wails-tests/live 'https://www.bilibili.com/video/BV1Ka4y1s73k/?p=4'
```

外部 Aria2 的模拟 RPC 和队列恢复测试随 Go 测试运行。要验证实际内核，将 `DOWNKYI_TEST_ARIA2C` 设为本机 aria2c 可执行文件的绝对路径。测试会在临时目录启动独立进程，用本机 HTTP 样本检查双流总量、交替暂停、地址过期、GID 丢失和取消确认。

```sh
TMPDIR="$PWD/../../tmp/wails-tests" DOWNKYI_TEST_ARIA2C="/path/to/aria2c" go test -count=1 -v ./download -run '^TestAriaEngine'
```

Windows PowerShell 可先设置 `$env:TEMP` 和 `$env:TMP` 到项目的 `tmp/wails-tests`，再运行 `go test ./...`。命令行每次处理一个分集。支持 `-page`、`-ffmpeg`、`-container` 和 `-aria2`；以 `-dir` 指定已有成品目录，省略时只解析。启动桌面测试时可用 `DOWNKYI_WAILS_PROFILE` 指定独立的绝对路径，隔离测试设置和账号。

[架构](../../docs/ARCHITECTURE.md) · [当前开发计划](../../docs/PLANS.md) · [成品恢复验收要求](../../docs/SPEC.md#成品保存与恢复)
