using System;
using System.Collections.Generic;
using System.IO;
using System.Reflection;
using System.Threading.Tasks;
using DownKyi.Windows.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Ellipse = Microsoft.UI.Xaml.Shapes.Ellipse;
using Windows.Storage.Pickers;
using Windows.System;
using WinRT.Interop;

namespace DownKyi.Windows;

public sealed partial class MainWindow
{
    private enum SettingsPage { General, Network, Video, Danmaku, About }

    private Grid? settingsBody;
    private SelectorBar? settingsSelector;
    private readonly Dictionary<SettingsPage, FrameworkElement> settingsSections = new();
    private readonly HashSet<SettingsPage> settingsSectionsNeedingRefresh = new();
    private SettingsPage? shownSettingsSection;
    private FrameworkElement? shownSettingsView;

    private FrameworkElement BuildSettings()
    {
        settingsSelector = new SelectorBar { HorizontalAlignment = HorizontalAlignment.Center };
        AutomationProperties.SetName(settingsSelector, "设置分类");
        string[] names = ["常规", "网络", "视频", "弹幕", "关于"];
        foreach (string label in names)
            settingsSelector.Items.Add(new SelectorBarItem { Text = label });
        settingsBody = new Grid { HorizontalAlignment = HorizontalAlignment.Center };
        var form = new Grid();
        form.Children.Add(settingsBody);
        var viewer = Ui.Scroll(form);
        viewer.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        viewer.SizeChanged += (_, args) => settingsBody.Width = Math.Min(730, Math.Max(0, args.NewSize.Width - 44));
        settingsSelector.SelectionChanged += (_, _) =>
        {
            RenderSettings();
            viewer.ChangeView(null, 0, null, disableAnimation: true);
        };
        settingsSelector.SelectedItem = settingsSelector.Items[0];
        if (shownSettingsView is null)
            RenderSettings();
        var grid = Ui.Grid([Ui.Auto, Ui.Star]);
        grid.RowSpacing = 10;
        Ui.Put(grid, settingsSelector);
        Ui.Put(grid, viewer, 1);
        return grid;
    }

    private void RenderSettings(bool rebuild = false)
    {
        if (settingsSelector?.SelectedItem is not { } category || settingsBody is null)
            return;
        var section = (SettingsPage)settingsSelector.Items.IndexOf(category);
        if (settingsSections.TryGetValue(section, out var view) && (rebuild || settingsSectionsNeedingRefresh.Contains(section)))
        {
            settingsBody.Children.Remove(view);
            view = null;
        }
        if (view is null)
        {
            view = section switch
            {
                SettingsPage.General => GeneralSettings(), SettingsPage.Network => NetworkSettingsView(),
                SettingsPage.Video => VideoSettings(), SettingsPage.Danmaku => DanmakuSettingsView(),
                _ => AboutSettings()
            };
            view.Margin = new(10, 11, 10, 10);
            settingsSections[section] = view;
            settingsBody.Children.Add(view);
        }
        if (shownSettingsView is not null && !ReferenceEquals(shownSettingsView, view))
            shownSettingsView.Visibility = Visibility.Collapsed;
        view.Visibility = Visibility.Visible;
        shownSettingsSection = section;
        shownSettingsView = view;
        settingsSectionsNeedingRefresh.Remove(section);
    }

    private void InvalidateSettings(Preferences previous, Preferences next)
    {
        if ((previous.Directory, previous.KeepDirectory, previous.NewJobContainer, previous.ClipboardAction,
                previous.AutoParseStreams, previous.ParseScope, previous.AutoDownload, previous.QuitWhenDone, previous.HistorySort, previous.Theme) !=
            (next.Directory, next.KeepDirectory, next.NewJobContainer, next.ClipboardAction,
                next.AutoParseStreams, next.ParseScope, next.AutoDownload, next.QuitWhenDone, next.HistorySort, next.Theme))
            Invalidate(SettingsPage.General);
        if ((previous.Network, previous.Aria, previous.Concurrency, previous.TransferDirectory) !=
            (next.Network, next.Aria, next.Concurrency, next.TransferDirectory))
            Invalidate(SettingsPage.Network);
        if ((previous.FfmpegPath, previous.Choice, previous.Content, previous.Cover, previous.SubtitleExport, previous.DanmakuExport,
                previous.EmbedSubtitles, previous.EmbedDanmaku, previous.NewJobContainer, previous.NamePattern, previous.PadPartNumber, previous.DateFormat) !=
            (next.FfmpegPath, next.Choice, next.Content, next.Cover, next.SubtitleExport, next.DanmakuExport,
                next.EmbedSubtitles, next.EmbedDanmaku, next.NewJobContainer, next.NamePattern, next.PadPartNumber, next.DateFormat))
            Invalidate(SettingsPage.Video);
        if (previous.Comments != next.Comments)
            Invalidate(SettingsPage.Danmaku);

        void Invalidate(SettingsPage section)
        {
            if (current != Page.Settings || shownSettingsSection != section)
                settingsSectionsNeedingRefresh.Add(section);
        }
    }

    private FrameworkElement GeneralSettings()
    {
        return Ui.Column(28,
            SettingsGroup("保存位置与格式",
                DirectorySettings("下载目录", LocalProfile.Downloads(), () => preferences.Directory,
                    value => ChangePreferences(options => options with { Directory = value }), PickerLocationId.Downloads),
                SettingToggle("直接使用下载目录", preferences.KeepDirectory,
                    value => ChangePreferences(options => options with { KeepDirectory = value })),
                SettingPicker("封装格式", Enum.GetValues<MediaContainer>(), preferences.NewJobContainer, ContainerLabel,
                    value => ChangePreferences(options => options with { Container = value }))),
            SettingsGroup("剪贴板与解析",
                SettingPicker("复制 B 站链接时", Enum.GetValues<ClipboardLinkAction>(), preferences.ClipboardAction, action => action switch
                {
                    ClipboardLinkAction.Fill => "填入搜索框", ClipboardLinkAction.Parse => "自动解析", _ => "不处理"
                }, action => ChangePreferences(options => options with { ClipboardAction = action })),
                SettingToggle("获取视频详情后自动解析播放流", preferences.AutoParseStreams,
                    value => ChangePreferences(options => options with { AutoParseStreams = value })),
                SettingPicker("默认解析范围", Enum.GetValues<ParseScope>(), preferences.ParseScope, value => value switch
                {
                    ParseScope.Section => "当前分区", ParseScope.All => "全部分集", _ => "所选分集"
                }, value => ChangePreferences(options => options with { ParseScope = value })),
                SettingToggle("解析完成后自动下载", preferences.AutoDownload,
                    value => ChangePreferences(options => options with { AutoDownload = value }))),
            SettingsGroup("下载完成",
                SettingPicker("全部保存成功后", new[] { false, true }, preferences.QuitWhenDone, value => value ? "退出应用" : "无操作",
                    value => ChangePreferences(options => options with { QuitWhenDone = value })),
                SettingPicker("下载记录排序", Enum.GetValues<HistorySort>(), preferences.HistorySort, SortLabel,
                    value => ChangePreferences(options => options with { HistorySort = value }))),
            SettingsGroup("外观", SettingPicker("主题", Enum.GetValues<ThemePreference>(), preferences.Theme, value => value switch
            {
                ThemePreference.Light => "浅色", ThemePreference.Dark => "深色", _ => "跟随系统"
            }, value => ChangePreferences(options => options with { Theme = value }))));
    }

    private FrameworkElement NetworkSettingsView()
    {
        void Network(Func<NetworkSettings, NetworkSettings> change) => ChangePreferences(options => options with { Network = change(options.Network) });
        void Aria(Func<AriaSettings, AriaSettings> change) => ChangePreferences(options => options with { Aria = change(options.Aria) });
        var proxyStatus = Ui.Text(size: 12, secondary: true);
        void ValidateProxy()
        {
            try { _ = preferences.Network.CreateProxy(); proxyStatus.Text = ""; }
            catch (InvalidOperationException error) { proxyStatus.Text = error.Message; }
            proxyStatus.Visibility = proxyStatus.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        }
        var proxyFields = SettingsRows(
            SettingsField("代理地址", () => preferences.Network.ProxyHost,
                value => { Network(current => current with { ProxyHost = value.Trim() }); ValidateProxy(); }, "127.0.0.1").View,
            SettingNumber("代理端口", preferences.Network.ProxyPort, 1, 65535, value => { Network(current => current with { ProxyPort = value }); ValidateProxy(); }),
            proxyStatus);
        proxyFields.Visibility = preferences.Network.UseProxy ? Visibility.Visible : Visibility.Collapsed;
        ValidateProxy();
        var proxyToggle = SettingToggle("对 B 站接口和内建下载器使用代理", preferences.Network.UseProxy, value =>
        {
            Network(current => current with { UseProxy = value });
            proxyFields.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
            ValidateProxy();
        });
        var status = new TestReport();
        string readSecret = "";
        var secret = SettingsFieldAsync("RPC 密钥", () => readSecret, async value =>
        {
            var settings = preferences.Aria;
            try
            {
                await QueueFileWork(() => profile.SetAriaSecret(settings, value));
                if (preferences.Aria.Address == settings.Address)
                    readSecret = value;
            }
            catch (Exception error) { status.Show("无法保存 RPC 密钥 · " + error.Message, false); }
        });
        int secretLoad = 0;
        async Task<bool> LoadSecretAsync()
        {
            var settings = preferences.Aria;
            int request = ++secretLoad;
            secret.Input.IsEnabled = false;
            readSecret = secret.Input.Text = "";
            try
            {
                string value = await QueueFileWork(() => profile.AriaSecret(settings));
                if (request == secretLoad)
                    readSecret = secret.Input.Text = value;
                return request == secretLoad;
            }
            catch (Exception error)
            {
                if (request == secretLoad)
                    status.Show("无法读取 RPC 密钥 · " + error.Message, false);
                return false;
            }
            finally
            {
                if (request == secretLoad)
                    secret.Input.IsEnabled = true;
            }
        }
        Task<bool> secretLoading = LoadSecretAsync();
        void SetRpcAddress(string value)
        {
            if (value.Trim() == preferences.Aria.Address)
                return;
            Aria(current => current with { Address = value.Trim() });
            status.Show("");
            secretLoading = LoadSecretAsync();
        }
        var rpcAddress = SettingsField("RPC 地址", () => preferences.Aria.Address, SetRpcAddress);
        var test = new Button { Content = "测试 RPC 连接" };
        test.Click += async (_, _) =>
        {
            test.IsEnabled = false;
            SetRpcAddress(rpcAddress.Input.Text);
            var checkedOptions = preferences.Aria;
            status.Show("正在连接 Aria2…");
            try
            {
                if (!await secretLoading || preferences.Aria.Address != checkedOptions.Address || closing)
                    return;
                using var rpc = new AriaClient(checkedOptions, secret.Input.Text);
                string version = await rpc.VersionAsync(lifetime.Token);
                if (preferences.Aria.Address == checkedOptions.Address)
                    status.Show("已连接 Aria2 " + version, true);
            }
            catch (Exception error)
            {
                if (!closing && preferences.Aria.Address == checkedOptions.Address)
                    status.Show("连接失败 · " + error.Message, false);
            }
            finally { test.IsEnabled = true; }
        };
        var ariaFields = SettingsRows(
            rpcAddress.View,
            secret.View,
            SettingsField("服务器共享目录", () => preferences.Aria.SharedDirectory,
                value => Aria(current => current with { SharedDirectory = value.Trim() }), "环回 RPC 可留空").View,
            SettingNumber("单文件分片数", preferences.Aria.Split, 1, 16,
                value => Aria(current => current with { Split = value }), steps: true),
            SettingNumber("单文件限速（KiB/s，0 为不限）", preferences.Aria.SpeedKiB, 0, int.MaxValue,
                value => Aria(current => current with { SpeedKiB = value })),
            SettingPicker("文件预分配", new[] { "none", "prealloc", "trunc", "falloc" }, preferences.Aria.Allocation, value => value switch
            {
                "prealloc" => "预分配", "trunc" => "截断", "falloc" => "快速分配", _ => "不预分配"
            }, value => Aria(current => current with { Allocation = value })),
            SettingsField("Aria2 下载代理", () => preferences.Aria.Proxy,
                value => Aria(current => current with { Proxy = value.Trim() }), "http://主机:端口").View,
            test, status.View);
        ariaFields.Visibility = preferences.Aria.Enabled ? Visibility.Visible : Visibility.Collapsed;
        return Ui.Column(28,
            SettingsGroup("请求",
                SettingsField("User-Agent", () => preferences.Network.UserAgent,
                    value => Network(current => current with { UserAgent = value.Trim() }), BilibiliClient.DefaultUserAgent, wrap: true).View),
            SettingsGroup("HTTP 代理", proxyToggle, proxyFields),
            SettingsGroup("下载器",
                SettingNumber("同时下载任务数", preferences.Concurrency, 1, 6,
                    value => ChangePreferences(options => options with { Concurrency = value }), steps: true),
                SettingPicker("音视频下载器", new[] { false, true }, preferences.Aria.Enabled, value => value ? "外部 Aria2" : "内建下载器", value =>
                {
                    Aria(current => current with { Enabled = value });
                    ariaFields.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
                }),
                DirectorySettings("本机中转目录", queue.WorkRoot, () => preferences.TransferDirectory,
                    value => ChangePreferences(options => options with { TransferDirectory = value }), PickerLocationId.ComputerFolder),
                ariaFields));
    }

    private FrameworkElement VideoSettings()
    {
        void Choice(Func<StreamChoice, StreamChoice> update)
        {
            ChangePreferences(options => options with { Choice = update(options.Choice) });
            BuildQuickChoices();
            RefreshDownloadFooter();
        }
        var audio = Ui.Pick("音质", MediaLabels.AudioOrder, preferences.Choice.Audio, MediaLabels.Audio,
            value => Choice(current => current with { Audio = value }), header: false);
        var embedSubtitles = Ui.Check("将字幕封装进 MKV", preferences.EmbedSubtitles,
            value => ChangePreferences(options => options with { EmbedSubtitles = value }));
        var embedDanmaku = Ui.Check("将弹幕封装进 MKV", preferences.EmbedDanmaku,
            value => ChangePreferences(options => options with { EmbedDanmaku = value }));
        var embed = SettingsRows(embedSubtitles, embedDanmaku);
        var mp4Note = Ui.Text("MP4 下载任务将字幕和弹幕保存为独立文件。", 12, secondary: true);
        var srtNote = Ui.Text("SRT 弹幕仅保留文字和时间。", 12, secondary: true);
        void UpdateMediaOptions()
        {
            audio.IsEnabled = preferences.Content is MediaContent.Both or MediaContent.Audio;
            bool hasVideo = preferences.Content is MediaContent.Both or MediaContent.Video;
            bool mkv = preferences.NewJobContainer == MediaContainer.Mkv;
            embed.Visibility = hasVideo && mkv ? Visibility.Visible : Visibility.Collapsed;
            embedSubtitles.IsEnabled = preferences.SubtitleExport != TextExportFormat.None;
            embedDanmaku.IsEnabled = preferences.DanmakuExport != TextExportFormat.None;
            mp4Note.Visibility = !mkv &&
                (preferences.SubtitleExport != TextExportFormat.None || preferences.DanmakuExport != TextExportFormat.None)
                ? Visibility.Visible : Visibility.Collapsed;
            srtNote.Visibility = preferences.DanmakuExport == TextExportFormat.Srt ? Visibility.Visible : Visibility.Collapsed;
        }
        UpdateMediaOptions();
        return Ui.Column(28,
            FfmpegSettings(),
            SettingsGroup("画质与下载内容",
                SettingPicker("画质", MediaLabels.QualityOrder, preferences.Choice.Quality, MediaLabels.Quality, value => Choice(current => current with { Quality = value })),
                SettingPicker("优先编码", new[] { 7, 12, 13 }, preferences.Choice.Codec, value => MediaLabels.Codec(value), value => Choice(current => current with { Codec = value })),
                SettingsRow("音质", audio),
                Ui.Button("恢复原版画质、编码和音质", () => { Choice(_ => new()); RenderSettings(rebuild: true); }),
                SettingPicker("音视频", Enum.GetValues<MediaContent>(), preferences.Content, value => value switch
                {
                    MediaContent.Video => "仅视频", MediaContent.Audio => "仅音频", MediaContent.Attachments => "仅附加文件", _ => "视频与音频"
                }, value => { ChangePreferences(options => options with { Content = value }); UpdateMediaOptions(); }),
                SettingToggle("保存封面", preferences.Cover, value => ChangePreferences(options => options with { Cover = value }))),
            SettingsGroup("字幕与弹幕",
                SettingPicker("字幕", Enum.GetValues<TextExportFormat>(), preferences.SubtitleExport, TextFormatLabel,
                    value => { ChangePreferences(options => options with { SubtitleFormat = value }); UpdateMediaOptions(); }),
                SettingPicker("弹幕", Enum.GetValues<TextExportFormat>(), preferences.DanmakuExport, TextFormatLabel,
                    value => { ChangePreferences(options => options with { DanmakuFormat = value }); UpdateMediaOptions(); }),
                embed, mp4Note, srtNote),
            SettingsGroup("文件命名",
                SettingsField("命名模板", () => preferences.NamePattern,
                    value => ChangePreferences(options => options with { NamePattern = value }), Preferences.DefaultNamePattern).View,
                Ui.Text("{id} 视频编号 · {title} 主标题 · {part} 分集标题 · {number} 序号 · {partSuffix} 分集后缀 · {av} AV 号 · {bv} BV 号 · {cid} CID · {uploader} UP 主 · {date} 发布日期",
                    12, secondary: true),
                SettingToggle("分集序号补零", preferences.PadPartNumber, value => ChangePreferences(options => options with { PadPartNumber = value })),
                SettingPicker("发布日期格式", new[] { "yyyy-MM-dd", "yyyy.MM.dd" }, preferences.DateFormat, value => value,
                    value => ChangePreferences(options => options with { DateFormat = value })),
                Ui.Button("恢复默认模板", () => { ChangePreferences(options => options with { NamePattern = Preferences.DefaultNamePattern }); RenderSettings(rebuild: true); })));
    }

    private FrameworkElement FfmpegSettings()
    {
        var status = new TestReport();
        var restore = new Button { Content = "恢复自动检测" };
        TextBox? commandField = null;
        var automatic = Task.Run(() => MediaProcessor.FindFfmpeg());
        int revision = 0;
        async Task RefreshStatusAsync()
        {
            int request = ++revision;
            string value = preferences.FfmpegPath ?? "";
            restore.IsEnabled = value.Length > 0;
            var autoPath = await automatic;
            string? path = value.Length == 0 ? autoPath : await Task.Run(() => MediaProcessor.FindFfmpeg(value));
            if (closing || request != revision || value != (preferences.FfmpegPath ?? ""))
                return;
            commandField!.PlaceholderText = autoPath ?? "未找到 FFmpeg";
            status.Show(path is not null ? "" :
                value.Length == 0 ? MediaProcessor.MissingFfmpeg : "找不到指定的 FFmpeg，请重新选择。", false);
        }
        void SavePath(string value)
        {
            ChangePreferences(options => options with { FfmpegPath = value.Trim().Trim('"') });
            _ = RefreshStatusAsync();
        }
        var field = SettingsField("FFmpeg 路径", () => preferences.FfmpegPath ?? "", SavePath, "自动检测 FFmpeg");
        commandField = field.Input;
        var browse = Ui.Button("选择可执行文件…", async () =>
        {
            try
            {
                var picker = new FileOpenPicker();
                picker.FileTypeFilter.Add(".exe");
                InitializeWithWindow.Initialize(picker, hwnd);
                if (await picker.PickSingleFileAsync() is { } selected)
                {
                    SavePath(selected.Path);
                    field.Input.Text = selected.Path;
                }
            }
            catch (Exception error) { Notice("无法选择 FFmpeg · " + error.Message); }
        });
        restore.Click += (_, _) => { SavePath(""); field.Input.Text = ""; };
        var test = new Button { Content = "测试 FFmpeg" };
        AutomationProperties.SetName(test, "测试 FFmpeg");
        test.Click += async (_, _) =>
        {
            string? current = preferences.FfmpegPath;
            test.IsEnabled = false;
            status.Show("正在检测 FFmpeg…");
            try
            {
                string version = await Task.Run(() => MediaProcessor.CheckFfmpegAsync(current, lifetime.Token));
                if (preferences.FfmpegPath == current)
                    status.Show(version, true);
            }
            catch (Exception error)
            {
                if (preferences.FfmpegPath == current)
                    status.Show(error.Message, false);
            }
            finally { test.IsEnabled = true; }
        };
        _ = RefreshStatusAsync();
        return SettingsGroup("FFmpeg", field.View, Ui.Row(8, browse, restore, test), status.View);
    }

    private static string ContainerLabel(MediaContainer container) => container == MediaContainer.Mkv ? "MKV" : "MP4";
    private static string TextFormatLabel(TextExportFormat format) => format switch
    {
        TextExportFormat.Ass => "ASS", TextExportFormat.Srt => "SRT", _ => "不保存"
    };

    private sealed class TestReport
    {
        private readonly TextBlock label = Ui.Text();
        private readonly FontIcon icon = new()
        {
            Name = "TestReportIcon", FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"),
            FontSize = 13, Style = Ui.Style("TestBadgeIcon")
        };
        private readonly Ellipse circle = new();
        private readonly Grid badge = new() { Width = 14, Height = 14, VerticalAlignment = VerticalAlignment.Top, Margin = new(0, 3, 0, 0) };
        public Grid View { get; } = Ui.Grid([Ui.Auto], Ui.Auto, Ui.Star);

        public TestReport()
        {
            View.ColumnSpacing = 8;
            View.Visibility = Visibility.Collapsed;
            label.IsTextSelectionEnabled = true;
            AutomationProperties.SetLiveSetting(label, AutomationLiveSetting.Polite);
            AutomationProperties.SetAccessibilityView(badge, AccessibilityView.Raw);
            badge.Children.Add(circle);
            badge.Children.Add(icon);
            Ui.Put(View, badge);
            Ui.Put(View, label, column: 1);
        }

        public void Show(string text, bool? success = null)
        {
            label.Text = text;
            label.Style = Ui.Style(success switch { true => "TestSuccessText", false => "TestErrorText", _ => "AppText" });
            badge.Visibility = success.HasValue ? Visibility.Visible : Visibility.Collapsed;
            if (success is bool ok)
            {
                icon.Glyph = ok ? "\uF13E" : "\uF13D";
                circle.Style = Ui.Style(ok ? "TestSuccessBadge" : "TestErrorBadge");
            }
            View.Visibility = text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        }
    }

    private static FrameworkElement SettingsGroup(string title, params FrameworkElement[] rows)
    {
        var heading = Ui.Text(title, 13, bold: true);
        heading.Margin = new(10, 0, 0, 0);
        var card = Ui.Card(SettingsRows(rows), 0);
        card.Padding = new(12, 2, 12, 2);
        return Ui.Column(9, heading, card);
    }

    private static StackPanel SettingsRows(params FrameworkElement[] rows)
    {
        var panel = Ui.Column(0);
        var dividers = new Border[rows.Length];
        for (int index = 0; index < rows.Length; index++)
        {
            var item = rows[index];
            dividers[index] = Ui.Separator();
            panel.Children.Add(dividers[index]);
            panel.Children.Add(item);
            if (item is Button or StackPanel { Orientation: Orientation.Horizontal })
                item.Margin = new(0, 9, 0, 9);
            else if (item is not StackPanel)
                item.Margin = new(0, 3, 0, 3);
            item.RegisterPropertyChangedCallback(UIElement.VisibilityProperty, (_, _) => UpdateDividers());
        }
        UpdateDividers();
        return panel;

        void UpdateDividers()
        {
            bool hasPreviousRow = false;
            for (int index = 0; index < rows.Length; index++)
            {
                bool visible = rows[index].Visibility == Visibility.Visible;
                dividers[index].Visibility = hasPreviousRow && visible ? Visibility.Visible : Visibility.Collapsed;
                hasPreviousRow |= visible;
            }
        }
    }

    private static FrameworkElement SettingsRow(string label, FrameworkElement value, bool stretch = false)
    {
        var row = stretch ? Ui.Grid([Ui.Auto], Ui.Auto, Ui.Star) : Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
        row.ColumnSpacing = 14;
        row.MinHeight = 32;
        var title = Ui.Text(label, 13);
        title.VerticalAlignment = VerticalAlignment.Center;
        value.VerticalAlignment = VerticalAlignment.Center;
        value.HorizontalAlignment = stretch ? HorizontalAlignment.Stretch : HorizontalAlignment.Right;
        Ui.Put(row, title);
        Ui.Put(row, value, column: 1);
        return row;
    }

    private static FrameworkElement SettingPicker<T>(string label, System.Collections.Generic.IEnumerable<T> values,
        T selected, Func<T, string> describe, Action<T> change) =>
        SettingsRow(label, Ui.Pick(label, values, selected, describe, change, header: false));

    private FrameworkElement SettingNumber(string label, int value, int min, int max, Action<int> change, bool steps = false)
    {
        var number = Ui.Number(label, value, min, max, EndEditing, change);
        number.Header = null;
        number.Width = steps ? 132 : 104;
        number.SpinButtonPlacementMode = steps ? NumberBoxSpinButtonPlacementMode.Inline : NumberBoxSpinButtonPlacementMode.Hidden;
        return SettingsRow(label, number);
    }

    private static ContentControl SettingToggle(string label, bool value, Action<bool> change)
    {
        var toggle = new ToggleSwitch { IsOn = value, OnContent = null, OffContent = null, MinWidth = 0, Width = 42 };
        AutomationProperties.SetName(toggle, label);
        toggle.Toggled += (_, _) => change(toggle.IsOn);
        return new()
        {
            Content = SettingsRow(label, toggle),
            HorizontalContentAlignment = HorizontalAlignment.Stretch
        };
    }

    private (FrameworkElement View, TextBox Input) SettingsField(string label, Func<string> current,
        Action<string> save, string placeholder = "", bool wrap = false)
        => SettingsFieldAsync(label, current, value => { save(value); return Task.CompletedTask; }, placeholder, wrap);

    private (FrameworkElement View, TextBox Input) SettingsFieldAsync(string label, Func<string> current,
        Func<string, Task> save, string placeholder = "", bool wrap = false)
    {
        var input = InputField(label, current(), placeholder, field => field.Text = current());
        input.Header = null;
        input.TextAlignment = TextAlignment.Right;
        if (wrap)
        {
            input.TextWrapping = TextWrapping.Wrap;
            input.VerticalContentAlignment = VerticalAlignment.Top;
            input.Height = 52;
        }
        string? pending = null;
        async Task CommitAsync()
        {
            string value = input.Text;
            if (closing || value == current() || value == pending)
                return;
            pending = value;
            await AwaitSettingEditAsync(save(value));
            if (pending == value)
            {
                pending = null;
                if (input.Text == value)
                    input.Text = current();
            }
        }
        input.GotFocus += (_, _) => commitFocusedSetting = CommitAsync;
        input.LostFocus += async (_, _) =>
        {
            if (commitFocusedSetting == CommitAsync)
                commitFocusedSetting = null;
            await CommitAsync();
        };
        input.PreviewKeyDown += async (_, args) =>
        {
            if (args.Key != VirtualKey.Enter)
                return;
            args.Handled = true;
            await CommitAsync();
            if (input.FocusState != FocusState.Unfocused)
                EndEditing();
        };
        return (SettingsRow(label, input, stretch: true), input);
    }

    private FrameworkElement DirectorySettings(string label, string defaultPath, Func<string> current, Action<string> save,
        PickerLocationId startLocation)
    {
        Button? reset = null;
        void RefreshReset()
        {
            if (reset is null)
                return;
            reset.IsEnabled = !string.IsNullOrWhiteSpace(current());
            reset.Visibility = reset.IsEnabled || startLocation != PickerLocationId.Downloads ? Visibility.Visible : Visibility.Collapsed;
        }
        int pathEdit = 0;
        async Task SetPathAsync(string input)
        {
            int revision = ++pathEdit;
            try
            {
                string path = input.Trim().Trim('"');
                if (path.Length != 0 && !Path.IsPathFullyQualified(path))
                    throw new ArgumentException("请输入完整的目录路径。");
                string normalized = path.Length == 0 ? "" : Path.GetFullPath(path);
                if (await Task.Run(() => File.Exists(normalized)))
                    throw new ArgumentException("这个路径指向文件。请选择一个目录。");
                if (revision != pathEdit)
                    return;
                save(normalized);
                RefreshReset();
            }
            catch (Exception error) { Notice("无法保存目录 · " + error.Message); }
        }
        var field = SettingsFieldAsync(label, current, SetPathAsync, defaultPath);
        var pick = Ui.Button(startLocation == PickerLocationId.Downloads ? "选择下载目录…" : "更改中转目录…", async () =>
        {
            if (await PickDirectoryAsync(startLocation) is { } path)
            {
                await AwaitSettingEditAsync(SetPathAsync(path));
                field.Input.Text = current();
            }
        });
        var open = Ui.Button("在资源管理器中打开", async () =>
        {
            try
            {
                string path = string.IsNullOrWhiteSpace(current()) ? defaultPath : current();
                await Task.Run(() => Directory.CreateDirectory(path));
                if (!closing)
                    OpenPath(path);
            }
            catch (Exception error) { Notice("无法打开目录 · " + error.Message); }
        });
        reset = Ui.Button("恢复默认", async () => { await AwaitSettingEditAsync(SetPathAsync("")); field.Input.Text = current(); });
        RefreshReset();
        return SettingsRows(field.View, Ui.Row(8, pick, open, reset));
    }

    private FrameworkElement DanmakuSettingsView()
    {
        void Change(Func<DanmakuSettings, DanmakuSettings> update) => ChangePreferences(options => options with { Comments = update(options.Comments) });
        var saved = preferences.Comments;
        var resolution = SettingsRows(
            SettingNumber("宽度", saved.Width, 320, 8192, value => Change(current => current with { Width = value })),
            SettingNumber("高度", saved.Height, 180, 4320, value => Change(current => current with { Height = value })));
        resolution.Visibility = saved.CustomResolution ? Visibility.Visible : Visibility.Collapsed;
        return Ui.Column(28,
            SettingsGroup("显示内容",
                SettingToggle("过滤顶部弹幕", !saved.Top, value => Change(current => current with { Top = !value })),
                SettingToggle("过滤底部弹幕", !saved.Bottom, value => Change(current => current with { Bottom = !value })),
                SettingToggle("过滤滚动弹幕", !saved.Scrolling, value => Change(current => current with { Scrolling = !value }))),
            SettingsGroup("字幕画布",
                SettingToggle("自定义分辨率", saved.CustomResolution, value =>
                {
                    Change(current => current with { CustomResolution = value });
                    resolution.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
                }),
                resolution,
                SettingsField("字体", () => preferences.Comments.Font, value => Change(current => current with { Font = value })).View,
                SettingNumber("字号", saved.FontSize, 10, 120, value => Change(current => current with { FontSize = value }), steps: true),
                SettingNumber("弹幕行数（0 为自动）", saved.Rows, 0, 100,
                    value => Change(current => current with { Rows = value }), steps: true),
                SettingPicker("布局", new[] { true, false }, saved.AvoidOverlap, value => value ? "按行避让" : "循环用行",
                    value => Change(current => current with { AvoidOverlap = value }))));
    }

    private static FrameworkElement AboutSettings()
    {
        var version = Assembly.GetExecutingAssembly().GetName().Version?.ToString(3) ?? "开发版本";
        return SettingsGroup("DownKyi Next",
            SettingsRow("版本", Ui.Text(version, 13, secondary: true)),
            SettingsRow("Windows 版", Ui.Text("C#、WinUI 3 · Native AOT 构建", 13, secondary: true)),
            Ui.Text("基于 leiurayer 的 DownKyi 1.6.1 重构，独立维护。"),
            Ui.Link("查看开源许可（GPL-3.0）", "https://www.gnu.org/licenses/gpl-3.0.en.html"));
    }
}
