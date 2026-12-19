# DownKyi Next

DownKyi Next 是基于 leiurayer 的 DownKyi 1.6.1 重构的 B 站下载工具。当前开发在 [Wails 3 工程](src/DownKyi.Wails/)，macOS 和 Windows 共用 Go 后端与 Vue、TypeScript 界面。

```sh
cd src/DownKyi.Wails
wails3 dev
```

Wails 两端共用业务逻辑和页面布局。macOS 参考 SwiftUI，Windows 以 Build 31 的 WinUI 3 风格为基准，使用 Vue、CSS 和 Fluent 2 Web Components。[界面规范](docs/UI_STYLE.md) · [Windows 实机检查清单](docs/PLANS.md#windows-build-42)

已接入视频解析、下载队列、设置、账号和工具箱。本地成品与实测范围记录在 `release/BUILD_INFO.md`，构建产物不纳入 Git。想学习 Wails 3，可以沿输入框一路读到 TypeScript 绑定和 Go 下载队列。 [源码阅读顺序](src/DownKyi.Wails/README.md#从输入框开始读源码)

## 项目文档

- [项目指南](AGENTS.md)记录目录与开发约定，[架构](docs/ARCHITECTURE.md)记录源码入口和数据流。
- [产品规格](docs/SPEC.md)和[界面规范](docs/UI_STYLE.md)记录功能与验收行为。
- [变更记录](CHANGELOG.md)是 Wails 3 唯一的日常开发日志，按 Build 倒序排列。[开发计划](docs/PLANS.md)只跟踪待实现和待验收事项。
- [运行说明](docs/INSTALL.md)介绍 Wails 的启动与下载流程。[SwiftUI 工程](src/DownKyi.Mac/)仅供只读对照，[WinUI 3 工程](archive/DownKyi.Windows/)已归档。[历史资料](docs/history/README.md)保留旧版设计和验收记录。

## 版本管理

`main` 保存稳定基线，日常开发使用 `dev`。首个纳入 Git 的 Wails 基线为 `v0.1.0-dev.27`。两端共用 [版本配置](src/DownKyi.Wails/build/version.json)。本地提交与重要节点标签的约定见 [Git 工作流程](AGENTS.md#git-工作流程)。

[项目许可](LICENSE)

## 可选的 OneDrive 备份

使用 Python 3.9+ 和 FreeFileSync 14.14。每台设备在仓库根目录执行一次 `python3 scripts/sync_cloud.py --configure "<云盘中的 DownkyiNext 目录>"`，Windows 可将 `python3` 换成 `py -3`。这会重建本机的 `DownkyiNext.ffs_gui`、`DownkyiNext.ffs_batch` 和离线备份，不会启动同步。两端使用同一份云盘项目，保留原目录结构。首次运行前请让 OneDrive 完成下载。

- 先用 `python3 scripts/sync_cloud.py --preview` 打开 FreeFileSync，点击「比较」。首次同步可能缺少共同数据库，重点核对两边的 Build 号、成品覆盖和删除方向。有冲突时先保留两个版本。确认后可在同一窗口同步，后续也可用 `python3 scripts/sync_cloud.py --run` 运行一次批处理。
- 启动脚本会检查当前分支、工作区和远端。仅当本机在干净的 `dev` 且提交与 `origin` 上的 `dev` 一致时，才把 Git 源文件和经验证的 `.git-backup.bundle` 单向镜像到云盘。Bundle 包含本地分支和标签可达的历史。直接打开静态 FFS 文件会跳过检查，并沿用生成时的文件清单和 Bundle。
- `release/` 与 `archive/` 下的 Wails 构建及原有本地历史资料双向同步，删除也会传播。覆盖和删除的旧文件按时间戳保留在本机仓库旁的 `.DownkyiNext-ffs-versions/`，保存期设为 30 天。归档的 WinUI 3 源码仍由 Git 管理。原始截图、凭据、缓存、临时目录和符号链接不参与资料同步。
- 关闭正在使用的成品，等一台设备和 OneDrive 同步完成再切换设备。恢复 macOS 应用后需重新验证签名和执行权限。
