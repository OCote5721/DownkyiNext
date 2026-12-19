# 架构

两端共用产品行为和测试场景，各自独立编译。公共契约见 [产品规格](../SPEC.md)，历史实现见 [archive/](../../archive/)。

## 入口与职责

| 职责 | macOS Swift | Windows C# |
| --- | --- | --- |
| 窗口、菜单与设置 | `DownKyiApp.swift`、`DownloadAppDelegate.swift`、`SettingsView.swift` | `App/MainWindow.cs`、`DownloadView.cs`、`SettingsView.cs`、`TrayIcon.cs` |
| B 站输入、播放流、账号 | `Bilibili.swift`、`AccountLibrary.swift` | `Core/BilibiliClient.cs`、`BilibiliLibrary.cs`、`Models.cs` |
| 队列、进度和历史 | `DownloadModel.swift`、`DownloadQueue.swift`、`DownloadQueueView.swift` | `Core/DownloadQueue.cs`、`JobRunner.cs`、`App/QueueViews.cs` |
| 内建下载、外部 Aria2 | `Downloader.swift`、`TransferCheckpoint.swift`、`Aria2.swift` | `Core/HttpTransfer.cs`、`AriaClient.cs` |
| 混流、附件和工具箱 | `MuxPlan.swift`、`MediaCommand.swift`、`Attachments.swift`、`Danmaku.swift`、`Toolbox.swift` | `Core/MediaProcessor.cs`、`Attachments.cs`、`Toolbox.cs` |
| 成品保存和恢复 | `MediaPublication.swift`、`DownloadModel.swift` | `Core/LocalFiles.cs`、`PublishedFileIdentity.cs`、`JobRunner.cs` |
| 用户数据 | `Preferences.swift`、`LoginStore.swift`、`DownloadModel.swift` | `App/LocalProfile.cs`、`Core/PersistenceJson.cs`、`DownloadQueue.cs` |

表中 Swift 文件位于 [src/DownKyi.Mac/Sources/DownKyiMac/](https://github.com/OCote5721/DownkyiNext/tree/7d71afad122d07089d45b1c19880450f85005ae7/src/DownKyi.Mac/Sources/DownKyiMac/)，Windows 路径相对于 [src/DownKyi.Windows/](https://github.com/OCote5721/DownkyiNext/tree/7d71afad122d07089d45b1c19880450f85005ae7/archive/DownKyi.Windows/)。

## 下载和恢复流程

1. 从视频详情获取每个分集的实际流及备用地址。入队保存选择、输出选项和中转路径。转移开始前可重新解析以获取有效地址，选择不可用时由该任务给出明确结果。
2. 在每个任务的工作目录写入媒体流和续传状态。Mac 内建下载器并行传输同一 DASH 任务的视频和音频，各自写入中间文件和续传检查点，进度按任务合计。HTTP 重开时校验资源和范围。外部 Aria2 恢复时使用已保存的任务 ID 及控制文件，在本机检查媒体文件。
3. 混流计划记录输入、字幕和弹幕轨以及输出就绪状态。同卷且支持硬链接时 FFmpeg 在中转目录混流，跨卷时直接写目标目录的临时文件。Mac 根据文件系统设备 ID 判断，Windows 查询目录句柄的卷序号和硬链接能力。混流失败时保留本地源文件，重试复用现有文件。中转目录内已经生成的完整成品可直接重试保存。
4. 保存时在目标目录准备临时成品。同卷使用硬链接，跨卷新任务使用 FFmpeg 已写好的临时成品。先记录目标和文件身份，再以不可覆盖的方式交付正式文件。重启后使用现有检查点恢复。同名文件顺延，队列保存成功后清理可丢弃的中间文件。未完成的独立附件单独补齐。 [SYNC18](NATIVE_SYNC_LOG.md#sync18)

Mac 的 `BilibiliClient` 在同一会话和主机内缓存有效的 `/nav` 响应 60 秒并合并并发请求，各分集独立签名。手动提交时，`DownloadModel` 在后台读取目标目录和已有成品，随后回到队列处理确认和入队。 [SYNC15](NATIVE_SYNC_LOG.md#sync15)

Mac 在 `DownloadJob` 保存取消意图，重开后将未确认项恢复为「取消待确认」。`Aria2Client` 通过 RPC 核实引擎中的任务已经结束或不存在，队列随后清理对应中转目录。暂停或退出时，`MediaCommand` 向 FFmpeg 发送 `SIGTERM`，等待 1.5 秒后强制结束仍在运行的子进程。队列保留已完成的源流和混流计划。 [SYNC17](NATIVE_SYNC_LOG.md#sync17)

Mac 先持久化新任务再调度，写入失败的批次可以在队列中重试保存。`MediaPublication` 在卷提供 UUID 时用它和文件记录核验重新挂载后的成品，旧检查点仍可沿用设备号。独立附件在同一任务工作目录下登记各自的交付检查点。 [SYNC19](NATIVE_SYNC_LOG.md#sync19)

## 用户数据的位置

| 数据 | macOS | Windows |
| --- | --- | --- |
| 设置与历史 | 设置使用应用标识 `org.downkyi.mac` 对应的 `UserDefaults`。下载记录写入 `~/Library/Application Support/DownKyi/history.json`，首次保存前兼容读取旧偏好中的下载记录 | `%LOCALAPPDATA%\DownKyi.Windows\settings.json` 与队列快照中的历史 |
| 登录会话 | `~/Library/Application Support/DownKyi/Account/session.json`，文件权限 `0600` | `%LOCALAPPDATA%\DownKyi.Windows\account.dat`，使用 Windows DPAPI |
| 默认任务中转与队列 | 正式安装使用 `~/Library/Application Support/DownKyi/Transfers`。在项目 `release/` 或 `tmp/` 里直接运行时使用项目 `tmp/`，队列文件在对应默认路径 | `%LOCALAPPDATA%\DownKyi.Windows\Transfers` 保存工作文件，`%LOCALAPPDATA%\DownKyi.Windows\queue.json` 保存队列 |

自定义中转目录按任务保存。Mac 使用任务 UUID 识别独立下载和对应的存档，旧记录缺少任务 UUID 时继续按文件显示。Mac 的队列快照保留失败任务与最后一次已知的进度。传输总量、对应的已接收字节数和探测标记随可选的 `transferSize` 字段保存，旧队列可在续传时补录。RPC 密钥按平台实现独立处理。Swift 与 C# 各自读取旧版本的本机数据，跨平台同步以共享行为、样本和验证结果为单位。

## 版本与构建号

- 一次双端公开发布共用产品版本和 Git 标签。首轮公开测试可使用 `0.1.0-beta.1` 和标签 `v0.1.0-beta.1`。Mac 和 Windows 各自递增可分发成品的构建号。同一个数字可以出现在两个平台，以平台、版本和构建号定位成品。
- Mac 使用 `Info.plist` 的 `CFBundleShortVersionString` 和 `CFBundleVersion`。打包前手动更新需分发成品的编号。`DownKyiBuildChannel` 取 `dev`、`beta` 或 `stable`，分别显示为 `DEV`、`BETA` 或 `RELEASE`。Beta 的轮次使用正整数 `DownKyiBetaNumber`。例如 `0.1.0-beta.2` 的包将 `CFBundleShortVersionString` 写为 `0.1.0`，在「关于」页的版本旁显示 `BETA 2`。
- Windows 从应用程序集读取产品版本和构建元数据。本次 Dev 成品记为 Build 15，后续由 `publish-dev.ps1` 依据 `release/BUILD_INFO.md` 和现有成品取下一个 Windows 构建号。项目中的 `DownKyiBuildNumber` 为起始编号。脚本先完成 x64 Native AOT 打包，再交付到 `release/` 并登记。Beta 需明确设置 `beta` 和正整数 `DownKyiBetaNumber`，正式版使用 `stable`。两端各自维护序列。分发记录包括渠道、平台构建号、源码和已完成的验收。

## 构建与测试

- macOS 使用 SwiftPM 可执行目标和当前工具链的默认构建后端。Swift 6.4 使用 Swift Build。`build.sh` 负责装配和签名应用包。Windows 使用 `App`、`Core` 和 `Tests` 三个项目，发布配置负责 Native AOT。
- Mac 成品链接时分别写入最低系统版本和构建 SDK 版本。最低版本取自 `Info.plist`，SDK 版本由当前工具链查询。可用 `xcrun vtool -show-build` 检查成品可执行文件。新系统按链接 SDK 选择原生控件外观。
- Swift XCTest 和 C# 测试入口各自通过模拟的 B 站、HTTP 和 Aria2 响应做验证。媒体案例用本机 FFmpeg 生成短样本。Windows UI 复测与计时数据见 [UI-REVIEW.md](https://github.com/OCote5721/DownkyiNext/blob/7d71afad122d07089d45b1c19880450f85005ae7/archive/DownKyi.Windows/UI-REVIEW.md)。
- 命令见 [AGENTS.md](../../AGENTS.md)。共享数据的约定在 [tests/fixtures/](../../tests/fixtures/)。
