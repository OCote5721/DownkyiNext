# DownKyi Next · WinUI 3 历史归档

> 本工程已停止维护。下文保留归档时的环境、行为和旧路径，仅供历史查阅。旧发布脚本会写入交付目录，请勿在当前工作区执行。Windows 端的开发和打包使用 [Wails 3](../../src/DownKyi.Wails/README.md)。

适用于 Windows 11 x64。运行需要 [Windows App Runtime 2.7.0 x64](https://learn.microsoft.com/windows/apps/windows-app-sdk/downloads)。缺少兼容版本时，启动提示会提供微软下载页面。普通 C# 发布版还需要 [.NET Desktop Runtime 10 x64](https://dotnet.microsoft.com/download/dotnet/10.0)。

在发布目录中运行 `DownKyi.Windows.exe`。在「设置 → 视频」可以选择、测试 FFmpeg 或恢复自动检测。路径留空会依次查找应用旁的 `tools` 文件夹和 `PATH`。如果 FFmpeg 暂时不可用，可以先下载原始流，配置好路径后重试混流。

## 使用

- 在「下载」页粘贴视频、番剧或课程链接，或输入 BV、av、ss、ep、md 号。按 Enter 或点「解析」。选好分集后可以先解析所选分集，或按默认偏好直接开始下载。
- 启动后托盘图标会常驻。关闭主窗口后仍可继续下载，点击托盘图标可恢复窗口。托盘菜单提供「显示主窗口」和「退出」。退出时会检查队列保存结果。
- 「下载队列」同时显示已完成和未完成任务，可打开成品、查看文件记录或清除已完成任务。清除记录会保留下载文件。混流或保存失败时可重试，也可为该任务更换成品目录。
- 工具栏提供扫码登录与「更多」菜单。账号内容包括收藏夹、追番追剧、稍后再看、观看历史和 UP 主投稿。工具箱支持本地混流、提取 ASS 或 SRT 字幕、提取音视频、淡化水印、AV/BV 互转和弹幕 UID 候选查询。
- 在「设置 → 常规」设置下载目录和封装格式。新任务默认使用 MKV。在「设置 → 视频」选择字幕和弹幕的 ASS 或 SRT 格式。MKV 可分别选择内嵌，MP4 下载任务保存独立字幕和弹幕文件。
- 在「设置 → 常规 → 外观」选择跟随系统、浅色或深色。`Ctrl+,` 打开设置，`Ctrl+L` 聚焦链接输入。

新版可以和原 Windows 版并行运行，各自使用独立的数据目录。新版的设置、下载记录和中间文件位于 `%LOCALAPPDATA%\DownKyi.Windows`。下载目录默认使用 Windows 的「下载」文件夹。

### 外部 Aria2

在「设置 → 网络 → 下载器」设置本机中转目录，内建下载器和外部 Aria2 共用此设置。留空时使用 `%LOCALAPPDATA%\DownKyi.Windows\Transfers`。

中转目录和成品目录位于支持硬链接的同一个卷时，应用在中转目录混流，再通过硬链接交付成品。跨卷时则直接写到目标目录的临时文件，混流成功后再改为正式名称。已有完整混流文件的任务会复用成品。目标盘中途断开时，恢复后可用中转目录的音视频流重试。

选择「外部 Aria2」后，填写 RPC 地址和密钥，再点「测试 RPC 连接」。环回 RPC 可将「服务器共享目录」留空。远程服务需要填写同一个中转目录在服务器一侧的绝对路径。

## 构建与分发

需要 .NET 10 SDK x64。项目还原时会获取固定版本的 Windows App SDK。历史构建、测试和发布命令见[原生版命令归档](../../docs/history/NATIVE_COMMANDS.md)。

原生版的界面验收可参考 [界面规范](../../docs/UI_STYLE.md)和[已归档的同步记录](../../docs/history/NATIVE_SYNC_LOG.md)。

测试使用固定的 B 站和 Aria2 响应，并通过本机 FFmpeg 生成短媒体样本。构建与测试中间文件写入 `tmp\windows-build`，框架依赖 ZIP 默认发布到 `release\DownKyi.Windows-win-x64.zip`。

### Native AOT 发布

需要 Visual Studio Build Tools 中的 C++ 链接器和 Windows SDK。从项目根目录运行 `.\src\DownKyi.Windows\publish-dev.ps1`。脚本为每次成功交付的 Dev 成品分配构建号，输出到 `release\DownKyiNext.Windows-<版本>-dev-build<编号>-win-x64`，并更新 `release\BUILD_INFO.md`。可用 `-Verification` 随成品记录已完成的验证。AOT 版包含 .NET 运行时代码，仍使用目标电脑上已安装的 Windows App Runtime 2.7.0 x64。成品随附运行说明和项目许可。

本轮 Windows 开发成品为 `0.1.0 · Dev · Build 15`，后续 Dev 成品从 16 起递增。版本、渠道和构建号显示在「设置 → 关于」。打包 Beta 时明确设置 `DownKyiBuildChannel=beta` 和对应的 `DownKyiBetaNumber`，打包正式版时使用 `DownKyiBuildChannel=stable`。
