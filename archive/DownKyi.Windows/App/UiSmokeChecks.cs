#if DEBUG
using System;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using DownKyi.Windows.Core;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Graphics;
using Windows.Storage.Streams;
using Windows.System;
using WinRT.Interop;
using static DownKyi.Windows.Ui;

namespace DownKyi.Windows;

public sealed partial class MainWindow
{
    private async Task RunSmokeChecksAsync()
    {
        string file = Path.Combine(profile.Root, "smoke-result.txt");
        Directory.CreateDirectory(profile.Root);
        try
        {
            await Task.Delay(300);
            Expect(root.XamlRoot is not null && root.ActualWidth > 500 && root.ActualHeight > 400, "main window measure");
            Expect(Title == "DownKyi Next", "product title");
            Expect(!ExtendsContentIntoTitleBar && navigation.PaneDisplayMode == NavigationViewPaneDisplayMode.Top &&
                root.Children[0] is Grid toolbar && toolbar.Children.Contains(tabsHost),
                "native title bar above the top navigation");
            await CheckToolbarAsync((Grid)root.Children[0]);
            Expect(tabs.Count == 4 && input is not null && parseLink?.IsEnabled == false && startDownload?.IsEnabled == false,
                "initial download controls");
            await CheckPlaceholderAsync(input!, input!.PlaceholderText);
            await EscapeEditorAsync(input!, "BV17x411w7KC", "BV17x411w7KC");
            Expect(root.KeyboardAcceleratorPlacementMode == KeyboardAcceleratorPlacementMode.Hidden &&
                input!.FontFamily.Source.StartsWith("Noto Sans, Segoe UI", StringComparison.Ordinal),
                "shortcut tooltips are hidden and editor uses the app font");
            input.Text = "不是链接";
            await Task.Delay(100);
            Expect(!parseLink!.IsEnabled, "arbitrary text leaves parse disabled");
            input.Text = "https://example.com/video/BV17x411w7KC";
            await Task.Delay(100);
            Expect(!parseLink.IsEnabled, "unrelated site leaves parse disabled");
            input.Text = "BV17x411w7KC";
            await Task.Delay(100);
            Expect(parseLink!.IsEnabled, "parse enabled on input");
            ShowPage(Page.Settings);
            await Task.Delay(120);
            await CheckFfmpegSettingsAsync();
            ChangePreferences(options => options with { FfmpegPath = "" });
            RenderSettings(rebuild: true);
            await CheckDownloadSettingsAsync();
            await CheckNarrowSettingsAsync();
            SelectSettings(SettingsPage.General);
            await Task.Delay(120);
            var picker = FindSetting<ComboBox>(root, "主题") ?? throw new InvalidOperationException("appearance selector missing");
            Expect(FitsWindow(FindSetting<TextBox>(root, "下载目录")) &&
                FitsWindow(FindSetting<ComboBox>(root, "封装格式")), "general settings fit after resizing and changing sections");
            Expect(picker.Items.Count == 3, "three theme choices");
            picker.SelectedIndex = 2;
            await Task.Delay(220);
            Expect(root.ActualTheme == ElementTheme.Dark && profile.Load().Theme == ThemePreference.Dark, "live dark theme and persistence");
            var dark = BackgroundColor();
            if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1")
            {
                await CaptureAsync("settings-dark.png");
                foreach (var section in new[] { SettingsPage.Network, SettingsPage.Video, SettingsPage.Danmaku, SettingsPage.About })
                {
                    SelectSettings(section);
                    await Task.Delay(180);
                    await CaptureAsync($"settings-{section.ToString().ToLowerInvariant()}-dark.png");
                }
                SelectSettings(SettingsPage.General);
                await Task.Delay(140);
                picker = FindSetting<ComboBox>(root, "主题")!;
            }
            picker.SelectedIndex = 1;
            await Task.Delay(220);
            Expect(root.ActualTheme == ElementTheme.Light && profile.Load().Theme == ThemePreference.Light, "live light theme and persistence");
            var light = BackgroundColor();
            Expect(light.HasValue && dark.HasValue && light.Value != dark.Value, "theme-aware page background");
            if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1")
                await CaptureAsync("settings-light.png");
            var dialog = new ContentDialog { Title = "主题检查", Content = Ui.Text("界面测试"), CloseButtonText = "关闭" };
            var showing = DialogAsync(dialog);
            await Task.Delay(240);
            ChangePreferences(options => options with { Theme = ThemePreference.Dark });
            await Task.Delay(200);
            Expect(dialog.ActualTheme == ElementTheme.Dark, "open dialog switches theme");
            dialog.Hide();
            await showing;
            picker.SelectedIndex = 0;
            await Task.Delay(140);
            Expect(profile.Load().Theme == ThemePreference.System, "follow system preference");
            await CheckTabSwitchingAsync();

            foreach (var page in new[] { Page.Queue, Page.History, Page.Account, Page.Toolbox, Page.Download })
            {
                ShowPage(page);
                await Task.Delay(100);
                Expect(ReferenceEquals(activePage, pages[page]) && pageHost.Children.Contains(activePage) &&
                    activePage.Visibility == Visibility.Visible, $"{page} navigation");
                Expect(tabsHost.Visibility == (page is Page.Account or Page.Toolbox ? Visibility.Collapsed : Visibility.Visible),
                    $"{page} tab bar visibility");
                if (page == Page.History)
                    await CheckHistoryListAsync();
            }
            Expect(input.Text == "BV17x411w7KC", "input preserved across theme and page changes");
            Expect(ReferenceEquals(navigation.SelectedItem, tabs[Page.Download]), "selected navigation tab");
            await CheckLoadedDownloadAsync();
            if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1")
            {
                await Task.Delay(350);
                await CaptureAsync("download.png");
            }
            await CheckRedownloadAsync();
            File.WriteAllText(file, "PASS native title bar, shared tab indicator, icon toolbar, deferred tab switching and page reuse, focused placeholders, app font and single-Escape editing, clipboard modes and manual parsing, grouped setting rows, narrow window, themes, inline failure details, history menu opens downward, redownload confirmation, completed tasks retire into history, FFmpeg and preference persistence");
            Closed += (_, _) => File.AppendAllText(file, "\nPASS normal window close");
            bool hasShell = FindWindowW("Shell_TrayWnd", null) != IntPtr.Zero;
            if (hasShell)
                Expect(tray.IsRegistered && AppWindow.IsVisible, "tray registered while window is visible");
            Expect(PostMessage(hwnd, 0x0010, IntPtr.Zero, IntPtr.Zero), "post WM_CLOSE");
            await Task.Delay(300);
            if (hasShell)
            {
                Expect(tray.IsRegistered && !AppWindow.IsVisible && !closing, "close hides window and keeps tray running while idle");
                Expect(PostMessage(tray.MessageWindow, TrayIcon.TrayMessage, IntPtr.Zero, (IntPtr)0x0400), "post tray select callback");
                await Task.Delay(250);
                Expect(AppWindow.IsVisible && tray.IsRegistered, "tray restores window and stays visible");
                File.AppendAllText(file, "\nPASS persistent tray, hide and restore");
                await CheckTrayMenuAsync(file);
            }
            else
                Expect(closing, "native window close handled without Explorer");
        }
        catch (Exception error) { File.WriteAllText(file, error.ToString()); }
        finally { await ExitAsync(); }
    }

    private async Task CheckToolbarAsync(Grid toolbar)
    {
        var actions = (StackPanel)toolbar.Children[1];
        Expect(ReferenceEquals(FindSetting<Button>(actions, "扫码登录 B 站"), login) && login.Content is FontIcon { Glyph: "\uED14" },
            "signed-out login uses the QR icon and an accessible label");
        var more = FindSetting<Button>(actions, "更多")!;
        Expect(more is { Content: SymbolIcon { Symbol: Symbol.More }, Flyout: MenuFlyout { Placement: FlyoutPlacementMode.BottomEdgeAlignedRight } menu } &&
            menu.Items.OfType<MenuFlyoutItem>().Select(item => item.Text).SequenceEqual(["B 站账号", "工具箱"]), "ellipsis opens the existing menu below the button");
        var flyout = (MenuFlyout)more.Flyout;
        flyout.ShowAt(more);
        await Task.Delay(230);
        var menuBounds = new MenuFlyoutItemAutomationPeer((MenuFlyoutItem)flyout.Items[0]).GetBoundingRectangle();
        var origin = more.TransformToVisual(root).TransformPoint(default);
        double scale = root.XamlRoot.RasterizationScale;
        Expect(menuBounds.Height > 0 && menuBounds.Top / scale >= origin.Y + more.ActualHeight - 1 &&
            Math.Abs(menuBounds.Right / scale - origin.X - more.ActualWidth) < 15, "more menu renders below and right-aligned to its button");
        flyout.Hide();
        await Task.Delay(180);

        client.RestoreSession([new LoginCookie("SESSDATA", "fixture", null)]);
        UpdateLoginButton();
        Expect(ReferenceEquals(FindSetting<Button>(actions, "已登录 B 站"), login) && login.Content is SymbolIcon { Symbol: Symbol.Contact },
            "signed-in login uses an account icon");
        client.Logout();
        UpdateLoginButton();

        ShowPage(Page.Queue);
        await Task.Delay(230);
        Expect(tabIndicator.Opacity == 1 && !tabIndicator.IsHitTestVisible, "one visible indicator overlays the native tabs");
        float queuePosition = tabIndicator.Translation.X;
        navigation.SelectedItem = tabs[Page.History];
        float historyPosition = tabIndicator.Translation.X;
        Expect(historyPosition > queuePosition && (tabIndicator.TranslationTransition == tabSlide) == systemColors.AnimationsEnabled,
            "task-to-history selection moves the indicator using the Windows motion setting");
        navigation.SelectedItem = tabs[Page.Queue];
        Expect(tabIndicator.Translation.X == queuePosition, "rapid retarget changes the same indicator's destination");
        ShowPage(Page.Download);
        await Task.Delay(230);
        if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1")
            await CaptureAsync("toolbar.png", toolbar);
    }

    private async Task CheckTabSwitchingAsync()
    {
        var form = shownSettingsView;
        SelectSettings(SettingsPage.Video);
        await Task.Delay(100);
        SelectSettings(SettingsPage.General);
        Expect(ReferenceEquals(shownSettingsView, form), "switching settings sections reuses the mounted form");
        navigation.SelectedItem = tabs[Page.Queue];
        Expect(current == Page.Settings && pendingTab == Page.Queue, "tab selection returns before mounting the page");
        navigation.SelectedItem = tabs[Page.History];
        navigation.SelectedItem = tabs[Page.Settings];
        await Task.Delay(160);
        Expect(current == Page.Settings && pendingTab is null, "rapid selection back to the current tab cancels the pending switch");

        navigation.SelectedItem = tabs[Page.Queue];
        navigation.SelectedItem = tabs[Page.Download];
        await Task.Delay(160);
        Expect(current == Page.Download && pendingTab is null && pages[Page.Settings].Visibility == Visibility.Collapsed &&
            pageHost.Children.Contains(pages[Page.Settings]), "only the last selected tab opens and the settings view stays mounted");
        navigation.SelectedItem = tabs[Page.Settings];
        await Task.Delay(160);
        Expect(current == Page.Settings && ReferenceEquals(shownSettingsView, form), "unchanged settings reuse the same controls");

        ShowPage(Page.History);
        var previousSort = preferences.HistorySort;
        var newSort = previousSort == HistorySort.Name ? HistorySort.PartNumber : HistorySort.Name;
        historySortPicker!.SelectedIndex = (int)newSort;
        ShowPage(Page.Settings);
        await Task.Delay(140);
        var sort = FindSetting<ComboBox>(shownSettingsView!, "下载记录排序");
        Expect(sort?.SelectedIndex == (int)newSort && !ReferenceEquals(shownSettingsView, form), "settings reflect a sort change made from history");
        sort!.SelectedIndex = (int)previousSort;
    }

    private async Task CheckTrayMenuAsync(string file)
    {
        var work = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest).WorkArea;
        int y = work.Y + work.Height - 1;
        PointInt32 inside = default;

        async Task<Border> OpenAsync(ElementTheme theme, bool atRightEdge = false)
        {
            int x = work.X + work.Width - (atRightEdge ? 30 : 260);
            var packed = (IntPtr)unchecked((int)((ushort)x | (uint)(ushort)y << 16));
            Expect(PostMessage(tray.MessageWindow, TrayIcon.TrayMessage, packed, (IntPtr)0x007B), "post tray context menu callback");
            await WaitForSmokeAsync(() => trayMenu is { IsOpen: true } && trayMenu.ShowButton.FocusState != FocusState.Unfocused,
                "shell callback opens the tray window with keyboard focus");
            var surface = trayMenu!.Surface;
            var trayWindow = trayMenu.Host.AppWindow;
            Expect(surface.ActualWidth is > 80 and <= 160 && surface.ActualHeight is > 55 and <= 95,
                $"compact menu layout ({surface.ActualWidth} by {surface.ActualHeight})");
            Expect(surface.ActualTheme == theme, $"tray menu follows {theme} theme");
            Expect(trayWindow.IsVisible && !trayWindow.IsShownInSwitchers, "menu window is outside Task View and the taskbar");
            Expect(VisualTreeHelper.GetOpenPopupsForXamlRoot(surface.XamlRoot).Count == 0,
                "tray commands are displayed directly in the window");
            var menuWindow = WindowNative.GetWindowHandle(trayMenu.Host);
            const int caption = 0x00C00000;
            Expect((GetWindowLong(menuWindow, -16) & caption) != caption &&
                (GetWindowLong(menuWindow, -20) & 8) != 0, "tray window is borderless and topmost");
            var origin = trayWindow.Position;
            var size = trayWindow.Size;
            int bottom = origin.Y + size.Height;
            Expect(origin.X >= work.X && origin.X + size.Width <= work.X + work.Width &&
                origin.Y >= work.Y && bottom <= y && y - bottom <= 110 * surface.XamlRoot.RasterizationScale,
                $"tray menu is above the click inside the display work area ({origin.X}, {origin.Y})");
            if (!atRightEdge)
                Expect(Math.Abs(origin.X - x) < 14 * surface.XamlRoot.RasterizationScale,
                    $"tray menu grows right from the click ({origin.X} at {x})");
            inside = new PointInt32(origin.X + size.Width / 2, origin.Y + size.Height / 4);
            Expect(GetAncestor(WindowFromPoint(inside), 2) == menuWindow, "tray menu is hit-testable on its single window");
            return surface;
        }

        var workAtNegativeCoordinates = new RectInt32(-800, 0, 800, 600);
        var lowerPanel = new RectInt32(-270, 400, 270, 200);
        var above = TrayMenu.PositionMenu(new PointInt32(-10, 530), workAtNegativeCoordinates, lowerPanel, 200, 150, 12);
        Expect(above.X + above.Width <= 0 && above.Y + above.Height <= lowerPanel.Y - 12,
            "tray menu clears the full overflow panel on a secondary display");
        var upperPanel = new RectInt32(-270, 0, 270, 240);
        var beside = TrayMenu.PositionMenu(new PointInt32(-100, 190), workAtNegativeCoordinates, upperPanel, 200, 150, 12);
        Expect(beside.X + beside.Width <= upperPanel.X - 12, "tray menu opens beside a panel when there's no room above");

        ChangePreferences(options => options with { Theme = ThemePreference.Light });
        AppWindow.Hide();
        var menuSurface = await OpenAsync(ElementTheme.Light);
        Expect(!AppWindow.IsVisible, "tray menu opens without showing the main window");
        Expect(trayMenu!.MonitorsOutsideClick, "outside click monitoring is active while the tray menu is open");
        trayMenu.TestPointerDown(inside);
        Expect(PostMessage(GetFocus(), 0x0100, (IntPtr)VirtualKey.Down, (IntPtr)1), "press Down in the tray menu");
        await WaitForSmokeAsync(() => trayMenu.ExitButton.FocusState != FocusState.Unfocused, "Down focuses the next tray command");
        Expect(PostMessage(GetFocus(), 0x0100, (IntPtr)VirtualKey.Up, (IntPtr)1), "press Up in the tray menu");
        await WaitForSmokeAsync(() => trayMenu.ShowButton.FocusState != FocusState.Unfocused, "Up returns to the first tray command");
        Expect(trayMenu.IsOpen, "pointer press inside keeps the tray menu available");
        if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1")
            await CaptureAsync("tray-menu-light.png", menuSurface);
        Expect(PostMessage(GetFocus(), 0x0100, (IntPtr)VirtualKey.Escape, (IntPtr)1), "press Esc in the tray menu");
        await WaitForSmokeAsync(() => !trayMenu.IsOpen, "Esc closes the tray menu");
        await OpenAsync(ElementTheme.Light);
        ((IInvokeProvider)new ButtonAutomationPeer(trayMenu.ShowButton)).Invoke();
        await Task.Delay(300);
        Expect(AppWindow.IsVisible && !trayMenu.IsOpen && !trayMenu.Host.AppWindow.IsVisible,
            "show command restores the main window and closes the tray menu");

        ChangePreferences(options => options with { Theme = ThemePreference.Dark });
        menuSurface = await OpenAsync(ElementTheme.Dark, atRightEdge: true);
        if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1")
            await CaptureAsync("tray-menu-dark.png", menuSurface);
        Activate();
        await Task.Delay(300);
        Expect(!trayMenu.IsOpen && !trayMenu.Host.AppWindow.IsVisible, "tray menu dismisses when focus moves away");

        var overflow = new Window { Content = new Border { Background = new SolidColorBrush(Microsoft.UI.Colors.Gray) } };
        overflow.AppWindow.IsShownInSwitchers = false;
        var overflowPresenter = OverlappedPresenter.CreateForContextMenu();
        overflowPresenter.SetBorderAndTitleBar(false, false);
        overflowPresenter.IsAlwaysOnTop = true;
        overflow.AppWindow.SetPresenter(overflowPresenter);
        overflow.AppWindow.MoveAndResize(new RectInt32(work.X + work.Width - 540, y - 180, 540, 180));
        overflow.AppWindow.Show(activateWindow: false);
        try
        {
            await OpenAsync(ElementTheme.Dark, atRightEdge: true);
            Expect(overflow.AppWindow.IsVisible, "tray menu remains above an overlapping topmost surface");
            var outside = new PointInt32(work.X + work.Width - 495, y - 90);
            Expect(GetAncestor(WindowFromPoint(outside), 2) == WindowNative.GetWindowHandle(overflow), "outside point is on the simulated overflow panel");
            trayMenu.TestPointerDown(outside);
            await WaitForSmokeAsync(() => !trayMenu.IsOpen && !trayMenu.Host.AppWindow.IsVisible &&
                !trayMenu.MonitorsOutsideClick, "outside click dismisses without relying on a focus change");
            Expect(overflow.AppWindow.IsVisible, "outside dismissal leaves the other window alone");
        }
        finally
        {
            overflow.Close();
        }

        await OpenAsync(ElementTheme.Dark);
        File.AppendAllText(file, "\nPASS single WinUI tray window above overlapping topmost window, overflow placement, outside click and focus dismissal, keyboard navigation and show command");
        Closed += (_, _) =>
        {
            if (closing && !tray.IsRegistered)
                File.AppendAllText(file, "\nPASS tray exit command and icon cleanup");
        };
        ((IInvokeProvider)new ButtonAutomationPeer(trayMenu.ExitButton)).Invoke();
        await Task.Delay(200);
        Expect(closing, "exit command starts normal application shutdown");
    }

    private async Task CheckHistoryListAsync()
    {
        var now = DateTimeOffset.Now;
        var records = Enumerable.Range(0, 1000).Select(index => new SavedFile(Guid.NewGuid(),
            Path.Combine(profile.Root, $"history-check-{index:D4}.mp4"), now.AddSeconds(-index), index, null)).ToArray();
        var legacySelection = new PlaybackSelection(80, 7, 30280);
        var legacyKey = new DownloadKey(MediaKind.Video, 1, profile.Root, legacySelection, MediaContent.Both, false, false, false, true);
        records[0] = records[0] with { Key = legacyKey, Playback = new(MediaContent.Both, new(125, 12, 30280)) };
        records[1] = records[1] with { Key = legacyKey with { Content = MediaContent.Audio }, Path = Path.ChangeExtension(records[1].Path, ".m4a") };
        records[2] = records[2] with { Key = legacyKey, Path = Path.ChangeExtension(records[2].Path, ".srt") };
        File.WriteAllBytes(records[0].Path, [1, 2, 3]);
        RefreshHistory(records);
        historyList!.UpdateLayout();
        historyList.ScrollIntoView(historyList.Items[0]);
        ListViewItem? first = null;
        Button? openFile = null;
        for (int attempt = 0; attempt < 30; attempt++)
        {
            await Task.Delay(100);
            first = historyList!.ContainerFromIndex(0) as ListViewItem;
            if (first is not null && (openFile = FindSetting<Button>(first, "打开文件"))?.IsEnabled == true)
                break;
        }
        Expect(historyList!.Items.Count == records.Length && historyList.ContainerFromIndex(999) is null,
            "large history realizes only nearby rows");
        var host = first?.ContentTemplateRoot as ContentControl;
        var labels = (host?.Content as Grid)?.Children.OfType<StackPanel>().FirstOrDefault();
        Expect(openFile?.IsEnabled == true && labels?.Children.OfType<TextBlock>()
            .Any(label => label.Text.EndsWith("3 B", StringComparison.Ordinal)) == true,
            $"realized history row shows file size (template content {host?.Content?.GetType().Name ?? "empty"})");
        HistoryControls HistoryRow(int index) => historyControls.GetValue(
            (ContentControl)((ListViewItem)historyList.ContainerFromIndex(index)).ContentTemplateRoot, CreateHistoryControls);
        Expect(HistoryRow(0).Playback.Text == "HDR 真彩 · H.265/HEVC · 高质量", "history displays the resolved playback ahead of the requested choice");
        Expect(HistoryRow(1).Playback.Text == "高质量", "legacy audio history shows only audio quality");
        Expect(HistoryRow(2).Playback.Visibility == Visibility.Collapsed, "sidecar history has no playback label");
        var more = FindSetting<DropDownButton>(host!, "更多")!;
        var menu = (MenuFlyout)more.Flyout;
        menu.ShowAt(more);
        await Task.Delay(230);
        var menuBounds = new MenuFlyoutItemAutomationPeer((MenuFlyoutItem)menu.Items[0]).GetBoundingRectangle();
        var buttonOrigin = more.TransformToVisual(root).TransformPoint(default);
        double scale = root.XamlRoot.RasterizationScale;
        Expect(menuBounds.Height > 0 && menuBounds.Top / scale >= buttonOrigin.Y + more.ActualHeight - 1,
            "history menu opens below the more button");
        menu.Hide();
        await Task.Delay(180);
        if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1")
            await CaptureAsync("history.png");
        RefreshHistory(records[..^1]);
        Expect(ReferenceEquals(historyList.ContainerFromIndex(0), first), "unchanged history row is reused");
        records[0] = records[0] with { Playback = new(MediaContent.Video, new(80, 13, null)) };
        RefreshHistory(records[..^1]);
        Expect(HistoryRow(0).Playback.Text == "1080P 高清 · AV1", "a changed record refreshes its reused row");
        ShowPage(Page.Download);
        File.Delete(records[0].Path);
        ShowPage(Page.History);
        await Task.Delay(200);
        Expect(!HistoryRow(0).Open.IsEnabled && HistoryRow(0).Details.Text.EndsWith("文件已移动或删除", StringComparison.Ordinal),
            "reused history refreshes the status of files moved out of the download directory");
        RefreshHistory(queue.Snapshot().History);
    }

    private async Task CheckLoadedDownloadAsync()
    {
        var part = new MediaPart(1, "第一集", 1, 1447, null, null, 1, MediaKind.Bangumi);
        var parts = new[] { part, part with { Id = 2, Number = 2, Cid = 2, Title = "第二集" },
            part with { Id = 3, Number = 3, Cid = 3, Title = "第三集" } };
        var item = new MediaItem("示例番剧", null, parts, 1, Summary: "用于界面验证的测试内容。");
        var address = new Uri("https://example.invalid/media");
        var playback = new Playback([new(125, 12, 100, [address]), new(120, 7, 50, [address])],
            [new(30280, null, 128, [address])], [], 0);
        var choice = new PlaybackSelection(125, 12, 30280);
        media = item;
        selected.Add(part.Id);
        playbacks[part.Id] = playback;
        selections[part.Id] = choice;
        RenderDownloadBody();
        await Task.Delay(150);
        Expect(partList?.Items.Count == parts.Length && startDownload!.IsEnabled && FitsWindow(quickChoices),
            "parsed part list and compact download controls");
        var quality = FindSetting<ComboBox>(partList!, "画质");
        Expect(quality?.SelectedIndex == 0, "selected part has quality, audio and codec controls");
        quality!.SelectedIndex = 1;
        Expect(selections[part.Id].Codec == 7, "changing quality refreshes the codec picker");
        quality.SelectedIndex = 0;
        await CheckPlaceholderAsync(filter!, "搜索分集名称");
        if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1")
            await CaptureAsync("download-loaded.png");

        media = item with { Parts = [.. parts, .. Enumerable.Range(4, 500).Select(index => part with { Id = index, Number = index, Title = $"分集 {index}" })] };
        RenderDownloadBody();
        await Task.Delay(220);
        Expect(partList!.Items.Count == 503 && partList.ContainerFromIndex(502) is null, "long episode list only realizes nearby rows");
        filter!.Text = "P500";
        await Task.Delay(150);
        Expect(partList.Items.Count == 1 && selected.Contains(part.Id) &&
            FindSetting<CheckBox>(partList, "P500  分集 500") is not null, "filter binds the correct episode and retains selections outside the filter");

        ShowPage(Page.Queue);
        await Task.Delay(150);
        var key = new DownloadKey(part.Kind, part.Cid, DirectoryPath, choice, MediaContent.Both, false, false, false, true);
        var job = new DownloadJob(Guid.NewGuid(), key, item, part, preferences, null, DirectoryPath);
        var resolving = new DownloadRow(job, JobState.Running, "正在解析播放流…");
        var extraJobs = Enumerable.Range(0, 120).Select(index => new DownloadRow(job with { Id = Guid.NewGuid() }, JobState.Paused)).ToArray();
        RefreshJobs([resolving, .. extraJobs]);
        await Task.Delay(220);
        Expect(clearEnded!.Visibility == Visibility.Collapsed, "cleanup button is hidden when only active jobs remain");
        Expect(jobList!.Items.Count == 121 && jobList.ContainerFromIndex(120) is null, "long task list only realizes nearby rows");
        var host = (ContentControl)((ListViewItem)jobList.ContainerFromIndex(0)).ContentTemplateRoot;
        var controls = jobControls.GetValue(host, CreateJobControls);
        await WaitForSmokeAsync(() => controls.Row?.Job.Id == job.Id, "first task row is bound");
        Expect(controls.Playback.Visibility == Visibility.Collapsed, "direct download waits for the resolved stream before showing details");
        RefreshJobs([resolving with
        {
            Status = "正在下载音视频（1/2）", Progress = new(48_000_000, 1_200_000_000, 13_000_000), ResolvedSelection = choice
        }, .. extraJobs]);
        await Task.Delay(150);
        Expect(ReferenceEquals(controls, jobControls.GetValue(host, CreateJobControls)) && controls.Playback.Visibility == Visibility.Visible &&
            controls.Playback.Text == "HDR 真彩 · H.265/HEVC · 高质量", "existing task row displays resolved quality during a direct download");
        Expect(controls.Size.Text.Contains(" / ") && controls.Speed.Text.EndsWith("/s", StringComparison.Ordinal) &&
            controls.Progress.Value == 4, "queue shows progress and speed in separate columns");
        if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1")
            await CaptureAsync("queue-running.png");
        RefreshJobs([resolving with { State = JobState.Failed, Status = "混流失败 · 可重试", Error = "找不到 FFmpeg" }, .. extraJobs]);
        Expect(controls.Status.Text == "混流失败 · 可重试 · 找不到 FFmpeg" && controls.Status.IsTextSelectionEnabled &&
            controls.Metrics.Visibility == Visibility.Collapsed && controls.Progress.Visibility == Visibility.Collapsed,
            "failed task shows its error inline");
        Expect(clearEnded.Visibility == Visibility.Visible, "cleanup button is shown when failures without retry data can be cleared");
        RefreshJobs(queue.Snapshot().Rows);
        media = null;
        selected.Clear();
        playbacks.Clear();
        selections.Clear();
        RenderDownloadBody();
        RefreshDownloadFooter();
        ShowPage(Page.Download);
    }

    private async Task CheckFfmpegSettingsAsync()
    {
        SelectSettings(SettingsPage.Video);
        await Task.Delay(140);
        var field = FindSetting<TextBox>(root, "FFmpeg 路径")!;
        await CheckPlaceholderAsync(field, MediaProcessor.FindFfmpeg() ?? "未找到 FFmpeg");
        var ffmpegTest = FindSetting<Button>(root, "测试 FFmpeg")!;
        var reportIcon = (FontIcon)FindTemplateElement(shownSettingsView!, "TestReportIcon")!;
        ((IInvokeProvider)new ButtonAutomationPeer(ffmpegTest)).Invoke();
        await WaitForSmokeAsync(() => reportIcon is { Glyph: "\uF13E", Visibility: Visibility.Visible }, "successful test has a green check icon");
        var originalTheme = preferences.Theme;
        ChangePreferences(options => options with { Theme = ThemePreference.Dark });
        await Task.Delay(100);
        if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1")
        {
            reportIcon.StartBringIntoView();
            await Task.Delay(250);
            await CaptureAsync("test-report-success.png");
        }
        string custom = Path.Combine(profile.Root, "ffmpeg.exe");
        field.Text = custom;
        Expect(settingsSelector!.SelectedItem!.Focus(FocusState.Programmatic), "commit FFmpeg field");
        await Task.Delay(100);
        Expect(profile.Load().FfmpegPath == custom, "persist custom FFmpeg path");
        await WaitForSmokeAsync(() => reportIcon is { Glyph: "\uF13D", Visibility: Visibility.Visible }, "failed test has a red cross icon");
        if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1")
            await CaptureAsync("test-report-error.png");
        ChangePreferences(options => options with { Theme = originalTheme });
    }

    private async Task CheckClipboardSettingsAsync()
    {
        const string copied = "https://www.bilibili.com/bangumi/play/ss23";
        var picker = FindSetting<ComboBox>(root, "复制 B 站链接时")!;
        var field = input!;
        string original = field.Text;
        Expect(picker.SelectedIndex == 0 &&
            picker.Items.Cast<string>().SequenceEqual(new[] { "不处理", "填入搜索框", "自动解析" }),
            "three clipboard choices with manual handling by default");
        await ApplyClipboardLinkAsync(copied);
        Expect(field.Text == original && media is null, "disabled clipboard action ignores a copied link");

        picker.SelectedIndex = 1;
        await ApplyClipboardLinkAsync(copied);
        await pendingFileWork;
        Expect(profile.Load().ClipboardAction == ClipboardLinkAction.Fill && field.Text == copied && media is null,
            "auto-fill persists and leaves the copied link unparsed");

        picker.SelectedIndex = 2;
        await pendingFileWork;
        Expect(profile.Load().ClipboardAction == ClipboardLinkAction.Parse, "auto-parse persists");
        ShowPage(Page.Download);
        await Task.Delay(140);
        field.Text = "ss24";
        await Task.Delay(80);
        Expect(parseLink!.IsEnabled && media is null && !searchBusy, "manual typing requires the parse button");
        field.SelectAll();
        field.SelectedText = copied;
        await Task.Delay(80);
        Expect(field.Text == copied && parseLink!.IsEnabled && media is null && !searchBusy,
            "inserting pasted text requires the parse button even in auto-parse mode");
        await ApplyClipboardLinkAsync(copied);
        Expect(media?.Title == "剪贴板测试", "a clipboard change parses the link in auto-parse mode");

        media = null;
        field.Text = "ss24";
        ((IInvokeProvider)new ButtonAutomationPeer(parseLink!)).Invoke();
        await WaitForSmokeAsync(() => media?.Title == "剪贴板测试", "parse button still handles manually entered links");
        media = null;
        selected.Clear();
        field.Text = original;
        RenderDownloadBody();
        RefreshDownloadFooter();
        ShowPage(Page.Settings);
        await Task.Delay(140);
        FindSetting<ComboBox>(root, "复制 B 站链接时")!.SelectedIndex = 0;
    }

    private async Task CheckRedownloadAsync()
    {
        ChangePreferences(options => options with
        {
            Directory = Path.Combine(profile.Root, "redownload"),
            Content = MediaContent.Attachments,
            Cover = true,
            SubtitleFormat = TextExportFormat.None,
            DanmakuFormat = TextExportFormat.None,
            KeepDirectory = true
        });
        var part = new MediaPart(23, "第一集", 1, null, null, null, 23, MediaKind.Bangumi);
        media = new("重新下载测试", new Uri("https://example.invalid/cover.jpg"), [part], part.Id);
        selected.Add(part.Id);
        await EnqueueAsync(offerRedownload: true);
        await WaitForSmokeAsync(() => queue.Snapshot() is { Rows.Count: 0, History.Count: 1 }, "first download automatically leaves the queue");
        string original = queue.Snapshot().History.Single().Path;
        await EnqueueAsync();
        Expect(activeDialog is null && queue.Snapshot() is { Rows.Count: 0, History.Count: 1 }, "automatic enqueue silently skips a saved copy");
        var attempt = EnqueueAsync(offerRedownload: true);
        await WaitForSmokeAsync(() => activeDialog?.Title is "重新下载已有成品？", "manual download offers to save another copy");
        var dialog = activeDialog!;
        Expect(dialog.PrimaryButtonText == "重新下载", "duplicate file dialog has an explicit redownload button");
        await WaitForSmokeAsync(() => FindTemplateElement(dialog, "PrimaryButton") is Button, "redownload button is rendered");
        ((IInvokeProvider)new ButtonAutomationPeer((Button)FindTemplateElement(dialog, "PrimaryButton")!)).Invoke();
        await attempt;
        await WaitForSmokeAsync(() => queue.Snapshot() is { Rows.Count: 0, History.Count: 2 }, "redownload leaves another history record");
        Expect(File.Exists(original) && queue.Snapshot().History.Any(file => file.Path.EndsWith(" (2).jpg", StringComparison.Ordinal)),
            "confirming redownload preserves the original file");
    }

    private static async Task WaitForSmokeAsync(Func<bool> condition, string description)
    {
        for (int attempt = 0; attempt < 60 && !condition(); attempt++)
            await Task.Delay(25);
        Expect(condition(), description);
    }

    private sealed class SmokeBilibiliFixture : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            HttpContent content;
            switch (request.RequestUri!.AbsolutePath)
            {
                case "/pgc/view/web/season":
                    content = new StringContent("""{"code":0,"result":{"title":"剪贴板测试","episodes":[{"id":23,"cid":23,"title":"1"}]}}""");
                    break;
                case "/cover.jpg":
                    content = new ByteArrayContent([1, 2, 3]);
                    content.Headers.ContentType = new("image/jpeg");
                    break;
                default: throw new InvalidOperationException(request.RequestUri.AbsoluteUri);
            }
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = content });
        }
    }

    private async Task CheckDownloadSettingsAsync()
    {
        SelectSettings(SettingsPage.General);
        await Task.Delay(100);
        var container = FindSetting<ComboBox>(root, "封装格式");
        Expect(container?.SelectedIndex == 0 && container.Items.Cast<string>().SequenceEqual(new[] { "MKV", "MP4" }),
            "MKV is first and selected by default");
        var directory = FindSetting<TextBox>(root, "下载目录");
        Expect(directory?.Text == "", "download directory can be empty");
        await CheckPlaceholderAsync(directory!, LocalProfile.Downloads());
        Expect(ToolTipService.GetToolTip(directory!) is null, "directory placeholder has no duplicate tooltip");
        await EscapeEditorAsync(directory!, Path.Combine(profile.Root, "cancelled-edit"), "");
        Expect(directory!.Header is null && directory.TextAlignment == TextAlignment.Right &&
            container!.Header is null && container.HorizontalAlignment == HorizontalAlignment.Right, "settings controls are inline");
        Expect(FitsWindow(directory) && FitsWindow(container), "general settings are inside the viewport");
        var direct = FindSetting<ToggleSwitch>(root, "直接使用下载目录");
        Expect(direct?.IsOn == true && direct.HorizontalAlignment == HorizontalAlignment.Right, "toggle at the end of the row");
        direct!.IsOn = false;
        await pendingFileWork;
        Expect(!profile.Load().KeepDirectory, "settings switch persists changes");
        direct.IsOn = true;

        await CheckClipboardSettingsAsync();

        SelectSettings(SettingsPage.Video);
        await Task.Delay(100);
        var subtitle = FindSetting<ComboBox>(root, "字幕");
        var danmaku = FindSetting<ComboBox>(root, "弹幕");
        var embedSubtitle = FindSetting<CheckBox>(root, "将字幕封装进 MKV");
        var embedDanmaku = FindSetting<CheckBox>(root, "将弹幕封装进 MKV");
        Expect(embedSubtitle?.IsEnabled == false && embedDanmaku?.IsEnabled == false, "embeds disabled without formats");
        subtitle!.SelectedIndex = 1;
        Expect(embedSubtitle!.IsEnabled && !embedDanmaku!.IsEnabled, "subtitle format enables its own embed option");
        danmaku!.SelectedIndex = 2;
        Expect(embedDanmaku!.IsEnabled, "danmaku format enables its own embed option");
        var namePattern = FindSetting<TextBox>(root, "命名模板")!;
        await CheckPlaceholderAsync(namePattern, Preferences.DefaultNamePattern);
        SelectSettings(SettingsPage.Network);
        await Task.Delay(100);
        var agent = FindSetting<TextBox>(root, "User-Agent")!;
        Expect(agent.TextWrapping == TextWrapping.Wrap, "default UA can wrap");
        await CheckPlaceholderAsync(agent, BilibiliClient.DefaultUserAgent, "user-agent");
        await CheckPlaceholderAsync(FindSetting<TextBox>(root, "本机中转目录")!, queue.WorkRoot);
        var useProxy = FindSetting<ToggleSwitch>(root, "对 B 站接口和内建下载器使用代理")!;
        useProxy.IsOn = true;
        await Task.Delay(70);
        await CheckPlaceholderAsync(FindSetting<TextBox>(root, "代理地址")!, "127.0.0.1", "proxy");
        useProxy.IsOn = false;
        FindSetting<ComboBox>(root, "音视频下载器")!.SelectedIndex = 1;
        await Task.Delay(100);
        Expect(FindSetting<TextBox>(root, "RPC 密钥") is not null, "RPC secret uses a text field");
        await CheckPlaceholderAsync(FindSetting<TextBox>(root, "服务器共享目录")!, "环回 RPC 可留空");
        await CheckPlaceholderAsync(FindSetting<TextBox>(root, "Aria2 下载代理")!, "http://主机:端口");
        var split = FindSetting<NumberBox>(root, "单文件分片数");
        Expect(split?.Value == 5 && split.SpinButtonPlacementMode == NumberBoxSpinButtonPlacementMode.Inline,
            "split count uses the native numeric stepper");
        await EscapeEditorAsync((TextBox)FindTemplateElement(split!, "InputBox")!, "12", "5");
        settingsSelector!.SelectedItem!.Focus(FocusState.Programmatic);
    }

    private void SelectSettings(SettingsPage page) =>
        settingsSelector!.SelectedItem = settingsSelector.Items[(int)page];

    private async Task CheckPlaceholderAsync(TextBox field, string expected, string? capture = null)
    {
        string original = field.Text;
        field.Text = "";
        Expect(field.PlaceholderText == expected && field.Focus(FocusState.Programmatic), "focus the native placeholder field");
        await Task.Delay(100);
        var placeholder = FindTemplateElement(field, "PlaceholderTextContentPresenter");
        Expect(placeholder is { Visibility: Visibility.Visible, ActualHeight: > 0 }, "placeholder stays visible while focused and empty");
        bool captureEnabled = capture is not null && Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1";
        if (captureEnabled)
            await CaptureAsync($"placeholder-{capture}-empty.png");
        field.Text = expected;
        await Task.Delay(70);
        Expect(placeholder!.Visibility == Visibility.Collapsed || placeholder.Opacity == 0, "input replaces the placeholder");
        if (captureEnabled)
            await CaptureAsync($"placeholder-{capture}-typed.png");
        field.Text = original;
    }

    private async Task EscapeEditorAsync(TextBox editor, string edit, string expected)
    {
        Expect(editor.Focus(FocusState.Programmatic), "focus editable field");
        Expect(!editor.IsSpellCheckEnabled && !editor.IsTextPredictionEnabled,
            $"editable field disables text suggestions ({editor.Name}, {editor.IsSpellCheckEnabled}, {editor.IsTextPredictionEnabled})");
        editor.Text = edit;
        await Task.Delay(70);
        Expect(FindTemplateElement(editor, "DeleteButton") is not Button { ActualWidth: > 0, Visibility: Visibility.Visible },
            "clear button is hidden in the focused field");
        var focusedWindow = GetFocus();
        Expect(focusedWindow != IntPtr.Zero && PostMessage(focusedWindow, 0x0100, (IntPtr)VirtualKey.Escape, (IntPtr)1),
            "press Escape once in the focused editor");
        await WaitForSmokeAsync(() => Equals(FocusManager.GetFocusedElement(root.XamlRoot), editFocusTarget) && editor.Text == expected,
            "single Escape ends editing without focusing a menu");
    }

    private async Task CheckNarrowSettingsAsync()
    {
        var size = AppWindow.Size;
        double scale = root.XamlRoot!.RasterizationScale;
        try
        {
            AppWindow.Resize(new global::Windows.Graphics.SizeInt32((int)(640 * scale), (int)(480 * scale)));
            await Task.Delay(220);
            var agent = FindSetting<TextBox>(root, "User-Agent");
            var concurrency = FindSetting<NumberBox>(root, "同时下载任务数");
            Expect(root.ActualWidth >= 610 && root.ActualWidth <= 650, "window reaches the minimum width");
            Expect(FitsWindow(agent) && FitsWindow(concurrency), "text fields and steppers fit the minimum width");
            var offset = login.TransformToVisual(root).TransformPoint(new global::Windows.Foundation.Point(0, 0));
            Expect(offset.X > root.ActualWidth / 3 && FitsWindow(login), "toolbar actions stay on the right at minimum width");
            var tabsOffset = navigation.TransformToVisual(root).TransformPoint(new global::Windows.Foundation.Point(0, 0));
            Expect(tabsOffset.X + navigation.ActualWidth <= offset.X, "primary items do not overlap toolbar actions");
            if (Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_SMOKE_CAPTURE") == "1")
                await CaptureAsync("settings-network-narrow.png");
        }
        finally
        {
            AppWindow.Resize(size);
            await Task.Delay(180);
        }
    }

    private bool FitsWindow(FrameworkElement? element)
    {
        if (element is null || element.ActualWidth <= 0)
            return false;
        var position = element.TransformToVisual(root).TransformPoint(new global::Windows.Foundation.Point(0, 0));
        return position.X >= 0 && position.X + element.ActualWidth <= root.ActualWidth;
    }

    private global::Windows.UI.Color? BackgroundColor()
    {
        var brush = root.Background;
        if (brush is SolidColorBrush color)
            return color.Color;
        return brush is WinRT.IWinRTObject native ? SolidColorBrush.FromAbi(native.NativeObject.ThisPtr)?.Color : null;
    }

    private async Task CaptureAsync(string filename, FrameworkElement? element = null)
    {
        var bitmap = new RenderTargetBitmap();
        await bitmap.RenderAsync(element ?? root);
        var pixels = await bitmap.GetPixelsAsync();
        byte[] raw = new byte[pixels.Length];
        using (var reader = DataReader.FromBuffer(pixels))
            reader.ReadBytes(raw);
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore, (uint)bitmap.PixelWidth, (uint)bitmap.PixelHeight, 96, 96, raw);
        await encoder.FlushAsync();
        stream.Seek(0);
        using var png = new DataReader(stream);
        var encoded = new byte[await png.LoadAsync((uint)stream.Size)];
        png.ReadBytes(encoded);
        File.WriteAllBytes(Path.Combine(profile.Root, filename), encoded);
    }

    private static T? FindSetting<T>(DependencyObject element, string name) where T : FrameworkElement
    {
        if (element is FrameworkElement { Visibility: Visibility.Collapsed })
            return null;
        if (element is T setting && AutomationProperties.GetName(setting) == name)
            return setting;
        for (int index = 0; index < VisualTreeHelper.GetChildrenCount(element); index++)
            if (FindSetting<T>(VisualTreeHelper.GetChild(element, index), name) is { } found)
                return found;
        return null;
    }

    private static void Expect(bool condition, string step)
    {
        if (!condition)
            throw new InvalidOperationException("WinUI smoke check failed: " + step);
    }

    [DllImport("user32.dll", EntryPoint = "PostMessageW", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindowW(string className, string? title);

    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr WindowFromPoint(PointInt32 point);
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr GetFocus();
    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern IntPtr GetAncestor(IntPtr window, uint flags);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW", ExactSpelling = true)]
    private static extern int GetWindowLong(IntPtr window, int index);
}
#endif
