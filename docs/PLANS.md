# 计划

每项计划记录范围、两端状态和可复查的验收条件。实现细节或验证发生变化时更新对应计划和 [SYNC_LOG.md](SYNC_LOG.md)。

| 工作 | 状态 | 计划或依据 |
| --- | --- | --- |
| 项目文档与历史归档 | 已整理 | 当前工程在 `src/`，旧工程在 `archive/`，原交接清单在 `docs/plans/`。归档时保留 macOS 0.1.0 构建 26 与 Windows 0.1.0 x64 成品。见 [AGENTS.md](../AGENTS.md)和[项目入口](../README.md)。 |
| [SYNC01](SYNC_LOG.md#sync01) · 品牌、成品恢复与字幕设置 | Windows 验收待补 | [原交接清单](plans/WINDOWS-SYNC-2026-12-01.txt) |
| [SYNC02](SYNC_LOG.md#sync02) · 下载交互、进度与托盘 | macOS 对齐和 Windows 托盘待排期 | [macOS 行为对齐计划](plans/2026-12-02-macos-parity.md) |
| Windows 托盘菜单 | 待排期 | [托盘菜单计划](plans/2026-12-02-windows-tray.md) |
| 共用协议和下载场景测试数据 | 已定目录，待用例接入 | [tests/fixtures/](../tests/fixtures/) |

本轮仅设置计划与文档。各平台的代码变更和实机验收按后续任务进行。
