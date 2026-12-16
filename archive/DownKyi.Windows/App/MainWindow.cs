using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Numerics;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using DownKyi.Windows.Core;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics;
using Windows.System;
using Windows.UI.ViewManagement;
using WinRT.Interop;

namespace DownKyi.Windows;

public sealed partial class MainWindow : Window
{
    private enum Page { Download, Queue, History, Settings, Account, Toolbox }
    private readonly LocalProfile profile = new();
    private readonly BilibiliClient client;
    private readonly DownloadQueue queue;
    private readonly CancellationTokenSource lifetime = new();
    private readonly UISettings systemColors = new();
    private readonly AccessibilitySettings accessibility = new();
    private readonly Dictionary<Page, FrameworkElement> pages = new();
    private readonly Dictionary<Page, NavigationViewItem> tabs = new();
    private readonly Grid root;
    private readonly InfoBadge queueBadge = new() { Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Center };
    private readonly Grid pageHost = new() { Margin = new(18, 10, 18, 16) };
    private readonly ContentControl editFocusTarget = new()
    {
        IsTabStop = false, IsHitTestVisible = false, UseSystemFocusVisuals = false,
        Width = 1, Height = 1, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top
    };
    private readonly Grid tabsHost = new();
    private readonly Border tabIndicator = new()
    {
        Width = 16, Height = 3, CornerRadius = new(2), Opacity = 0, IsHitTestVisible = false,
        HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top
    };
    private readonly Vector3Transition tabSlide = new()
    {
        Components = Vector3TransitionComponents.X, Duration = TimeSpan.FromMilliseconds(180)
    };
    private readonly NavigationView navigation = new()
    {
        PaneDisplayMode = NavigationViewPaneDisplayMode.Top,
        IsSettingsVisible = false,
        IsBackButtonVisible = NavigationViewBackButtonVisible.Collapsed,
        IsPaneToggleButtonVisible = false,
        IsTitleBarAutoPaddingEnabled = false
    };
    private readonly Button login;
    private readonly TrayIcon tray;
    private TrayMenu? trayMenu;
    private readonly IntPtr hwnd;
    private Page current;
    private Page primary;
    private Page? pendingTab;
    private FrameworkElement? activePage;
    private Preferences preferences;
    private bool closing;
    private bool reallyClosing;
    private bool refreshPending;
    private bool refreshAgain;
    private Task pendingFileWork = Task.CompletedTask;
    private readonly HashSet<Task> pendingSettingEdits = new();
    private Func<Task>? commitFocusedSetting;
    private string? startupError;
    private ContentDialog? activeDialog;
    private InfoBar applicationNotice = new() { Severity = InfoBarSeverity.Warning, IsClosable = true };

    public MainWindow()
    {
#if DEBUG
        bool runSmokeChecks = Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_TEST") == "1";
        client = new(runSmokeChecks ? new SmokeBilibiliFixture() : null);
#else
        client = new();
#endif
        Title = "DownKyi Next";
        try { preferences = profile.Load(); }
        catch (Exception error) { preferences = new(); startupError = "无法读取设置 · " + error.Message; }
        try { client.RestoreSession(profile.ReadSession()); }
        catch (Exception error) { startupError = "无法读取登录会话 · " + error.Message; }
        client.Network = preferences.Network;
        queue = new(profile.Root, client, preferences.Concurrency, profile.AriaSecret, preferences.FfmpegPath);
        queueView = new(queue.Snapshot(), false, queue.PersistenceError, new());
        hwnd = WindowNative.GetWindowHandle(this);
        AppWindow.Title = Title;
        string iconPath = Path.Combine(AppContext.BaseDirectory, "Assets", "DownKyi.ico");
        if (File.Exists(iconPath))
            AppWindow.SetIcon(iconPath);

        root = Ui.Grid([Ui.Auto, Ui.Auto, Ui.Auto, Ui.Star]);
        root.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        root.Style = Ui.Style("PageSurface");
        AddTab(Page.Download, "下载", Symbol.Download);
        AddTab(Page.Queue, "下载任务", Symbol.List);
        AddTab(Page.History, "下载记录", Symbol.Clock);
        AddTab(Page.Settings, "设置", Symbol.Setting);
        navigation.Resources["NavigationViewSelectionIndicatorForeground"] = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        tabIndicator.Style = Ui.Style("TopNavigationIndicator");
        tabsHost.Children.Add(navigation);
        tabsHost.Children.Add(tabIndicator);
        tabsHost.LayoutUpdated += (_, _) => UpdateTabIndicator();
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(navigation, "主页面");
        navigation.SelectionChanged += (_, args) =>
        {
            if (args.SelectedItem is NavigationViewItem { Tag: Page page })
                SelectTab(page);
        };
        login = ToolbarButton("扫码登录 B 站");
        login.Click += (_, _) => LoginClickAsync();
        var more = ToolbarButton("更多");
        more.Content = new SymbolIcon(Symbol.More);
        var menu = new MenuFlyout { Placement = FlyoutPlacementMode.BottomEdgeAlignedRight };
        menu.Items.Add(MenuItem("B 站账号", Symbol.Contact, () => ShowPage(Page.Account)));
        menu.Items.Add(MenuItem("工具箱", Symbol.Repair, () => ShowPage(Page.Toolbox)));
        more.Flyout = menu;
        var actions = Ui.Row(8, login, more);
        actions.VerticalAlignment = VerticalAlignment.Center;
        var navigationRow = Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
        navigationRow.Margin = new(12, 0, 12, 0);
        navigationRow.ColumnSpacing = 8;
        Ui.Put(navigationRow, tabsHost);
        Ui.Put(navigationRow, actions, column: 1);
        Ui.Put(root, navigationRow);
        Ui.Put(root, Ui.Separator(), 1);
        applicationNotice.Margin = new(18, 2, 18, 0);
        Ui.Put(root, applicationNotice, 2);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAccessibilityView(editFocusTarget,
            Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        Ui.Put(root, editFocusTarget, 3);
        Ui.Put(root, pageHost, 3);
        Content = root;
        root.Loaded += (_, _) => ApplyTheme();
        root.ActualThemeChanged += (_, _) => ApplyCaptionTheme();
        systemColors.ColorValuesChanged += SystemColorsChanged;
        try { Clipboard.ContentChanged += ClipboardChanged; }
        catch (COMException) { startupError ??= "Windows 剪贴板监听暂不可用，仍可手动粘贴链接。"; }
        AddShortcut((VirtualKey)0xBC, VirtualKeyModifiers.Control, () => ShowPage(Page.Settings));
        AddShortcut(VirtualKey.L, VirtualKeyModifiers.Control, () => { ShowPage(Page.Download); input?.Focus(FocusState.Programmatic); });

        tray = new(iconPath, Title, () => DispatcherQueue.TryEnqueue(ShowMain),
            point => DispatcherQueue.TryEnqueue(() => ShowTrayMenu(point)));
        AppWindow.Closing += OnClosing;

        double scale = Math.Max(96, GetDpiForWindow(hwnd)) / 96d;
        AppWindow.Resize(new SizeInt32((int)(820 * scale), (int)(600 * scale)));
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.PreferredMinimumWidth = (int)(640 * scale);
            presenter.PreferredMinimumHeight = (int)(480 * scale);
        }
        queue.Changed += QueueChanged;
        queue.SuccessfulDrain += () => DispatcherQueue.TryEnqueue(() => _ = ExitAsync());
        ShowPage(Page.Download);
        RefreshQueue(queueView);
        QueueChanged();
        if (startupError is not null)
            Notice(startupError);
#if DEBUG
        if (runSmokeChecks)
            root.Loaded += async (_, _) => await RunSmokeChecksAsync();
#endif
    }

    private void AddTab(Page page, string label, Symbol icon)
    {
        var item = new NavigationViewItem
        {
            Content = label, Icon = new SymbolIcon(icon), Tag = page,
            InfoBadge = page == Page.Queue ? queueBadge : null
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(item, label);
        tabs[page] = item;
        navigation.MenuItems.Add(item);
    }

    private static Button ToolbarButton(string label)
    {
        var button = new Button { Width = 36, Height = 34, Padding = new(0), VerticalAlignment = VerticalAlignment.Center };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, label);
        ToolTipService.SetToolTip(button, label);
        return button;
    }

    private MenuFlyoutItem MenuItem(string text, Symbol icon, Action action)
    {
        var item = new MenuFlyoutItem { Text = text, Icon = new SymbolIcon(icon) };
        item.Click += (_, _) => action();
        return item;
    }

    private void AddShortcut(VirtualKey key, VirtualKeyModifiers modifiers, Action action)
    {
        var shortcut = new KeyboardAccelerator { Key = key, Modifiers = modifiers };
        shortcut.Invoked += (_, args) => { action(); args.Handled = true; };
        root.KeyboardAccelerators.Add(shortcut);
    }

    private TextBox InputField(string label, string value, string placeholder = "", Action<TextBox>? cancelEdit = null) =>
        Ui.Field(label, value, placeholder, EndEditing, cancelEdit);

    private void EndEditing()
    {
        editFocusTarget.IsTabStop = true;
        if (editFocusTarget.Focus(FocusState.Programmatic))
        {
            RoutedEventHandler? onLost = null;
            onLost = (_, _) =>
            {
                editFocusTarget.LostFocus -= onLost;
                editFocusTarget.IsTabStop = false;
            };
            editFocusTarget.LostFocus += onLost;
        }
        else
            editFocusTarget.IsTabStop = false;
    }

    private void SelectTab(Page page)
    {
        UpdateTabIndicator();
        CancelPendingTab();
        if (page == current)
            return;
        pendingTab = page;
        // Let the compositor start moving the selection indicator before mounting a page.
        CompositionTarget.Rendered += OnTabFrameRendered;
    }

    private void UpdateTabIndicator()
    {
        if (tabsHost.Visibility != Visibility.Visible ||
            navigation.SelectedItem is not NavigationViewItem { IsLoaded: true, ActualWidth: > 0, ActualHeight: > 0 } item)
            return;

        var origin = item.TransformToVisual(tabsHost).TransformPoint(default);
        var destination = new Vector3((float)(origin.X + (item.ActualWidth - tabIndicator.Width) / 2),
            (float)(origin.Y + item.ActualHeight - tabIndicator.Height - 4), 0);
        if (tabIndicator.Opacity > 0 && tabIndicator.Translation == destination)
            return;

        tabIndicator.TranslationTransition = tabIndicator.Opacity > 0 && systemColors.AnimationsEnabled ? tabSlide : null;
        tabIndicator.Translation = destination;
        tabIndicator.Opacity = 1;
    }

    private void OnTabFrameRendered(object? sender, RenderedEventArgs args)
    {
        CompositionTarget.Rendered -= OnTabFrameRendered;
        var requested = pendingTab;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!closing && pendingTab == requested && requested is { } page)
                ShowPage(page);
        });
    }

    private void CancelPendingTab()
    {
        if (!pendingTab.HasValue)
            return;
        pendingTab = null;
        CompositionTarget.Rendered -= OnTabFrameRendered;
    }

    private void ShowPage(Page page)
    {
        CancelPendingTab();
        if (activePage is not null && page == current)
        {
            if (tabs.TryGetValue(page, out var selected))
                navigation.SelectedItem = selected;
            return;
        }

        if (activePage is not null)
        {
            if (tabs.ContainsKey(current))
                activePage.Visibility = Visibility.Collapsed;
            else
                pageHost.Children.Remove(activePage);
        }
        current = page;
        bool isPrimaryPage = tabs.TryGetValue(page, out var tab);
        tabsHost.Visibility = isPrimaryPage ? Visibility.Visible : Visibility.Collapsed;
        if (!isPrimaryPage)
            tabIndicator.Opacity = 0;
        if (isPrimaryPage)
        {
            primary = page;
            navigation.SelectedItem = tab;
        }
        bool reused = pages.TryGetValue(page, out var view);
        if (!reused)
        {
            view = page switch
            {
                Page.Download => BuildDownload(), Page.Queue => BuildQueue(), Page.History => BuildHistory(),
                Page.Settings => BuildSettings(), Page.Account => BuildAuxiliary("B 站账号", BuildAccount()),
                Page.Toolbox => BuildAuxiliary("工具箱", BuildToolbox()), _ => throw new ArgumentOutOfRangeException(nameof(page))
            };
            pages.Add(page, view);
        }
        else if (page == Page.Settings)
            RenderSettings();

        if (!pageHost.Children.Contains(view))
            pageHost.Children.Add(view);
        activePage = view;
        view!.Visibility = Visibility.Visible;
        RefreshVisibleQueue();
        if (page == Page.Queue)
            QueueChanged();
        if (reused && page == Page.History)
            DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, RefreshVisibleHistoryFiles);
    }

    private FrameworkElement BuildAuxiliary(string title, FrameworkElement body)
    {
        var grid = Ui.Grid([Ui.Auto, Ui.Star]);
        grid.RowSpacing = 12;
        Ui.Put(grid, Ui.Row(12, Ui.Button("返回", () => ShowPage(primary), icon: Symbol.Back), Ui.Text(title, 20, bold: true)));
        Ui.Put(grid, body, 1);
        return grid;
    }

    private string DirectoryPath => string.IsNullOrWhiteSpace(preferences.Directory) ? LocalProfile.Downloads() : preferences.Directory;
    private string TransferPath => string.IsNullOrWhiteSpace(preferences.TransferDirectory) ? queue.WorkRoot : preferences.TransferDirectory;

    private void ChangePreferences(Func<Preferences, Preferences> update)
    {
        var next = update(preferences);
        if (next == preferences)
            return;
        _ = SavePreferencesAsync(next);
        if (preferences.FfmpegPath != next.FfmpegPath)
            queue.SetFfmpegPath(next.FfmpegPath);
        if (preferences.Concurrency != next.Concurrency)
            _ = RunQueueCommandAsync(() => queue.SetConcurrency(next.Concurrency));
        bool themeChanged = preferences.Theme != next.Theme;
        bool historySortChanged = preferences.HistorySort != next.HistorySort;
        InvalidateSettings(preferences, next);
        preferences = next;
        client.Network = next.Network;
        if (themeChanged)
            ApplyTheme();
        RefreshDownloadFooter();
        if (historySortChanged)
        {
            historyNeedsRefresh = true;
            RefreshVisibleQueue();
        }
    }

    private Task<T> QueueFileWork<T>(Func<T> action)
    {
        var work = pendingFileWork.ContinueWith(_ => action(), CancellationToken.None,
            TaskContinuationOptions.None, TaskScheduler.Default);
        pendingFileWork = work;
        return work;
    }

    private Task QueueFileWork(Action action) => QueueFileWork(() => { action(); return true; });

    private async Task AwaitSettingEditAsync(Task edit)
    {
        pendingSettingEdits.Add(edit);
        try { await edit; }
        finally { pendingSettingEdits.Remove(edit); }
    }

    private async Task SavePreferencesAsync(Preferences next)
    {
        try { await QueueFileWork(() => profile.Save(next)); }
        catch (Exception error) { if (!closing) Notice("无法保存设置 · " + error.Message); }
    }

    private async Task RunQueueCommandAsync(Action command)
    {
        if (closing)
            return;
        try { await QueueFileWork(command); }
        catch (Exception error) { if (!closing) Notice("下载任务操作失败 · " + error.Message); }
    }

    private void SystemColorsChanged(UISettings sender, object args) =>
        DispatcherQueue.TryEnqueue(() => { if (preferences.Theme == ThemePreference.System) ApplyTheme(); });

    private void ApplyTheme()
    {
        var foreground = systemColors.GetColorValue(UIColorType.Foreground);
        bool systemDark = (5 * foreground.G + 2 * foreground.R + foreground.B) > 1024;
        root.RequestedTheme = preferences.Theme switch
        {
            ThemePreference.Light => ElementTheme.Light, ThemePreference.Dark => ElementTheme.Dark,
            _ => systemDark ? ElementTheme.Dark : ElementTheme.Light
        };
        if (activeDialog is not null)
            activeDialog.RequestedTheme = root.RequestedTheme;
        ApplyCaptionTheme();
    }

    private void ApplyCaptionTheme()
    {
        int dark = root.RequestedTheme == ElementTheme.Dark && !accessibility.HighContrast ? 1 : 0;
        _ = DwmSetWindowAttribute(hwnd, 20, in dark, sizeof(int));
    }

    public void ShowMain()
    {
        if (closing)
            return;
        trayMenu?.Hide();
        AppWindow.Show();
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter)
            presenter.Restore();
        Activate();
        _ = tray.Show();
    }

    private void ShowTrayMenu(PointInt32 point)
    {
        if (closing)
            return;
        trayMenu ??= new(ShowMain, () => _ = ExitAsync(), tray.RestoreFocus);
        trayMenu.Show(point, root.RequestedTheme);
    }

    private void OnClosing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (reallyClosing)
            return;
        args.Cancel = true;
        if (!closing && tray.Show())
            sender.Hide();
        else
            DispatcherQueue.TryEnqueue(() => _ = ExitAsync());
    }

    private async Task ExitAsync()
    {
        if (closing)
            return;
        var focusedEdit = commitFocusedSetting?.Invoke();
        closing = true;
        CancelPendingTab();
        lifetime.Cancel();
        try
        {
            if (focusedEdit is not null)
                await focusedEdit;
            await Task.WhenAll(pendingSettingEdits);
            await pendingFileWork;
        }
        catch (Exception error) { Notice("保存待处理操作失败 · " + error.Message); }
        try { await Task.Run(queue.StopAsync); }
        catch (Exception error) { Notice("保存下载进度失败 · " + error.Message); }
        Clipboard.ContentChanged -= ClipboardChanged;
        systemColors.ColorValuesChanged -= SystemColorsChanged;
        queue.Changed -= QueueChanged;
        trayMenu?.Dispose();
        tray.Dispose();
        client.Dispose();
        lifetime.Dispose();
        reallyClosing = true;
        Close();
    }

    private void QueueChanged()
    {
        lock (pages)
        {
            refreshAgain = true;
            if (refreshPending)
                return;
            refreshPending = true;
        }
        DispatcherQueue.TryEnqueue(RefreshQueueAsync);
    }

    private async void RefreshQueueAsync()
    {
        while (!closing)
        {
            lock (pages) refreshAgain = false;
            var state = await Task.Run(ReadQueueView);
            if (closing)
                break;
            RefreshQueue(state);
            lock (pages)
            {
                if (refreshAgain)
                    continue;
                refreshPending = false;
                return;
            }
        }
        lock (pages) refreshPending = false;
    }

    private bool CanProcessClipboard =>
        !closing && !searchBusy && !streamBusy && preferences.ClipboardAction != ClipboardLinkAction.None;

    private void ClipboardChanged(object? sender, object args)
    {
        DispatcherQueue.TryEnqueue(async () =>
        {
            if (!CanProcessClipboard || input is not { } field)
                return;
            try
            {
                var data = Clipboard.GetContent();
                if (!data.Contains(StandardDataFormats.Text))
                    return;
                string currentText = field.Text;
                string text = (await data.GetTextAsync()).Trim();
                if (field.Text == currentText)
                    await ApplyClipboardLinkAsync(text);
            }
            catch (ArgumentException) { }
            catch (Exception error) { Notice("无法读取剪贴板 · " + error.Message); }
        });
    }

    private async Task ApplyClipboardLinkAsync(string text)
    {
        if (!CanProcessClipboard || input is not { } field || !BiliInput.TryParse(text, out _))
            return;
        if (text != field.Text)
            field.Text = text;
        if (preferences.ClipboardAction == ClipboardLinkAction.Parse)
            await SearchAsync();
    }

    private async Task<bool> ConfirmAsync(string title, string message, string confirm)
    {
        if (activeDialog is not null)
            return false;
        var dialog = new ContentDialog { Title = title, Content = Ui.Text(message), PrimaryButtonText = confirm,
            CloseButtonText = "取消", DefaultButton = ContentDialogButton.Close };
        return await DialogAsync(dialog) == ContentDialogResult.Primary;
    }

    private async Task<ContentDialogResult> DialogAsync(ContentDialog dialog)
    {
        activeDialog = dialog;
        dialog.XamlRoot = root.XamlRoot;
        dialog.RequestedTheme = root.RequestedTheme;
        try { return await dialog.ShowAsync(); }
        finally { activeDialog = null; }
    }

    private void Notice(string message, InfoBarSeverity severity = InfoBarSeverity.Warning)
    {
        applicationNotice.Message = message;
        applicationNotice.Severity = severity;
        applicationNotice.IsOpen = true;
    }

    private void OpenPath(string path, bool locate = false)
    {
        try
        {
            var info = new ProcessStartInfo { FileName = locate ? "explorer.exe" : path, UseShellExecute = true };
            if (locate)
                info.ArgumentList.Add("/select," + path);
            Process.Start(info)?.Dispose();
        }
        catch (Exception error) { Notice("无法打开文件 · " + error.Message); }
    }

    [DllImport("dwmapi.dll", ExactSpelling = true)]
    private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, in int value, int size);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern uint GetDpiForWindow(IntPtr window);
}
