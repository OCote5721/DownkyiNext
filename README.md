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

源码通过 Git 交换。每台设备使用独立的本地仓库和 FreeFileSync 配置。左侧选仓库根目录，右侧选 OneDrive 中的同名项目目录。一个任务使用两个文件夹对，分别设置局部包含过滤器。

| 范围 | 方向 |
| --- | --- |
| 仅根目录的 `DownkyiNext.bundle` | 按时间和大小比较。仅左侧独有或左侧较新时向右复制，右侧独有或较新时跳过。 |
| `release/`、`archive/wails-build*/`、`archive/wails-build*.7z`、`archive/previous-macos/`、`archive/release-before-wails-build1/`、`archive/upstream-1.6.1/`、`archive/windows-native/` | 双向同步，删除也会传播。 |

两组都排除 Git 内部目录、凭据、缓存、符号链接和 FFS 配置。旧版云盘源码退出同步范围，待验证备份后再单独整理。切换设备前先等 OneDrive 同步完成。重新打开本机 `DownkyiNext.ffs_gui` 并点击「比较」，核对两端 Build 号、覆盖及删除方向，确认后同步。双击 `DownkyiNext.ffs_batch` 会直接同步。首次切换时不要运行其他设备上的旧任务。

FFS 只复制备份文件，无法判断提交先后。更新前先确认本机 `dev` 包含远端最新提交。可用 `git bundle create DownkyiNext.bundle.tmp --branches --tags` 生成临时文件，用 `git bundle verify DownkyiNext.bundle.tmp` 验证，成功后替换仓库根目录的 `DownkyiNext.bundle`。备份包含本地分支、标签及可达提交，不含未提交的修改和成品。恢复到新目录可用 `git clone -b dev DownkyiNext.bundle DownkyiNext-restored`。恢复后若要重新连接 GitHub，需另行设置远端地址。
