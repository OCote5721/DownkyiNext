# Windows 界面审查与待办

## 已完成的下载任务改动

- **下载进度与成品体积。** 下载中累加各段或音视频流的已下载字节，任务总量已知时显示总量。成功写入下载记录后任务自动离开队列，实际文件体积在下载记录中显示。
- **允许主动重新下载。** 点击「下载所选」时，如果相同任务已保存在磁盘上，可以确认「重新下载」并另存一份。相同任务在队列中时提示查看已有任务。自动下载仍会跳过重复任务。

## WinUI 3 控件选型

| 区域 | 审查结论 |
| --- | --- |
| 主窗口与顶部导航 | 系统标题栏和顶部 `NavigationView` 适合当前四个入口。「设置」作为第四项属于应用布局选择，微软也提供内置设置入口。蓝线使用 WinUI 的 `TranslationTransition` 移动同一个元素，检查系统动画设置，并在准备目标页之前提交选中反馈。[NavigationView 指南](https://learn.microsoft.com/en-us/windows/apps/develop/ui/controls/navigationview) · [应用设置指南](https://learn.microsoft.com/en-us/windows/apps/design/app-settings/guidelines-for-app-settings) |
| 设置页面 | 页内分类使用 `SelectorBar`。表单使用 `ToggleSwitch`、`ComboBox`、`NumberBox`、`TextBox` 和系统文件选择器，控件类型与交互用途对应。[SelectorBar 指南](https://learn.microsoft.com/en-us/windows/apps/develop/ui/controls/selector-bar) · [WinUI 表单指南](https://learn.microsoft.com/en-us/windows/apps/develop/ui/controls/forms) |
| 工具栏、菜单和弹窗 | 主窗口使用带可访问性名称的图标按钮、`MenuFlyout`、`ContentDialog` 和 `InfoBar`。托盘菜单直接显示在单个无标题栏的 WinUI 窗口中，提供键盘导航、外部点击关闭和 Windows 隐藏图标面板避让。[菜单指南](https://learn.microsoft.com/en-us/windows/apps/develop/ui/controls/menus) |
| 下载任务、分集和下载记录 | 三处都使用 `ListView`。下载记录按可见范围实例化行，文件大小在后台读取。任务、分集和账号内容通过代码提前创建行控件，其中前两处的数据一多就会影响流畅度。[列表虚拟化指南](https://learn.microsoft.com/en-us/windows/apps/develop/performance/optimize-gridview-and-listview) |

## UI 线程与帧耗时

用临时构建的 Native AOT 计时版独立运行两次。测试数据包括 120 个任务、1,200 条下载记录、500 个分集。记录从触发操作到 WinUI 首次 `CompositionTarget.Rendering` 回调的耗时，并观察后续回调间隔。顶部导航另外记录目标页面显示后的首个渲染回调。这些数据反映当前设备上的 XAML 渲染调度，屏幕实际呈现、真实网络和慢盘负载需另外测量。[微软的 WinUI 帧分析说明](https://learn.microsoft.com/en-us/windows/apps/develop/performance/winui-perf)

| 操作 | 实测 | 原因和定位 |
| --- | --- | --- |
| 筛选 500 个分集 | 最长渲染间隔约 **141–146 ms**，随后一次筛选约 **46–56 ms** | 每次文本变化都会清空 `ListView` 并重建匹配的行。实测一次建立了 500 个行容器，UI 虚拟化无法省掉这部分工作。[DownloadView.cs](App/DownloadView.cs#L274) |
| 500 个分集里有 100 个已解析时重建列表 | UI 回调约 **57–58 ms**，首帧约 **78–79 ms** | 分集行与每行的画质、音质、编码选择器同步创建。[DownloadView.cs](App/DownloadView.cs#L304) |
| 切换设置页内分类 | 「网络」约 **15–17 ms**，「常规」约 **18–20 ms**，「视频」约 **25–27 ms** | 每次分类切换都会重建表单并重新布局。「视频」还会在当前线程检查 FFmpeg 路径。[SettingsView.cs](App/SettingsView.cs#L40) · [FFmpeg 路径检查](Core/MediaProcessor.cs#L106) |
| 首次切到「下载任务」「下载记录」「设置」 | 选中反馈约 **1–5 ms**，页面分别约 **41–43 ms、36–38 ms、31–33 ms** | 顶部选中线启动较早。首次创建页面、准备列表和布局仍占用 UI 线程。任务页一次创建 120 个行控件；记录页虽然有 1,200 项，检测时第 1,001 项的容器还未创建。[MainWindow.cs](App/MainWindow.cs#L189) · [QueueViews.cs](App/QueueViews.cs#L145) |
| 切回已经打开的主页面 | 页面约 **6–10 ms**。模拟下载中的单次任务进度刷新约 **2–9 ms** | 已打开的页面和任务行会复用。进度更新仍会扫描整个任务列表。计时覆盖单次刷新，真实并发下载时的持续负载另测。[MainWindow.cs](App/MainWindow.cs#L238) · [QueueViews.cs](App/QueueViews.cs#L118) |
| 保存设置、移除一条下载记录 | UI 同步回调分别约 **2–3 ms、4 ms** | 保存设置或队列状态会同步写入并执行 `Flush(true)`。暂停、取消、清除等队列操作也会走持锁保存路径，数据量或存储延迟增加时会影响 UI。[MainWindow.cs](App/MainWindow.cs#L298) · [DownloadQueue.cs](Core/DownloadQueue.cs#L435) · [LocalFiles.cs](Core/LocalFiles.cs#L28) |
| 「更多」和普通弹窗 | 「更多」首帧约 **10 ms**，普通 `ContentDialog` 打开后的最长渲染间隔约 **6–7 ms** | 两种交互在本次测试中都能较快显示。 |

在 200% 缩放和最小窗口宽度下，测试窗口的客户区宽约 627 DIP。顶部导航、二维码、三点按钮与已加载分集页的筛选和主要操作均在可用范围内。运行数据见 [第一次计时](ui-review-data/before-1.csv) 和 [第二次计时](ui-review-data/before-2.csv)。

## 修复优先级

1. **分集列表换成数据驱动的虚拟化布局。** 使用 `ItemsSource` 和行模板，保留已选分集和播放流数据。筛选只更新匹配结果，避免每次键入都创建全部控件。
2. **复用设置分类及下载任务行。** 分类切换复用控件，设置变化时只更新受影响的值。下载任务采用与下载记录类似的虚拟化行，进度刷新只更新变化的任务。
3. **把同步文件操作移出 UI 事件。** 队列保存采用单一写入顺序，保留暂停、退出、失败恢复的持久化语义。FFmpeg 路径探测和文件状态读取使用后台工作，界面只接收结果。[保持 UI 线程响应的指南](https://learn.microsoft.com/en-us/windows/apps/develop/performance/keep-ui-thread-responsive)

## 修复后复测

顶部三点菜单优先从按钮下方弹出，右侧对齐。WinUI 回归测试检查了实际菜单边界、设置分类复用，以及 503 个分集和 121 个任务的列表中远端行未被提前创建。账号列表也采用按视口创建行的方式。

| 相同数据的交互 | 修复前 | 修复后 |
| --- | --- | --- |
| 筛选 500 分集的最长渲染间隔 | 141–146 ms | 首次约 47 ms，下一次约 6 ms |
| 500 分集中 100 个解析完成后更新列表的最长渲染间隔 | 78–79 ms | 约 13 ms，画质控件逐批显示 |
| 切回已打开的设置分类的首帧 | 15–27 ms | 约 2–5 ms |
| 首次打开含 120 个任务的列表，页面内容首帧 | 41–43 ms | 约 17–18 ms |
| 保存设置、移除一条下载记录的 UI 同步回调 | 约 2–4 ms | 约 0–0.2 ms，文件操作在后台执行 |

首次打开「下载记录」或「设置」时，原生控件还需初始化。复测中目标页内容首帧约 30–38 ms，顶部选中反馈约 1–6 ms。真实高并发下载与不同存储设备下的帧耗时仍待测量。复测数据见 [第一次计时](ui-review-data/after-1.csv) 和 [第二次计时](ui-review-data/after-2.csv)。
