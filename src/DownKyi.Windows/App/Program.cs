using System;
using System.Runtime.InteropServices;
using Microsoft.Windows.ApplicationModel.DynamicDependency;

namespace DownKyi.Windows;

internal static class Program
{
    [STAThread]
    private static int Main()
    {
#if DOWNKYI_SHARED_RUNTIME
        const uint apartmentThreaded = 2;
        int result = CoInitializeEx(IntPtr.Zero, apartmentThreaded);
        if (result < 0)
        {
            ShowError($"无法初始化 Windows 组件（0x{result:X8}）。");
            return result;
        }

        try
        {
            // Bootstrap before loading any WinUI types so the dialog also works on a clean machine.
            ulong minimumVersion = Microsoft.WindowsAppSDK.Runtime.Version.UInt64;
#if DEBUG
            if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_MISSING_RUNTIME") == "1")
                minimumVersion = ulong.MaxValue;
#endif
            var version = new PackageVersion(minimumVersion);
            bool initialized;
            try
            {
                initialized = Bootstrap.TryInitialize(Microsoft.WindowsAppSDK.Release.MajorMinor,
                    Microsoft.WindowsAppSDK.Release.VersionTag, version, Bootstrap.InitializeOptions.None, out result);
            }
            catch (Exception error) when (error is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
            {
                ShowError("无法加载应用的启动组件。请重新解压完整的应用文件夹。");
                return error.HResult;
            }
            if (!initialized)
            {
                string release = $"{Microsoft.WindowsAppSDK.Release.Major}.{Microsoft.WindowsAppSDK.Release.Minor}";
                const uint yesNoErrorDefaultNo = 0x114;
                int response = MessageBoxW(IntPtr.Zero,
                    $"无法加载 Windows App Runtime {release}（x64，0x{result:X8}）。\n\n" +
                    $"请安装或修复微软提供的 {release} x64 运行时，然后重新打开应用。\n\n是否打开微软下载页面？",
                    "DownKyi Next · 需要安装运行时", yesNoErrorDefaultNo);
                if (response == 6)
                    _ = ShellExecuteW(IntPtr.Zero, "open", "https://learn.microsoft.com/windows/apps/windows-app-sdk/downloads",
                        null, null, 1);
                return result;
            }

            try { XamlGeneratedProgram.XamlGeneratedMain(); }
            finally { Bootstrap.Shutdown(); }
        }
        finally { CoUninitialize(); }
#else
        XamlGeneratedProgram.XamlGeneratedMain();
#endif
        return 0;
    }

    private static void ShowError(string message) => _ = MessageBoxW(IntPtr.Zero, message, "DownKyi Next", 0x10);

    [DllImport("ole32.dll", ExactSpelling = true)]
    private static extern int CoInitializeEx(IntPtr reserved, uint apartment);
    [DllImport("ole32.dll", ExactSpelling = true)]
    private static extern void CoUninitialize();
    [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern int MessageBoxW(IntPtr owner, string text, string caption, uint type);
    [DllImport("shell32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr ShellExecuteW(IntPtr owner, string verb, string file, string? parameters, string? directory, int show);
}
