# 架构

`src/DownKyi.Wails/` 是开发入口。Wails 3 加载 Vue 和 TypeScript 界面，macOS 由 WebKit 渲染，Windows 由 WebView2 渲染。下载区、队列卡片和设置表单共用 Vue 页面。macOS 使用 AppKit 原生窗口与菜单，Windows 通过 WebView2 呈现 WinUI 3 风格，无需引入 Windows App SDK。 [界面参考](UI_STYLE.md)

## 入口与职责

| 入口 | 职责 |
| --- | --- |
| `main.go` | 组合服务、创建应用窗口和系统入口，处理关闭窗口并接入退出流程。 |
| `exit.go` | 协调普通退出、长按确认和下载完成自动退出。串行处理退出请求，等待媒体清理及下载保存，保存成功或用户明确放弃后放行系统退出。 |
| `tray.go` | 汇总运行任务数与速度。两端共用显示、导航和退出命令，前端保留弹窗保护，退出走队列保存流程。 |
| `tray_darwin.go`、`tray_darwin.m` | AppKit 管理菜单栏图标与原生菜单。右击或 Control 点击按下时将菜单挂到 NSStatusItem，由系统定位，关闭后解除关联以恢复左击。合并队列事件，主线程更新工具提示与任务数。 |
| `tray_windows.go` | 保留 Win32 通知图标和备用菜单。独立 WebView2 窗口通过 `/?tray` 仅加载 TrayMenu，接收主题、字体和运行任务数。Go 校验动作来源并复用主窗口导航和退出流程。 |
| `frontend/src/App.vue` | 订阅队列变更并将快照传给页面。按 `transfer.ts` 的传输条件统一计算下载页和队列页的传输数。 |
| `toolbar_darwin.go`、`toolbar_darwin.m` | 主线程接入 AppKit 工具栏，Vue 同步选中项、主题、弹窗与账号状态，原生操作通过 `navigation:open` 事件返回。 |
| `windows_layout.go`、`frontend/src/components/flyout.ts` | Go 计算含窗口装饰的最小尺寸和托盘物理坐标。Vue 弹出菜单在 CSS 视口内按设备像素对齐，分辨率变化时收起。 |
| `toolbar_windows.go` | 启动时按系统版本、Wails 能力和透明度设置决定是否请求材质。主窗口启动和重新聚焦、托盘展开时分别读取各自的 DWM 背景属性，未取得期望类型则保持实色。Windows 10 跳过自定义标题栏与边框颜色。 |
| `queuemenu_darwin.go`、`queuemenu_darwin.m` | 主线程弹出系统菜单，返回所选索引或取消状态。Vue 按菜单会话和递增序号传递禁用状态，AppKit 在菜单跟踪期间忽略过期更新，Vue 执行前复核命令。通过 AppKit 呈现队列与设置警告，`ActionMenu.vue` 提供网页回退，并用于 Windows 顶部「更多」菜单。 |
| `frontend/src/components/AuxiliaryHeader.vue` | 账号页和工具箱共用的标题与返回入口，返回目标由 App.vue 维护。工具箱与设置共用 SettingNumber、SelectMenu 和 PathLabel。 |
| `frontend/src/components/SelectMenu.vue` | 统一选择器接口，从 App.vue 注入平台。macOS 使用 WebKit 的 `<select>`，Windows 各页共用同一 Vue 列表并处理边界、滚动与键盘焦点。 |
| `frontend/src/components/settings/`、`frontend/src/fluent/` | 设置表单封装 Vue 数据绑定与保存事件。Windows 动态加载本地 Fluent UI Web Components，Fluent 主题变量只作用于设置页。macOS 和组件加载失败时沿用原有表单控件。 |
| `frontend/src/fluent/windows-winui3.css`、`frontend/src/windows-toolbar.css` | 前者定义 Windows 全局配色、按钮、设置卡片和队列样式，后者处理原生标题栏下方的主导航。平台规则限定在 Windows，通用布局由 `frontend/public/style.css` 提供。 |
| `frontend/src/components/WarningDialog.vue` | 队列和设置共用确认流程。macOS 调用 `ConfirmAction`，Windows 和原生不可用时使用页面内模态弹窗。 |
| `frontend/src/components/LoginDialog.vue` | 扫码弹窗，负责获取二维码、轮询状态与取消请求。 |
| `frontend/src/components/NamePreview.vue` | 等待输入短暂停顿后调用 Go 的 `download.PreviewName`，使用成品命名函数并忽略过期响应。 |
| `frontend/src/settingsReset.ts` | 从 `queue.DefaultSettings()` 提供的初始设置中选取当前分类的字段。 |
| `frontend/src/DownloadInput.vue` | 接收输入、解析并选择分集，向后端提交任务。 |
| `previewservice.go`、`desktopservice.go` | 将 Go 方法暴露为 Wails 绑定，封装目录对话框和队列操作。 |
| `download/ratelimit.go` | 每个下载服务共享一个媒体限速器。`copyStream` 在响应体和缓冲区间按实际读取量节流，等待额度不计入网络超时。更新速率会释放旧等待者。 |
| `frontend/src/useUpdates.ts`、`updates.go` | Vue 管理定时检查与提示。Go 按渠道比较 GitHub Release 版本并筛选本机 ZIP，缓存文件名与 SHA-256。DEV 和 Beta 遇到 API 限流时从公开发布页及附件区提取标签和对应摘要。 |
| `frontend/src/components/UpdateDialog.vue`、`update_download.go` | 后端按已校验的标签和文件名构造地址，独立客户端仅允许 GitHub HTTPS 下载域名跳转。临时文件与目标同目录，校验后改名。`update_arch.go` 在摘要核对成功后限量读取 ZIP 内 Windows 主程序的 PE 头，检查机器类型，不执行文件。Windows 及备用 Vue 弹窗通过 `updates:progress` 接收进度，取消和退出时中止请求。 |
| `update_dialog_darwin.go`、`update_dialog_darwin.m` | macOS 用原生 NSAlert 展示更新选择、进度和结果。复用系统保存窗口和共用下载逻辑。AppKit 主线程更新 NSProgressIndicator，按下载会话区分回调，进度弹窗关闭后再显示结果。 |
| `queue/diagnostics.go`、`diagnostics.go` | 只收集白名单字段，事件在队列锁内截取并按容量淘汰。B 站请求、媒体、附件和 Aria2 RPC 从 `download.FailureInfo` 读取分类、固定来源及数值。保留原始错误链供内部重试与缺失任务判断使用，导出时不写入 URL、凭据或响应原文。其他错误保留通用分类。导出时生成独立结构，经临时文件写入再重命名。诊断事件不进入队列快照。 |
| `queue/` | 保存设置和任务，调度并发，处理暂停、继续、取消和原生版导入。 |
| `internal/mediatool/` | FFmpeg 与 FFprobe 共用命令入口。Windows 禁止子进程创建控制台，保留输出捕获和超时取消。 |
| `download/` | B 站接口、播放流、HTTP／Aria2 传输、FFmpeg 混流、文件交付和恢复。 |
| `accountservice.go`、`toolservice.go` | 账号列表、扫码登录和本地媒体工具的桌面入口。 |
| `cmd/downkyi/` | 可独立验证解析和下载的命令行，与桌面共用下载核心。 |
| `build/`、`Taskfile.yml` | 生成 TypeScript 绑定、Vite 开发模式、平台构建与打包。 |

## 下载数据流

1. `DownloadInput.vue` 的提交函数调用 `PreviewService.Parse`。Go 返回视频详情、分集和初始选择。手动解析播放流时返回实际可用组合。[接口错误分类](../src/DownKyi.Wails/download/failure.go)在解析业务数据前识别验证标记，播放流筛选使用同一错误结构。Vue 从 Wails 的 `Error.cause.failure` 识别请求限制并停止本批解析。
2. `DesktopService.Enqueue` 将分集和设置送给 `queue.Queue`。任务成功写入快照后调度。方法返回去重后实际新增的任务数，供下载页显示反馈。队列通过 `downloads:changed` 提醒 Vue 读取新快照。
3. `download.Service.Run` 优先恢复 `publication.json` 中的成品和附件，其次读取 `mux.json` 中的本地混流计划。没有可用记录的新任务才解析播放地址，从 HTTP 检查点续传或恢复外部 Aria2 任务。
4. [混流计划](../src/DownKyi.Wails/download/mux_plan.go)在调用 FFmpeg 前写入任务目录。重试时校验任务选项、源文件与附件身份，使用当前 FFmpeg 路径和目标目录。源文件已变动时停止并提示。
5. 交付前先记录文件身份和预定名称。同名时顺延编号。恢复时核对已交付文件，继续完成未交付的附件。队列保存完成结果后清理中转。

[队列操作](../src/DownKyi.Wails/queue/actions.go)先保存整批操作，再通知运行中的任务停止。等待外部引擎时释放队列锁，收到回复后按任务 ID 合并结果。运行中约每 5 秒随进度更新队列快照，阶段变化和总量修正时立即保存。重启后显示最近保存的进度，续传位置由下载器根据本机文件或外部引擎重新核验。

Wails 使用平台用户配置目录中的 `DownKyiNext.Wails`。队列与设置存于 `queue.json`，登录会话存于 `session.dat`，任务独立中转位于 `transfers/` 或用户选择的中转位置。Windows 使用 DPAPI 保护登录会话与 Aria2 密钥。macOS 的配置及会话文件使用当前用户权限。

原生版导入读取设置、记录、未完成任务和登录会话。可验证的内建下载数据复制进 Wails 中转并续传，原目录保留以便回退。迁移时不接管旧外部引擎的 GID。导入逻辑保留在 Wails 后端，旧工程无需参与。 [原生版数据位置](history/NATIVE_ARCHITECTURE.md#用户数据的位置)

## Wails 3 桌面能力

以下结论按 [go.mod](../src/DownKyi.Wails/go.mod) 锁定的 Wails v3.0.0 核对。表中区分当前实现与后续可复用的接口，产品行为以[规格](SPEC.md)为准。

| 能力 | 项目现状与复用建议 |
| --- | --- |
| [单实例](https://v3.wails.io/guides/single-instance/) | [main.go](../src/DownKyi.Wails/main.go) 已按配置目录生成 `SingleInstance.UniqueID`，重复启动呼出主窗口。保持不同配置目录相互隔离。 |
| [应用生命周期](https://v3.wails.io/concepts/lifecycle/) | 已用 `WindowClosing` 隐藏窗口、`ShouldQuit` 协调退出、`OnShutdown` 停止更新下载。[exit.go](../src/DownKyi.Wails/exit.go) 负责保存队列和等待工具箱，重启更新也要走这条路径。 |
| [自动更新](https://v3.wails.io/tutorials/04-self-update-a-wails-app/) | macOS 使用 `app.Updater`、自定义 `Provider` 和 `WindowNone`。Windows 构建时嵌入独立的 Go 更新助手，处理多文件发行包。两端共用版本选择、GitHub 限流回退、下载和退出协调。 |
| [系统通知](https://v3.wails.io/features/notifications/overview/) | [queue/results.go](../src/DownKyi.Wails/queue/results.go) 在队列锁内按任务汇总本批结果，锁外提交给 [notifications.go](../src/DownKyi.Wails/notifications.go)。仅开启后初始化 Wails 通知服务，macOS 在用户操作时申请权限，Windows 注册当前用户激活入口并在独立线程提交 WinRT 通知。接口成功不能保证系统显示横幅。 |
| [Dock 与任务栏](https://v3.wails.io/features/platform/dock/) | [progress.go](../src/DownKyi.Wails/progress.go) 与托盘共用合并后的队列快照。macOS 通过 `NSDockTile` 绘制进度，Windows 在主窗口线程调用 `ITaskbarList3`，还原窗口时重新应用。 |
| [开机启动](https://v3.wails.io/features/autostart/basics/) | 当前未启用。若有需求，优先用 `app.Autostart`。macOS 13+ 的应用包优先走 SMAppService，Windows 使用当前用户的 Run 注册表项。 |
| [系统主题](https://v3.wails.io/reference/events/) | 前端已有 CSS 媒体查询和 Fluent 主题监听。原生窗口若需要随系统实时刷新，可用 `events.Common.ThemeChanged` 和 `app.Env.IsDarkMode()`。仅在跟随系统时应用，保留显式浅色、深色及材质回退。 |

### 应用内更新

1. [下载服务](../src/DownKyi.Wails/update_download.go)只接受最近一次检查返回的标签和附件。支持安装时暂存到私有临时目录，同一会话可以复用。手动导出与安装各自复核 GitHub SHA-256。当前信任 GitHub 的发行权限和附件摘要，不另设发布私钥。
2. [安装协调](../src/DownKyi.Wails/update_install.go)与普通退出共用互斥标记。用户确认后等待下载和工具箱空闲，在队列锁内停止接收新任务并保存。取消、保存失败或启动助手失败时重新开放队列。安装入口不接收前端提供的路径和摘要。
3. [macOS](../src/DownKyi.Wails/update_install_darwin.go) 在读取会话和队列前通过 `updater.HandleHelperMode()` 分流。Wails 负责按摘要验证、解压和整体替换。重启前核对应用标识、版本与 Build、主程序架构和临时签名。若已有同名 `.bak` 则停止。Wails 对替换、校验或启动命令失败尝试恢复，无法确认 `open -n` 成功后应用是否又崩溃。
4. [Windows 构建任务](../src/DownKyi.Wails/build/windows/Taskfile.yml)将同架构的资源文件同时链接进主程序与助手。助手的清单指定 `asInvoker`，避免 Windows 将它识别为需要提权的安装程序。[主程序](../src/DownKyi.Wails/update_install_windows.go)将内嵌的 [Updater.exe](../src/DownKyi.Wails/cmd/updatehelper/main_windows.go) 释放到程序旁的随机临时目录。助手从父进程确定安装目录，通过管道读取 ZIP 路径、摘要及包类型。它在父进程退出前复核摘要、PE 架构和[文件范围](../src/DownKyi.Wails/internal/winupdate/package.go)，完成解压并反馈就绪。缺少明确的安装指令或父进程未及时退出时不替换。
5. Windows 先备份再逐项替换，最后更新主程序，遇到文件错误或新版在确认前退出则逆序恢复。新版主视图成功读取队列后回传 PID。60 秒仍未确认且进程存活时保留备份并提示检查，避免覆盖运行中的程序。断电和助手进程异常终止后的自动恢复尚未实现。

## 构建与测试

开发模式由 Vite 提供界面。生产构建先生成前端资源，再嵌入桌面程序。开发成品输出到 `tmp/wails-build/bin/`。 [工程说明](../src/DownKyi.Wails/README.md)

Go 测试覆盖输入和 WBI、DASH 备用地址、续传校验、同名保护、已交付文件恢复、队列重启与原生数据导入。涉及目录、系统窗口、托盘或安装的功能在各平台成品上验收。 [验证状态](PLANS.md)

## 版本与构建号

Beta 标识采用 `版本-beta-build构建号`，例如 `0.1.0-beta-build50`。产品版本变更时 Build 号继续递增。系统版本字段保留数字格式，「关于」分开展示版本、渠道和 Build 号。

日常 DEV 构建交付 `release/DownKyiNext-Wails.app` 和对应 ZIP，不再创建版本子目录。Windows 仅在实机测试或准备发布时构建。同一批 Wails 交付的 macOS 与 Windows 成品共用产品版本和 Build 号。发布前在 [build/version.json](../src/DownKyi.Wails/build/version.json) 分配下一个 Build 号，跨产品版本继续递增。本地开发和未交付的重试沿用当前配置。打包任务从同一份信息生成 macOS 包版本和 Windows 文件版本，「关于」也读取这份信息。

在 `release/BUILD_INFO.md` 记录平台、版本、Build 号、Git 提交、工作区状态和实际验证结果。递增 Build 交付前，先将上一批全部 Wails 成品和构建记录移入 `archive/wails-build<N>/`，修正记录中的相对链接，再替换 `release/` 中的成品，并在新构建记录中链接上一批归档。[DEV 交付脚本](../src/DownKyi.Wails/build/promote.mjs)在临时目录验证后切换目录，同一 Build 微调复打只替换目标平台并保留其他包。Go 链接器仅对 DEV 注入时间和可用的提交号。交付脚本核对后写入构建记录，关于页仅显示版本、渠道和 Build，诊断与更新仍使用原有 BuildInfo。`archive/` 和 `release/` 通过 FreeFileSync 双向同步，均不纳入 Git。Git 以 [重要节点标签](../AGENTS.md#git-工作流程)标记可回溯的源码基线。
