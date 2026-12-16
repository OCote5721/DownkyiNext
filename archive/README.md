# 历史归档

Git 保留本索引和 [WinUI 3 工程](DownKyi.Windows/)，包括源码、资源、测试和旧构建脚本。该工程停止维护，不参与当前 Windows 构建。其余目录和压缩包只在本机保留。

| 目录 | 内容 |
| --- | --- |
| `upstream-1.6.1/` | DownKyi 1.6.1 的旧 WPF 源码、说明、截图和依赖包 |
| `windows-native/` | Windows C++ 实验版源码和旧构建包 |
| `previous-macos/` | 更名前的旧 macOS 构建 |
| `release-before-wails-build1/` | Wails 编号前的四批预览包、原生 Windows 成品和原交付记录 |

历次 Wails 开发成品也只在本机归档于 `archive/wails-build<N>/`（在递增 Build 向 `release/` 交付新成品前，先将上一批 `release/` 内的全部 Wails 成品与 `BUILD_INFO.md` 迁入对应编号目录，保留 macOS `.app` 及已构建的 Windows 成品包）。当前维护的代码位于 [Wails 3](../src/DownKyi.Wails/)，构建命令见 [AGENTS.md](../AGENTS.md)。
