# 原生版历史资料

此目录已归档。旧文档中的构建号、待办和同步流程仅适用于当时的原生工程。Wails 开发不再追加 SYNC 编号。

这里保留迁移到 Wails 3 前的 Swift 和 WinUI 3 实现地图、同步记录与测试基线。日常开发从 [Wails 工程](../../src/DownKyi.Wails/README.md)和[变更记录](../../CHANGELOG.md)开始。

- [原生版架构](NATIVE_ARCHITECTURE.md)记录构建、源码入口和用户数据位置。
- [原生版同步记录](NATIVE_SYNC_LOG.md)保留 `SYNC01` 至 `SYNC20` 的实现和实机测试记录。
- [原生版计划](NATIVE_PLANS.md)保留 Windows 实机验收范围和交接索引。[原始计划与交接清单](plans/)
- [DownKyi 1.6.1 遗留问题](LEGACY_FIXES.md)记录上游行为和原生版修复，供 Wails 回归验证。

## 原生工程的位置

SwiftUI 源码位于 `archive/DownKyi.Mac/`，Build 48 成品位于 `archive/swift-build48/DownKyiNext.app`。WinUI 3 源码、测试与脚本位于 `archive/DownKyi.Windows/`。这些文件由本地归档和云盘管理，当前 Git 检出不含归档目录。

历史命令保留当时的路径。源码链接指向迁移前的提交 `7d71afa`，也可在本机用 `git show 7d71afa:src/DownKyi.Mac/README.md` 或 `git show 7d71afa:archive/DownKyi.Windows/README.md` 查阅。见 [Swift 工程说明](SWIFT.md)和[命令归档](NATIVE_COMMANDS.md)。
