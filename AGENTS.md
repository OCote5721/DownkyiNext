# DownKyi Next 项目指南

## 目录结构

```text
DownKyiNext/
├── AGENTS.md                   项目工作指南
├── README.md                   项目入口
├── docs/
│   ├── SPEC.md                  产品规格
│   ├── ARCHITECTURE.md          两端实现地图
│   ├── CROSS_PLATFORM.md        双端行为规范
│   ├── PLANS.md                 计划索引
│   ├── SYNC_LOG.md              按 SYNC 编号维护的同步记录
│   └── plans/                   具体计划和原始交接清单
├── src/
│   ├── DownKyi.Mac/              Swift 源码和平台测试
│   └── DownKyi.Windows/          C# 源码和平台测试
├── tests/
│   └── fixtures/                双端共用测试数据
├── tmp/                        项目临时文件
├── release/                    交付成品
└── archive/                    上游参考与历史构建
```

## 从哪里开始

- [产品规格](docs/SPEC.md)记录当前产品目标和功能范围。[双端规范](docs/CROSS_PLATFORM.md)记录可以用同一组场景验证的行为。
- [架构](docs/ARCHITECTURE.md)列出 Swift 和 C# 对应入口。[计划](docs/PLANS.md)和[同步记录](docs/SYNC_LOG.md)区分已实现、待同步和待验证的工作。

## 平台开发准则

- **macOS** 使用 Swift、SwiftUI 和 AppKit。窗口、菜单、文件选择和快捷键遵循 macOS 的原生交互。
- **Windows** 使用 C# 和 WinUI 3，正式发布采用 Native AOT。新增依赖和序列化代码保持 Native AOT 兼容。
- **双端** 各自使用原生框架实现界面和系统集成。下载、续传和成品恢复等共享行为以 [双端规范](docs/CROSS_PLATFORM.md)为准，可共用的测试样本放在 `tests/fixtures/`。

## 修改与验证

- 按任务范围维护对应平台。改动影响两端体验时，检查另一端的对应入口，在 `docs/SYNC_LOG.md` 按同步编号记录双方状态和验证结果。改变共享行为时，同步修订 `docs/CROSS_PLATFORM.md`。
- 保持已有设置、登录、下载记录和未完成队列可读。变更持久化字段时，覆盖缺少新字段的旧数据和重启恢复场景。
- 平台测试留在各自工程。源码、日志和测试数据使用示例账号和密钥。
- 项目临时日志、构建目录和测试生成文件放在 `./tmp`，交付成品放在 `./release`。应用运行时的账号、配置、队列和中转目录按平台规定处理，详见架构文档。

## macOS 命令

从项目根目录运行。SwiftPM 要求 Swift 5.9 或更新工具链，完整媒体测试需本机 FFmpeg 和 FFprobe。

```bash
./src/DownKyi.Mac/build.sh test
./src/DownKyi.Mac/build.sh
codesign --verify --strict ./release/DownKyiNext.app
```

## Windows 命令

在 Windows 上从项目根目录用 PowerShell 运行。使用 .NET 10 SDK，完整媒体测试需 FFmpeg 和 FFprobe。Native AOT 发布还需 Visual Studio Build Tools 的 C++ 链接器、Windows SDK；运行需要兼容的 Windows App Runtime。

```powershell
$testTemp = New-Item -ItemType Directory -Force .\tmp\windows-test-runtime
dotnet build .\src\DownKyi.Windows\DownKyi.Windows.slnx --artifacts-path .\tmp\windows-build
dotnet run --project .\src\DownKyi.Windows\Tests\DownKyi.Windows.Tests.csproj --artifacts-path .\tmp\windows-build -e "TEMP=$($testTemp.FullName)" -e "TMP=$($testTemp.FullName)"
dotnet publish .\src\DownKyi.Windows\App\DownKyi.Windows.csproj -c Release -p:PublishProfile=NativeAot --artifacts-path .\tmp\windows-build
```

参见 [Windows 平台说明](src/DownKyi.Windows/README.md)和 [`.NET` 命令参数](https://learn.microsoft.com/en-us/dotnet/core/tools/dotnet-run)。
