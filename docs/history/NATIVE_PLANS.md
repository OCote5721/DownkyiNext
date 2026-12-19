# 原生版计划（已归档）

本页保留原生版的验收条件和[历史同步记录](NATIVE_SYNC_LOG.md)。当前待办见 [Wails 开发计划](../PLANS.md)。

原生版开发基线及 Windows 同步状态见 [功能进度](NATIVE_SYNC_LOG.md#功能进度)。同步时可用 [界面验收](../UI_STYLE.md#界面验收)核对导航、表单和构建渠道。公开 Beta 的版本约定见 [版本与构建号](NATIVE_ARCHITECTURE.md#版本与构建号)。

原生版的 15 项用户反馈在 macOS 上均已完成。前 12 项见 [SYNC12](NATIVE_SYNC_LOG.md#sync12) 至 [SYNC16](NATIVE_SYNC_LOG.md#sync16)，最后 3 项队列操作见 [SYNC19](NATIVE_SYNC_LOG.md#sync19)。各节同时记录 Windows 验证情况。

## Wails 迁移

先完成普通公开视频从解析到保存的 Go 路径，再接入正在开发的下载页。第一轮桌面验收用同一公开分集检查两端成品、下载进度和重新打开窗口。队列持久化和旧数据迁移按现有行为规范逐项验证。[Go 后端与运行命令](../../src/DownKyi.Wails/README.md) · [SYNC20](NATIVE_SYNC_LOG.md#sync20)

## Windows 实机验收

以 Windows `0.1.0 · Dev · Build 15` 为验收基线。已通过 15 组核心测试和 WinUI 冒烟测试。以下 5 项保留实机验收状态。 [成品与构建记录](../../archive/README.md) · [功能进度](NATIVE_SYNC_LOG.md#功能进度)

| 待验收项 | 通过条件 |
| --- | --- |
| 下载目录、本机中转和远程 Aria2 路径 | 连接另一台设备的 Aria2，确认服务器共享路径与 Windows 本机中转目录对应，成品和附件能交付到所选目录。 [SYNC01](NATIVE_SYNC_LOG.md#sync01) |
| Motrix 丢失任务状态后核验并继续下载 | 在 Motrix 中清除已落盘流的任务结果，确认应用核验并复用该流，继续剩余下载并生成可播放的成品。 [SYNC05](NATIVE_SYNC_LOG.md#sync05) |
| Motrix 暂停状态同步与失联后续传 | 在 Motrix 暂停，确认队列显示暂停并能直接继续。断开并恢复 RPC 后验证断点续传及成品完整性。 [SYNC07](NATIVE_SYNC_LOG.md#sync07) |
| 成品卷重新挂载与独立附件恢复 | 在检查点写入后中断并重新挂载独立卷，确认可认领已交付文件、完成待交付文件，字幕、弹幕和封面各保留一份。 [SYNC19](NATIVE_SYNC_LOG.md#sync19) |
| Explorer 托盘菜单 | 从任务栏托盘和隐藏图标面板分别打开菜单，验收键盘、外部点击、恢复主窗口，以及后台下载和显式退出保存。 [Windows 托盘计划](plans/2026-12-02-windows-tray.md) |

## 同步计划索引

| 工作 | 状态 | 计划或依据 |
| --- | --- | --- |
| 项目文档与历史归档 | 已整理 | 当前工程在 `src/`，旧工程在 `archive/`，原交接清单在 `docs/plans/`。归档时保留 macOS 0.1.0 构建 26 与 Windows 0.1.0 x64 成品。见 [AGENTS.md](../../AGENTS.md)和[项目入口](../../README.md)。 |
| [SYNC01](NATIVE_SYNC_LOG.md#sync01) · 品牌、成品恢复与字幕设置 | Windows 核心测试通过，部分实机场景待复验 | [原交接清单](plans/WINDOWS-SYNC-2026-12-01.txt) |
| [SYNC02](NATIVE_SYNC_LOG.md#sync02) · 下载交互、进度与托盘 | Windows 下载和表单冒烟测试通过，Explorer 托盘待验收 | [macOS 行为对齐计划](plans/2026-12-02-macos-parity.md) |
| [SYNC03](NATIVE_SYNC_LOG.md#sync03) · 下载队列与内建 DASH 传输 | Windows 双流并行与提前总量通过队列测试 | [并行传输验证](NATIVE_SYNC_LOG.md#sync03) |
| [SYNC04](NATIVE_SYNC_LOG.md#sync04) · 下载页解析与清空 | 两端已通过界面验证 | [下载页行为](NATIVE_SYNC_LOG.md#sync04) |
| [SYNC05](NATIVE_SYNC_LOG.md#sync05) · 外部 Aria2 丢失任务状态后的恢复 | Windows 独立 aria2 1.36.0 已验证，Motrix 客户端待验收 | [Motrix 恢复验证](NATIVE_SYNC_LOG.md#sync05) |
| [SYNC06](NATIVE_SYNC_LOG.md#sync06) · 下载队列气泡与构建渠道标识 | Windows 三种渠道的界面冒烟测试通过 | [界面风格](../UI_STYLE.md) · [界面验证](NATIVE_SYNC_LOG.md#sync06) |
| [SYNC07](NATIVE_SYNC_LOG.md#sync07) · 统一下载队列、手动重复下载和外部暂停同步 | Windows 队列和手动重复下载已验证，真实 Motrix 联动待验收 | [界面验收](../UI_STYLE.md#界面验收) · [行为规范](../SPEC.md#重复下载) |
| [SYNC08](NATIVE_SYNC_LOG.md#sync08) · 账号菜单状态与单行版本信息 | Windows 账号菜单及版本行验证通过 | [界面风格](../UI_STYLE.md) |
| [SYNC09](NATIVE_SYNC_LOG.md#sync09) · 传输计数与版本行对齐 | Windows 传输计数冒烟测试通过 | [界面风格](../UI_STYLE.md) |
| [SYNC10](NATIVE_SYNC_LOG.md#sync10) · 失败任务单项移除 | Windows 单项移除通过 WinUI 冒烟测试 | [失败任务操作](../SPEC.md#任务和成品) |
| [SYNC11](NATIVE_SYNC_LOG.md#sync11) · 外部 Aria2 交替暂停 | Windows 已通过队列总量测试及独立引擎暂停恢复 | [复现与验证](NATIVE_SYNC_LOG.md#sync11) |
| [SYNC12](NATIVE_SYNC_LOG.md#sync12) · 外部 Aria2 提前计算下载总量 | Windows 队列测试覆盖提前估算和实际长度修正 | [验证记录](NATIVE_SYNC_LOG.md#sync12) |
| [SYNC13](NATIVE_SYNC_LOG.md#sync13) · 队列操作、重复提醒、主题与辅助页导航 | macOS Build 42，Windows 按功能跟踪 | [界面验收](../UI_STYLE.md#界面验收) |
| [SYNC14](NATIVE_SYNC_LOG.md#sync14) · 辅助页标题栏胶囊尺寸 | macOS Build 43 | [主窗口导航](../UI_STYLE.md#主窗口导航) |
| [SYNC15](NATIVE_SYNC_LOG.md#sync15) · 退出保护、复用 WBI 签名素材和后台扫描 | macOS Build 44，Windows 按功能跟踪 | 同一会话内复用 `/nav`，各分集独立签名。验证队列保存失败、三分集共用请求、登录和退出登录、缓存过期及签名失效。 |
| [SYNC16](NATIVE_SYNC_LOG.md#sync16) · 退出提示样式和保存任务总量 | Windows 队列测试验证恢复总量和续传修正 | 暂停重开时恢复已知总量，按续传的新测量修正。 |
| [SYNC17](NATIVE_SYNC_LOG.md#sync17) · 外部 Aria2 取消确认和 FFmpeg 停止超时 | Windows 通过独立引擎取消与阻塞混流退出测试 | RPC 失联时保留任务供重试，混流子进程卡住时仍能保存队列并退出。 |
| [SYNC18](NATIVE_SYNC_LOG.md#sync18) · 同卷硬链接与跨卷直接混流 | macOS Build 47，Windows 源码已同步 | 两端保留同名保护、旧成品恢复与成功后的中转清理。 |
| [SYNC19](NATIVE_SYNC_LOG.md#sync19) · 队列写入、成品恢复及队列操作 | Windows 队列操作及附件恢复测试通过，卷重新挂载待验收 | 批量取消确认、换目录重试、分阶段进度 |
| Windows 托盘菜单 | Win32 原生弹出和 Esc 关闭通过，Explorer 实机待验收 | [托盘菜单计划](plans/2026-12-02-windows-tray.md) |
| 共用协议和下载场景测试数据 | 首批已接入两端，Swift 和 C# 的核心测试均已通过 | [成品恢复和同名冲突样本](../../tests/fixtures/media-publication.json) · [Windows 验证](NATIVE_SYNC_LOG.md#sync11) |
