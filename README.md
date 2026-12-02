# DownKyi Next

基于 leiurayer 的 DownKyi 1.6.1 重构，独立维护。当前维护 macOS Swift 版和 Windows C# 版。

| 平台 | 技术栈 | 工程 | 本地构建产物 |
| --- | --- | --- | --- |
| macOS | Swift、SwiftUI、AppKit | [DownKyi.Mac](src/DownKyi.Mac/) | `release/DownKyiNext.app` |
| Windows | C#、WinUI 3、Native AOT | [DownKyi.Windows](src/DownKyi.Windows/) | `release/DownKyiNext.Windows-<版本>-win-x64` |

macOS 构建和测试分别运行 `./src/DownKyi.Mac/build.sh` 和 `./src/DownKyi.Mac/build.sh test`。Windows 构建参见 [Windows 说明](src/DownKyi.Windows/README.md)。本项目使用 `tmp/` 存放临时文件，`release/` 存放构建成品。

## 维护文档

- [项目指南](AGENTS.md)和[架构](docs/ARCHITECTURE.md)
- [产品规格](docs/SPEC.md)和[双端统一规范](docs/CROSS_PLATFORM.md)
- [计划](docs/PLANS.md)和[双端同步记录](docs/SYNC_LOG.md)
- [共用测试数据](tests/fixtures/)

历史参考和旧成品保留在本地，目录说明见 [archive/](archive/README.md)。

[项目许可](LICENSE)
