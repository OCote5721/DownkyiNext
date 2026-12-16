using System;
using System.Runtime.InteropServices;
using Windows.Graphics;

namespace DownKyi.Windows;

internal sealed unsafe class TrayIcon : IDisposable
{
    private const string TrayWindowClass = "DownKyi.Windows.Tray";
    internal const uint TrayMessage = 0x8001;
    private const uint AddIcon = 0, DeleteIcon = 2, FocusIcon = 3, SetIconVersion = 4;
    private const uint ContextMenu = 0x007B, RightButtonUp = 0x0205, LeftButtonUp = 0x0202;
    private const uint SelectIcon = 0x0400, KeySelectIcon = 0x0401;
    private const uint IconImage = 1, LoadFromFile = 0x0010, DefaultImageSize = 0x0040;
    private const uint IconMessage = 0x0001, IconImageHandle = 0x0002, IconTip = 0x0004, ShowIconTip = 0x0080;
    private readonly IntPtr instance;
    private IntPtr window;
    private IntPtr icon;
    private readonly bool ownsIcon;
    private readonly string title;
    private readonly Action showWindow;
    private readonly Action<PointInt32> showMenu;
    private readonly WindowProcedure dispatch;
    private readonly uint taskbarCreated;
    private bool registered, requested, added, version4;

#if DEBUG
    internal bool IsRegistered => added;
    internal IntPtr MessageWindow => window;
#endif

    public TrayIcon(string iconPath, string title, Action showWindow, Action<PointInt32> showMenu)
    {
        this.title = title;
        this.showWindow = showWindow;
        this.showMenu = showMenu;
        icon = LoadImageW(IntPtr.Zero, iconPath, IconImage, 0, 0, LoadFromFile | DefaultImageSize);
        ownsIcon = icon != IntPtr.Zero;
        if (!ownsIcon)
            icon = LoadIconW(IntPtr.Zero, (IntPtr)32512);
        taskbarCreated = RegisterWindowMessageW("TaskbarCreated");
        dispatch = Dispatch;
        instance = GetModuleHandleW(null);
        var type = new WindowClass
        {
            Procedure = Marshal.GetFunctionPointerForDelegate(dispatch), Instance = instance, Name = TrayWindowClass
        };
        registered = RegisterClassW(in type) != 0;
        if (registered)
        {
            const uint toolWindow = 0x80, popupWindow = 0x80000000;
            window = CreateWindowExW(toolWindow, TrayWindowClass, "", popupWindow, 0, 0, 0, 0,
                IntPtr.Zero, IntPtr.Zero, instance, IntPtr.Zero);
        }
    }

    public bool Show()
    {
        requested = window != IntPtr.Zero;
        return requested && (added || Register());
    }

    private void Hide()
    {
        requested = false;
        if (!added)
            return;
        var data = IconData();
        _ = Shell_NotifyIconW(DeleteIcon, ref data);
        added = false;
    }

    public void Dispose()
    {
        Hide();
        if (window != IntPtr.Zero)
        {
            _ = DestroyWindow(window);
            window = IntPtr.Zero;
        }
        if (registered)
        {
            _ = UnregisterClassW(TrayWindowClass, instance);
            registered = false;
        }
        if (ownsIcon && icon != IntPtr.Zero)
        {
            _ = DestroyIcon(icon);
            icon = IntPtr.Zero;
        }
    }

    private NotifyIconData IconData() => new() { Size = (uint)sizeof(NotifyIconData), Window = window, Id = 1 };

    private bool Register()
    {
        var data = IconData();
        data.Flags = IconMessage | IconImageHandle | IconTip | ShowIconTip;
        data.Message = TrayMessage;
        data.Icon = icon;
        title.AsSpan(0, Math.Min(127, title.Length)).CopyTo(new Span<char>(data.Tooltip, 128));
        added = Shell_NotifyIconW(AddIcon, ref data);
        if (added)
        {
            data.Version = 4;
            version4 = Shell_NotifyIconW(SetIconVersion, ref data);
        }
        return added;
    }

    private IntPtr Dispatch(IntPtr hwnd, uint message, nuint wParam, nint lParam)
    {
        if (taskbarCreated != 0 && message == taskbarCreated)
        {
            added = false;
            if (requested)
                _ = Register();
            return IntPtr.Zero;
        }
        else if (message == TrayMessage && added)
        {
            uint notification = version4 ? (uint)lParam & 0xFFFF : (uint)lParam;
            if (notification is SelectIcon or KeySelectIcon || (!version4 && notification == LeftButtonUp))
                showWindow();
            else if (notification == ContextMenu || (!version4 && notification == RightButtonUp))
            {
                var point = new PointInt32((short)(wParam & 0xFFFF), (short)((wParam >> 16) & 0xFFFF));
                if ((version4 && (point.X != -1 || point.Y != -1)) || TryGetIconPosition(out point) || GetCursorPos(out point))
                    showMenu(point);
            }
            return IntPtr.Zero;
        }
        return DefWindowProcW(hwnd, message, wParam, lParam);
    }

    private bool TryGetIconPosition(out PointInt32 point)
    {
        var id = new NotifyIconIdentifier { Size = (uint)sizeof(NotifyIconIdentifier), Window = window, Id = 1 };
        if (Shell_NotifyIconGetRect(in id, out var bounds) == 0)
        {
            point = new PointInt32(bounds.Left + (bounds.Right - bounds.Left) / 2, bounds.Top + (bounds.Bottom - bounds.Top) / 2);
            return true;
        }
        point = default;
        return false;
    }

    public void RestoreFocus()
    {
        if (!added)
            return;
        var data = IconData();
        _ = Shell_NotifyIconW(FocusIcon, ref data);
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct NotifyIconData
    {
        public uint Size;
        public IntPtr Window;
        public uint Id, Flags, Message;
        public IntPtr Icon;
        public fixed char Tooltip[128];
        public uint State, StateMask;
        public fixed char Info[256];
        public uint Version;
        public fixed char InfoTitle[64];
        public uint InfoFlags;
        public Guid Guid;
        public IntPtr BalloonIcon;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NotifyIconIdentifier
    {
        public uint Size;
        public IntPtr Window;
        public uint Id;
        public Guid Guid;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WindowClass
    {
        public uint Style;
        public IntPtr Procedure;
        public int ClassExtra, WindowExtra;
        public IntPtr Instance, Icon, Cursor, Background, Menu;
        public string Name;
    }

    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    private delegate IntPtr WindowProcedure(IntPtr window, uint message, nuint wParam, nint lParam);

    [DllImport("kernel32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr GetModuleHandleW(string? module);
    [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern ushort RegisterClassW(in WindowClass type);
    [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern bool UnregisterClassW(string name, IntPtr instance);
    [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateWindowExW(uint extendedStyle, string windowClass, string name, uint style,
        int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr parameter);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern bool DestroyWindow(IntPtr window);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr DefWindowProcW(IntPtr window, uint message, nuint wParam, nint lParam);
    [DllImport("shell32.dll", ExactSpelling = true)]
    private static extern bool Shell_NotifyIconW(uint message, ref NotifyIconData data);
    [DllImport("shell32.dll", ExactSpelling = true)]
    private static extern int Shell_NotifyIconGetRect(in NotifyIconIdentifier icon, out Rect bounds);
    [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern uint RegisterWindowMessageW(string name);
    [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr LoadImageW(IntPtr instance, string name, uint type, int width, int height, uint flags);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr LoadIconW(IntPtr instance, IntPtr name);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern bool DestroyIcon(IntPtr icon);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern bool GetCursorPos(out PointInt32 point);
}
