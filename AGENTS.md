# DownKyi Next 项目指南

## 维护范围

- 唯一开发入口是 [src/DownKyi.Wails/](src/DownKyi.Wails/README.md)。macOS 和 Windows 共用 Go 核心与 Vue、TypeScript 前端。窗口、菜单、对话框、文件和凭据等平台差异放在平台入口。
- SwiftUI 和 WinUI 3 工程及 Swift 成品已归档，不参与开发、构建或验收。Windows 需求统一在 Wails 工程处理。历史资料中的命令、计划、版本和双端同步流程均已停用。
- 旧版数据兼容由 Wails 维护。保留旧配置目录名和迁移逻辑。格式变更覆盖缺失字段、迁移失败和重启恢复，使用脱敏副本或合成样本。

## 文档与目录

- [架构](docs/ARCHITECTURE.md)记录入口和数据流，[规格](docs/SPEC.md)记录产品行为，[界面规范](docs/UI_STYLE.md)记录交互和验收条件。行为或结构改变时同步相应文档。
- [CHANGELOG.md](CHANGELOG.md)是唯一日常变更日志。未交付改动放在「未发布」，交付时归入对应 Build。共用改动只写一次，平台差异按需注明。
- [开发计划](docs/PLANS.md)只列待实现和待验收项。[原生版资料](docs/history/README.md)仅供查阅，不追加 SYNC 编号。
- 根目录 `tests/` 仅存放本机资料和原始截图，不纳入 Git。自动化测试使用随源码提交的脱敏样本，不依赖本机目录。
- `tmp/` 存放构建中间文件和测试产物，`release/` 存放当前交付和构建记录。`archive/` 和 `release/` 整体由 FreeFileSync 双向同步，Git 均忽略。原生工程所在位置见[历史资料](docs/history/README.md)。

## 开发与验收

从仓库根目录进入工程。工具链和平台依赖见 [Wails 工程说明](src/DownKyi.Wails/README.md)。首次检出先生成绑定和前端资源，再单独运行 Go 测试。

```sh
cd src/DownKyi.Wails
wails3 build
go test ./...
go vet ./...
```

- 用 `wails3 dev` 开发，交付时用 `wails3 package` 打包。Go 测试覆盖下载逻辑，界面改动按需验证。涉及 WebView、系统窗口、目录、托盘和安装的行为分别在目标平台验收，注明模拟检查和实测范围。
- 日常仅构建 macOS。签名验证通过后将 DEV 成品放在 `release/DownKyiNext-Wails.app`。仅在 Windows 实机测试或准备发布时构建 Windows。同批交付共用 [版本及 Build 号](src/DownKyi.Wails/build/version.json)。
- 递增 Build 并向 `release/` 交付新成品前，先将 `release/` 中上一批全部 Wails 成品（含 macOS `.app` 与已构建的 Windows ZIP）及 `release/BUILD_INFO.md` 归档到本机 `archive/wails-build<N>/`（同步调整 `BUILD_INFO.md` 中的相对链接），再替换 `release/` 并在新版 `release/BUILD_INFO.md` 中链接上一 Build 归档。同一 Build 内微调复打仅替换对应平台成品与记录。新增功能、重要修复或阶段验收递增一次，跨版本不重置。调试、重打包、补平台包和文档修改沿用原号。
- DEV 交付先验证并本地提交，再从 Wails 工程运行 `wails3 package` 和 `node build/promote.mjs`。同一目标复打加 `--replace`。按[工程说明](src/DownKyi.Wails/README.md#本地-dev-交付)核对关于页、交付记录和归档链接。普通编译不触碰交付目录，BETA 和 RELEASE 另行处理。
- 安装与运行说明统一维护在 [README](README.md#下载与安装)，发布说明直接链接到该章节。发行包保留[项目许可](LICENSE)，不单独生成或分发安装文档。在本机 `release/BUILD_INFO.md` 记录版本、平台、Git 提交或标签、工作区状态和实际验证结果。纯文档或仓库整理无需递增 Build。

## Git 工作流程

- 保留现有仓库历史。`main` 保存已验证的稳定基线，日常在 `dev` 开发，较大独立功能可从 `dev` 建立 `feature/*`。验证后将功能合回 `dev`，形成稳定节点时再合入 `main`。
- 开始前查看分支、工作区和暂存区。每次完成开发并通过相应验证后，按职责自动创建本地提交。只暂存本次相关改动，保留其他工作。提交前检查暂存差异、`git diff --cached --check` 和敏感信息，提交后复查状态。
- 用中文描述提交目的，前缀采用 `feat:`、`fix:`、`refactor:`、`style:`、`test:`、`docs:` 或 `chore:`。不提交账号凭据、个人目录、依赖缓存、生成绑定或交付成品。
- 重要节点用附注标签标记，例如 `v0.1.0-dev.27`、`v0.1.0-beta-build50`、`v0.1.0`。普通 Build 用提交和变更日志追踪。当前仅本地管理，未经用户明确授权不添加远端、不推送或发布。

## 本机备份

本机根目录有 DownkyiNext 的 FFS 备份配置时，仅在本轮工作收尾时按 [OneDrive 备份说明](docs/BACKUP.md)刷新并验证一次 `DownkyiNext.bundle`。中间提交、测试和复打不单独刷新。先核对当前分支为 `dev`，并用 `git ls-remote origin refs/heads/dev` 和 `git merge-base --is-ancestor` 确认远端最新提交已包含在本机分支中。无法确认时保留已有备份。不要自动运行 FFS、推送 Git 或清理云盘。

## 临时协作

当 `tmp/collaboration/WORKFLOW.md` 存在时，开发或审查前先阅读该文件，按其中的分工交接当前任务。移走该文件后恢复常规流程。
