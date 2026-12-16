using System;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.Foundation;
using Windows.Graphics;
using Windows.System;
using WinRT.Interop;

namespace DownKyi.Windows;

internal sealed class TrayMenu : IDisposable
{
    private const uint RootWindow = 2;
    private const uint NoSize = 0x0001, NoMove = 0x0002, NoActivate = 0x0010;
    private const int LowLevelMouse = 14;
    private static readonly IntPtr Topmost = new(-1);
    private readonly Window window = new() { Title = "DownKyi Next 托盘菜单" };
    private readonly Border surface = new() { Style = Ui.Style("TrayMenuSurface") };
    private readonly Button showButton;
    private readonly Button exitButton;
    private readonly Action focusTray;
    private readonly IntPtr hwnd;
    private readonly MouseHookProcedure mouseProcedure;
    private IntPtr mouseHook;
    private bool isOpen;

#if DEBUG
    internal Window Host => window;
    internal bool IsOpen => isOpen;
    internal Button ShowButton => showButton;
    internal Button ExitButton => exitButton;
    internal Border Surface => surface;
    internal bool MonitorsOutsideClick => mouseHook != IntPtr.Zero;
    internal void TestPointerDown(PointInt32 point) => CheckPointerDown(point);
#endif

    public TrayMenu(Action showMain, Action exit, Action focusTray)
    {
        this.focusTray = focusTray;
        hwnd = WindowNative.GetWindowHandle(window);
        mouseProcedure = MouseHook;
        var presenter = OverlappedPresenter.CreateForContextMenu();
        presenter.SetBorderAndTitleBar(false, false);
        presenter.IsAlwaysOnTop = true;
        window.AppWindow.SetPresenter(presenter);
        window.AppWindow.IsShownInSwitchers = false;
        const int cornerPreference = 33;
        int roundedCorners = 2;
        _ = DwmSetWindowAttribute(hwnd, cornerPreference, in roundedCorners, sizeof(int));

        showButton = CreateItem("显示主窗口", "TrayShowMain", showMain);
        exitButton = CreateItem("退出", "TrayExit", exit);
        var separator = Ui.Separator();
        separator.Margin = new Thickness(4, 2, 4, 2);
        surface.Child = Ui.Column(0, showButton, separator, exitButton);
        surface.PreviewKeyDown += HandleKeyDown;
        surface.Loaded += (_, _) =>
        {
            if (isOpen)
                _ = showButton.Focus(FocusState.Programmatic);
        };
        window.Content = surface;
        window.AppWindow.Closing += OnClosing;
        window.Activated += (_, args) =>
        {
            if (args.WindowActivationState == WindowActivationState.Deactivated && isOpen)
                _ = window.DispatcherQueue.TryEnqueue(() =>
                {
                    if (isOpen && !IsMenuWindow(GetForegroundWindow()))
                        Hide();
                });
        };
    }

    public void Show(PointInt32 point, ElementTheme theme)
    {
        if (isOpen)
            return;

        var display = DisplayArea.GetFromPoint(point, DisplayAreaFallback.Nearest);
        var work = display.WorkArea;
        var overflow = GetOverflowBounds(point);
        surface.RequestedTheme = theme;
        // Move the hidden window to the destination monitor before reading its DPI.
        window.AppWindow.MoveAndResize(new RectInt32(
            Math.Clamp(point.X, work.X, work.X + work.Width - 1),
            Math.Clamp(point.Y, work.Y, work.Y + work.Height - 1), 1, 1));
        double scale = Math.Max(96, GetDpiForWindow(hwnd)) / 96d;
        surface.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        int width = (int)Math.Ceiling(Math.Max(116, surface.DesiredSize.Width) * scale);
        int height = (int)Math.Ceiling(Math.Max(69, surface.DesiredSize.Height) * scale);
        int gap = (int)Math.Ceiling(6 * scale);
        window.AppWindow.MoveAndResize(PositionMenu(point, work, overflow, width, height, gap));
        isOpen = true;
        window.Activate();
        RaiseMenu();
        if (surface.IsLoaded)
            _ = showButton.Focus(FocusState.Programmatic);
        mouseHook = SetWindowsHookExW(LowLevelMouse, mouseProcedure, GetModuleHandleW(null), 0);
        _ = window.DispatcherQueue.TryEnqueue(() =>
        {
            if (isOpen)
                RaiseMenu();
        });
    }

    public void Hide() => Dismiss(restoreFocus: false);

    public void Dispose()
    {
        Hide();
        window.AppWindow.Closing -= OnClosing;
        window.Close();
    }

    private void Dismiss(bool restoreFocus)
    {
        if (!isOpen)
            return;
        bool returnToTray = restoreFocus && IsMenuWindow(GetForegroundWindow());
        isOpen = false;
        if (mouseHook != IntPtr.Zero)
        {
            _ = UnhookWindowsHookEx(mouseHook);
            mouseHook = IntPtr.Zero;
        }
        window.AppWindow.Hide();
        if (returnToTray)
            focusTray();
    }

    private void OnClosing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        args.Cancel = true;
        Dismiss(restoreFocus: true);
    }

    private Button CreateItem(string title, string id, Action invoke)
    {
        var button = Ui.Button(title, () =>
        {
            Hide();
            invoke();
        });
        button.Style = Ui.Style("SubtleButtonStyle");
        button.MinHeight = 30;
        button.Padding = new Thickness(8, 2, 8, 2);
        button.HorizontalAlignment = HorizontalAlignment.Stretch;
        button.HorizontalContentAlignment = HorizontalAlignment.Left;
        AutomationProperties.SetAutomationId(button, id);
        return button;
    }

    private void HandleKeyDown(object sender, KeyRoutedEventArgs args)
    {
        switch (args.Key)
        {
            case VirtualKey.Escape:
                args.Handled = true;
                Dismiss(restoreFocus: true);
                break;
            case VirtualKey.Home:
            case VirtualKey.End:
            case VirtualKey.Up:
            case VirtualKey.Down:
                args.Handled = true;
                var target = args.Key switch
                {
                    VirtualKey.Home => showButton,
                    VirtualKey.End => exitButton,
                    _ => showButton.FocusState == FocusState.Unfocused ? showButton : exitButton
                };
                _ = target.Focus(FocusState.Keyboard);
                break;
        }
    }

    internal static RectInt32 PositionMenu(PointInt32 point, RectInt32 work, RectInt32? overflow, int width, int height, int gap)
    {
        width = Math.Min(width, work.Width);
        height = Math.Min(height, work.Height);
        int right = work.X + work.Width;
        int bottom = work.Y + work.Height;
        int x = Math.Clamp(point.X, work.X, right - width);
        int y = Math.Clamp(point.Y - height - gap, work.Y, bottom - height);
        if (overflow is { } panel)
        {
            // Explorer can keep the hidden-icons panel above ordinary topmost windows.
            // Place the menu outside the panel rather than relying on Z-order alone.
            int above = panel.Y - height - gap;
            int below = panel.Y + panel.Height + gap;
            int left = panel.X - width - gap;
            int onRight = panel.X + panel.Width + gap;
            if (above >= work.Y)
                return new(x, Math.Min(above, bottom - height), width, height);
            if (onRight <= right - width)
                return new(Math.Max(work.X, onRight), y, width, height);
            if (left >= work.X)
                return new(Math.Min(left, right - width), y, width, height);
            if (below <= bottom - height)
                return new(x, Math.Max(work.Y, below), width, height);
        }
        if (point.Y - height - gap < work.Y && point.Y + gap <= bottom - height)
            y = Math.Max(work.Y, point.Y + gap);
        return new(x, y, width, height);
    }

    private static RectInt32? GetOverflowBounds(PointInt32 point)
    {
        var target = GetAncestor(WindowFromPoint(point), RootWindow);
        var name = new StringBuilder(128);
        _ = GetClassNameW(target, name, name.Capacity);
        if (name.ToString().Contains("Overflow", StringComparison.OrdinalIgnoreCase) && BoundsAt(target, point) is { } hitBounds)
            return hitBounds;

        // On Windows 11 the pointer can hit an input-site window instead of the panel's top-level HWND.
        return BoundsAt(FindWindowW("TopLevelWindowForOverflowXamlIsland", null), point)
            ?? BoundsAt(FindWindowW("NotifyIconOverflowWindow", null), point);
    }

    private static RectInt32? BoundsAt(IntPtr target, PointInt32 point)
    {
        if (target == IntPtr.Zero || !IsWindowVisible(target))
            return null;
        const int extendedFrameBounds = 9;
        if (DwmGetWindowAttribute(target, extendedFrameBounds, out var rect, Marshal.SizeOf<NativeRect>()) != 0 &&
            !GetWindowRect(target, out rect))
            return null;
        return point.X >= rect.Left && point.X < rect.Right && point.Y >= rect.Top && point.Y < rect.Bottom
            ? new RectInt32(rect.Left, rect.Top, rect.Right - rect.Left, rect.Bottom - rect.Top) : null;
    }

    private bool IsMenuWindow(IntPtr candidate) => candidate == hwnd || GetAncestor(candidate, RootWindow) == hwnd;

    private void RaiseMenu() => _ = SetWindowPos(hwnd, Topmost, 0, 0, 0, 0, NoSize | NoMove | NoActivate);

    private IntPtr MouseHook(int code, nuint message, IntPtr data)
    {
        if (code == 0 && message is 0x0201 or 0x0204 or 0x0207 or 0x020B)
            CheckPointerDown(new PointInt32(Marshal.ReadInt32(data), Marshal.ReadInt32(data, sizeof(int))));
        return CallNextHookEx(IntPtr.Zero, code, message, data);
    }

    private void CheckPointerDown(PointInt32 point)
    {
        var currentHook = mouseHook;
        if (currentHook == IntPtr.Zero || IsMenuWindow(WindowFromPoint(point)))
            return;
        _ = window.DispatcherQueue.TryEnqueue(() =>
        {
            if (mouseHook == currentHook)
                Hide();
        });
    }

    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    private delegate IntPtr MouseHookProcedure(int code, nuint message, IntPtr data);
    [StructLayout(LayoutKind.Sequential)]
    private struct NativeRect { public int Left, Top, Right, Bottom; }

    [DllImport("dwmapi.dll", ExactSpelling = true)]
    private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, in int value, int size);
    [DllImport("dwmapi.dll", ExactSpelling = true)]
    private static extern int DwmGetWindowAttribute(IntPtr window, int attribute, out NativeRect value, int size);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr GetAncestor(IntPtr window, uint flags);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern uint GetDpiForWindow(IntPtr window);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr WindowFromPoint(PointInt32 point);
    [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern int GetClassNameW(IntPtr window, StringBuilder name, int capacity);
    [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindowW(string className, string? title);
    [DllImport("user32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetWindowRect(IntPtr window, out NativeRect rect);
    [DllImport("user32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowPos(IntPtr window, IntPtr insertAfter, int x, int y, int width, int height, uint flags);
    [DllImport("kernel32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr GetModuleHandleW(string? module);
    [DllImport("user32.dll", ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr SetWindowsHookExW(int type, MouseHookProcedure procedure, IntPtr module, uint thread);
    [DllImport("user32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr CallNextHookEx(IntPtr hook, int code, nuint message, IntPtr data);
}
