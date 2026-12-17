# DownKyi Next

DownKyi Next 是基于 leiurayer 的 DownKyi 1.6.1 重构的 B 站下载工具。当前开发在 [Wails 3 工程](src/DownKyi.Wails/)，macOS 和 Windows 共用 Go 后端与 Vue、TypeScript 界面。

```sh
cd src/DownKyi.Wails
wails3 dev
```

Wails 两端共用业务逻辑和页面布局。macOS 参考 SwiftUI，Windows 以 Build 31 的 WinUI 3 风格为基准，使用 Vue、CSS 和 Fluent 2 Web Components。[界面规范](docs/UI_STYLE.md) · [Build 32 Windows 实机检查清单](docs/PLANS.md#windows-build-32)

已接入视频解析、下载队列、设置、账号和工具箱。本地成品与实测范围记录在 `release/BUILD_INFO.md`，构建产物不纳入 Git。想学习 Wails 3，可以沿输入框一路读到 TypeScript 绑定和 Go 下载队列。 [源码阅读顺序](src/DownKyi.Wails/README.md#从输入框开始读源码)

## 项目文档

- [项目指南](AGENTS.md)记录目录与开发约定，[架构](docs/ARCHITECTURE.md)记录源码入口和数据流。
- [产品规格](docs/SPEC.md)和[界面规范](docs/UI_STYLE.md)记录功能与验收行为。
- [变更记录](CHANGELOG.md)是 Wails 3 唯一的日常开发日志，按 Build 倒序排列。[开发计划](docs/PLANS.md)只跟踪待实现和待验收事项。
- [运行说明](docs/INSTALL.md)介绍 Wails 的启动与下载流程。[SwiftUI 工程](src/DownKyi.Mac/)仅供只读对照，[WinUI 3 工程](archive/DownKyi.Windows/)已归档。[历史资料](docs/history/README.md)保留旧版设计和验收记录。

## 版本管理

`main` 保存稳定基线，日常开发使用 `dev`。首个纳入 Git 的 Wails 基线为 `v0.1.0-dev.27`。两端共用 [版本配置](src/DownKyi.Wails/build/version.json)。本地提交与重要节点标签的约定见 [Git 工作流程](AGENTS.md#git-工作流程)。

[项目许可](LICENSE)
