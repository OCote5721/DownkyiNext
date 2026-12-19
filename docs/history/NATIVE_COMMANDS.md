# 原生版命令归档

以下命令记录原生版维护期的目录结构与发布流程，已停用。旧脚本可能覆盖本地交付成品。当前命令见 [Wails 工程说明](../../src/DownKyi.Wails/README.md)。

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
.\src\DownKyi.Windows\publish-dev.ps1
```

Dev 成品由 `publish-dev.ps1` 分配下一个 Windows 构建号，发布到 `release/` 并写入 `release/BUILD_INFO.md`。需要框架依赖 ZIP 时运行 `.\src\DownKyi.Windows\publish.ps1`。ZIP 默认放在 `release/`。

参见 [Windows 平台说明](https://github.com/OCote5721/DownkyiNext/blob/7d71afad122d07089d45b1c19880450f85005ae7/archive/DownKyi.Windows/README.md)和 [`.NET` 命令参数](https://learn.microsoft.com/en-us/dotnet/core/tools/dotnet-run)。
