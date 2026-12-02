# 架构

两端共用产品行为和测试场景，各自独立编译。公共契约见 [CROSS_PLATFORM.md](CROSS_PLATFORM.md)，历史实现见 [archive/](../archive/)。

## 入口与职责

| 职责 | macOS Swift | Windows C# |
| --- | --- | --- |
| 窗口、菜单与设置 | `DownKyiApp.swift`、`SettingsView.swift` | `App/MainWindow.cs`、`DownloadView.cs`、`SettingsView.cs`、`TrayIcon.cs` |
| B 站输入、播放流、账号 | `Bilibili.swift`、`AccountLibrary.swift` | `Core/BilibiliClient.cs`、`BilibiliLibrary.cs`、`Models.cs` |
| 队列、进度和历史 | `DownloadModel.swift`、`DownloadQueue.swift` | `Core/DownloadQueue.cs`、`JobRunner.cs`、`App/QueueViews.cs` |
| 内建下载、外部 Aria2 | `Downloader.swift`、`TransferCheckpoint.swift`、`Aria2.swift` | `Core/HttpTransfer.cs`、`AriaClient.cs` |
| 混流、附件和工具箱 | `MuxPlan.swift`、`MediaCommand.swift`、`Attachments.swift`、`Danmaku.swift`、`Toolbox.swift` | `Core/MediaProcessor.cs`、`Attachments.cs`、`Toolbox.cs` |
| 成品保存和恢复 | `MediaPublication.swift`、`DownloadModel.swift` | `Core/LocalFiles.cs`、`PublishedFileIdentity.cs`、`JobRunner.cs` |
| 用户数据 | `Preferences.swift`、`LoginStore.swift`、`DownloadModel.swift` | `App/LocalProfile.cs`、`Core/PersistenceJson.cs`、`DownloadQueue.cs` |

表中 Swift 文件位于 [src/DownKyi.Mac/Sources/DownKyiMac/](../src/DownKyi.Mac/Sources/DownKyiMac/)，Windows 路径相对于 [src/DownKyi.Windows/](../src/DownKyi.Windows/)。

## 下载和恢复流程

1. 从视频详情获取每个分集的实际流及备用地址。入队保存选择、输出选项和中转路径。转移开始前可重新解析以获取有效地址，选择不可用时由该任务给出明确结果。
2. 在每个任务的工作目录写入媒体流和续传状态。HTTP 重开时校验资源和范围。外部 Aria2 恢复时使用已保存的任务 ID 及控制文件，在本机检查媒体文件。
3. 混流计划记录输入、字幕和弹幕轨以及输出就绪状态。混流失败时保留本地源文件，重试复用现有文件。成品已生成时可以直接重试保存。
4. 保存时在目标目录准备临时成品，先记录目标和文件身份，再以不可覆盖的方式交付正式文件。重启后通过检查点恢复。同名文件顺延，队列保存成功后清理可丢弃的中间文件。未完成的独立附件单独补齐。

## 用户数据的位置

| 数据 | macOS | Windows |
| --- | --- | --- |
| 设置与历史 | 应用标识 `org.downkyi.mac` 对应的 `UserDefaults` | `%LOCALAPPDATA%\DownKyi.Windows\settings.json` 与队列快照中的历史 |
| 登录会话 | `~/Library/Application Support/DownKyi/Account/session.json`，文件权限 `0600` | `%LOCALAPPDATA%\DownKyi.Windows\account.dat`，使用 Windows DPAPI |
| 默认任务中转与队列 | 正式安装使用 `~/Library/Application Support/DownKyi/Transfers`。在项目 `release/` 或 `tmp/` 里直接运行时使用项目 `tmp/`，队列文件在对应默认路径 | `%LOCALAPPDATA%\DownKyi.Windows\Transfers` 保存工作文件，`%LOCALAPPDATA%\DownKyi.Windows\queue.json` 保存队列 |

自定义中转目录按任务保存。RPC 密钥按平台实现独立处理。Swift 与 C# 各自读取旧版本的本机数据，跨平台同步以共享行为、样本和验证结果为单位。

## 构建与测试

- macOS 使用 SwiftPM 可执行目标，`build.sh` 负责装配和签名应用包。Windows 使用 `App`、`Core` 和 `Tests` 三个项目，发布配置负责 Native AOT。
- Swift XCTest 和 C# 测试入口各自通过模拟的 B 站、HTTP 和 Aria2 响应做验证。媒体案例用本机 FFmpeg 生成短样本。Windows UI 复测与计时数据见 [UI-REVIEW.md](../src/DownKyi.Windows/UI-REVIEW.md)。
- 命令见 [AGENTS.md](../AGENTS.md)。共享数据的约定在 [tests/fixtures/](../tests/fixtures/)。
