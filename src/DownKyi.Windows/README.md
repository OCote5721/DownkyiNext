# DownKyi Next 0.1.0 · Windows

适用于 Windows 11 x64。运行需要 [Windows App Runtime 2.7.0 x64](https://learn.microsoft.com/windows/apps/windows-app-sdk/downloads)。缺少兼容版本时，启动提示会提供微软下载页面。普通 C# 发布版还需要 [.NET Desktop Runtime 10 x64](https://dotnet.microsoft.com/download/dotnet/10.0)。

在发布目录中运行 `DownKyi.Windows.exe`。在「设置 → 视频」可以选择、测试 FFmpeg 或恢复自动检测。路径留空会依次查找应用旁的 `tools` 文件夹和 `PATH`。如果 FFmpeg 暂时不可用，可以先下载原始流，配置好路径后重试混流。

## 使用

- 在「下载」页粘贴视频、番剧或课程链接，或输入 BV、av、ss、ep、md 号。选好分集后可以先解析所选分集，或按默认偏好直接开始下载。
- 启动后托盘图标会常驻。关闭主窗口后仍可继续下载，点击托盘图标可恢复窗口。重新打开应用时，队列会恢复已发布的成品，未完成的部分可以继续处理。若混流或保存失败，可在该任务中重试并打开中间文件。
- 「下载记录」可打开成品、在资源管理器中定位或移除记录。移除记录后，原文件仍保留在下载目录。
- 工具栏提供扫码登录与「更多」菜单。账号内容包括收藏夹、追番追剧、稍后再看、观看历史和 UP 主投稿。工具箱支持本地混流、提取 ASS 或 SRT 字幕、提取音视频、淡化水印、AV/BV 互转和弹幕 UID 候选查询。
- 在「设置 → 常规」设置下载目录和封装格式。新任务默认使用 MKV。在「设置 → 视频」选择字幕和弹幕的 ASS 或 SRT 格式。MKV 可分别选择内嵌，MP4 下载任务保存独立字幕和弹幕文件。
- 在「设置 → 常规 → 外观」选择跟随系统、浅色或深色。`Ctrl+,` 打开设置，`Ctrl+L` 聚焦链接输入。

新版可以和原 Windows 版并行运行，各自使用独立的数据目录。新版的设置、下载记录和中间文件位于 `%LOCALAPPDATA%\DownKyi.Windows`。下载目录默认使用 Windows 的「下载」文件夹。

### 外部 Aria2

在「设置 → 网络 → 下载器」设置本机中转目录，内建下载器和外部 Aria2 共用此设置。留空时使用 `%LOCALAPPDATA%\DownKyi.Windows\Transfers`。

选择「外部 Aria2」后，填写 RPC 地址和密钥，再点「测试 RPC 连接」。环回 RPC 可将「服务器共享目录」留空。远程服务需要填写同一个中转目录在服务器一侧的绝对路径。

## 构建与分发

需要 .NET 10 SDK x64。项目还原时会获取固定版本的 Windows App SDK，无需安装 Visual Studio。以下命令从仓库根目录运行。

```powershell
dotnet build .\src\DownKyi.Windows\DownKyi.Windows.slnx
dotnet run --project .\src\DownKyi.Windows\Tests\DownKyi.Windows.Tests.csproj
.\src\DownKyi.Windows\publish.ps1
```

测试使用固定的 B 站和 Aria2 响应，并通过本机 FFmpeg 生成短媒体样本。发布脚本生成框架依赖版 `tmp\DownKyi.Windows-win-x64.zip`。应用启动时使用目标电脑上已安装的共享运行时。

### Native AOT 测试发布

需要 Visual Studio Build Tools 中的 C++ 链接器和 Windows SDK。发布配置生成 `release\DownKyiNext.Windows-0.1.0-win-x64`，构建文件写入 `tmp\windows-build`。

```powershell
dotnet publish .\src\DownKyi.Windows\App\DownKyi.Windows.csproj -c Release -p:PublishProfile=NativeAot --artifacts-path .\tmp\windows-build
```

AOT 版包含所需的 .NET 运行时代码，并继续使用目标电脑上已安装的 Windows App Runtime 2.7.0 x64。
