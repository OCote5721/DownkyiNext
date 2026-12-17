# 开发与验收计划

本页只跟踪未完成的工作。已交付功能见[变更记录](../CHANGELOG.md)，当前成品的验证范围见本机 `release/BUILD_INFO.md`。验收依据为[产品规格](SPEC.md)和[界面规范](UI_STYLE.md)。

## 待验收和完善

| 工作 | 通过条件 |
| --- | --- |
| [Windows Build 32](#windows-build-32) | 在 Windows 11 实机复核移除图标、两类选择器和标题栏，完成缩放与键盘检查。 |
| Beta 前界面复查 | macOS 对照 SwiftUI Build 48 截图，Windows 以 Wails Build 32 为实测起点，检查浅色、深色和系统缩放。覆盖最小窗口长简介与入队提示、队列展开和菜单、设置退焦、中文输入及扫码弹窗。 |
| 首个 Beta 的应用命名 | 在首个实际 BETA 包上核对两端系统显示名、窗口标题、关于页应用名及文件名均为 `DownKyi Next`，升级后能读取 DEV 账号和队列。 |
| macOS 桌面交互 | 实机检查下载中短按和长按 `⌘Q`、退出保存失败对话框、Dock 恢复窗口，以及混合分集和 FFmpeg 缺失提示。 |
| 工具栏与弹窗兼容性 | 核对无图标弹窗在不同系统版本的留白、按钮和键盘操作。核对 macOS 26、旧版 macOS 回退、不同主题和登录前后图标。 |
| Windows 实机 | 将应用放到 Windows 11 x64，检查 WebView2、目录对话框、系统托盘、关闭后继续下载、ZIP 和实际文件交付。 |
| 外部 Aria2 恢复 | 在 Motrix 客户端界面与桌面成品之间交替暂停和继续。用真实远程共享目录验证断网、重新挂载、GID 丢失和重试取消。 |
| 旧资料和登录 | 在两端用各自真实资料的副本验证迁移和回退。用测试账号验收扫码、会话恢复和账号列表。 |
| 系统与存储边界 | 在真实换卷、重新挂载、保存失败和意外退出中检查恢复结果。 |
| Wails 下载与显示 | 验证弹幕样式和不同字体、代理与分片配置。在实际运行的 Wails 窗口中按[界面参考](UI_STYLE.md)核对下载完成态和系统交互。 |

## Windows Build 32

先在「设置 → 关于」确认运行的是 Build 32，并核对[版本配置](../src/DownKyi.Wails/build/version.json)。Build 31 可用于前后对照。Build 32 的截图和交互测试来自 macOS 上的无头 Chromium 模拟，尚未验证 Windows 11 的 WebView2、系统字体和原生标题栏。

### 界面审查发现

| 项目 | 复现与判断 | 处理方向 |
| --- | --- | --- |
| 移除图标辨识度低 | 浅色模式下，失败任务右侧的垃圾桶看起来接近空框。打开队列右上角「更多」，对比清除任务菜单中的图标。 | 实机若仍难辨，优先让 Windows 卡片复用菜单的 SVG 图形。保留按钮点击范围、辅助名称和移除确认。对照 [QueueAction.vue](../src/DownKyi.Wails/frontend/src/components/QueueAction.vue)、[style.css](../src/DownKyi.Wails/frontend/public/style.css) 的 `.queue-icon` 和 [ActionMenu.vue](../src/DownKyi.Wails/frontend/src/components/ActionMenu.vue)。 |
| 下拉选择器外观有差异 | 对比下载页「默认画质」与设置常规页「封装格式」。两处分别使用自绘菜单和 Fluent Dropdown。检查控件高度、文字基线、箭头留白、边框和焦点环。 | 以实机并排截图判断哪些细节需要统一。保留按内容分配的宽度和现有键盘行为。对照 [SelectMenu.vue](../src/DownKyi.Wails/frontend/src/components/SelectMenu.vue) 和 [SettingDropdown.vue](../src/DownKyi.Wails/frontend/src/components/settings/SettingDropdown.vue)。 |

### 实机待验证

1. **标题栏与导航**。模拟截图未包含系统标题栏。切换浅色、深色和跟随系统，拖动窗口、最大化再还原，检查标题栏与导航的背景、分界线、垂直留白及右侧按钮对齐。保留原生窗口控件。参见 [windows-toolbar.css](../src/DownKyi.Wails/frontend/src/windows-toolbar.css)。
2. **最小窗口**。分别在 100%、125%、150% 系统缩放下拖至最小，记录实际内容区尺寸。模拟内容区 610 × 420 时「1080P 高清」「H.265/HEVC」「高质量」已完整显示。实机复查文字、箭头、分集列表和底部按钮有无截断或遮挡，长选项应能在展开后读全。
3. **键盘与队列**。点击标签或行空白不聚焦选择器。展开后第一次 Esc 关闭且保留原值，第二次 Esc 退焦。用 Tab 检查焦点可见，检查队列批量和单项操作的悬停、禁用及菜单展开状态。
4. **警告弹窗**。用测试数据打开清除记录、移除长标题任务和恢复网络设置弹窗。检查左侧红色执行按钮、右侧灰色取消按钮及长文案换行。初始焦点在取消，分别验证初始 Enter 和 Esc 均安全关闭。

记录 Windows 版本、WebView2 版本、缩放、主题、复现步骤及脱敏截图。只修复实机确认的问题。将已处理项从本页移除，实际改动记入[变更记录](../CHANGELOG.md)，实测范围记入本机 `release/BUILD_INFO.md`。

[构建和源码阅读顺序](../src/DownKyi.Wails/README.md) · [共享媒体交付样本](../tests/fixtures/media-publication.json)
