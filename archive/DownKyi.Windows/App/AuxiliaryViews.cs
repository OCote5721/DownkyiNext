using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using DownKyi.Windows.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using QRCoder;
using Windows.Storage.Pickers;
using Windows.System;
using WinRT.Interop;

namespace DownKyi.Windows;

public sealed partial class MainWindow
{
    private bool? lastLoginState;
    private Action? reloadAccount;

    private void UpdateLoginButton()
    {
        bool signedIn = client.IsLoggedIn;
        login.IsEnabled = !queueView.HasRunning && !streamBusy && !enqueueBusy;
        if (lastLoginState == signedIn)
            return;
        lastLoginState = signedIn;
        string label = signedIn ? "已登录 B 站" : "扫码登录 B 站";
        login.Content = signedIn ? new SymbolIcon(Symbol.Contact) : new FontIcon
        {
            FontFamily = new FontFamily("Segoe Fluent Icons"),
            Glyph = "\uED14", // QRCode
            FontSize = 18
        };
        ToolTipService.SetToolTip(login, label);
        AutomationProperties.SetName(login, label);
        reloadAccount?.Invoke();
    }

    private async void LoginClickAsync()
    {
        if (activeDialog is not null || queueView.HasRunning || streamBusy || enqueueBusy)
            return;
        if (client.IsLoggedIn)
        {
            if (!await ConfirmAsync("退出 B 站登录？", "再次访问账号内容时需要扫码登录。", "退出登录"))
                return;
            try
            {
                await QueueFileWork(profile.ClearSession);
                client.Logout();
                UpdateLoginButton();
            }
            catch (Exception error) { Notice("无法退出登录 · " + error.Message); }
            return;
        }

        using var dialogLifetime = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        var status = Ui.Text("正在获取二维码…", secondary: true);
        status.TextAlignment = TextAlignment.Center;
        status.IsTextSelectionEnabled = true;
        var image = new Image { Width = 190, Height = 190, HorizontalAlignment = HorizontalAlignment.Center, Visibility = Visibility.Collapsed };
        AutomationProperties.SetName(image, "B 站登录二维码");
        var busy = new ProgressRing { IsActive = true, Width = 30, Height = 30, HorizontalAlignment = HorizontalAlignment.Center };
        var commands = Ui.Column(10, busy, image, status);
        var agreement = new ContentDialog
        {
            Title = "扫码登录 B 站", Content = commands, CloseButtonText = "关闭", DefaultButton = ContentDialogButton.Close
        };
        bool polling = false;
        var refresh = new Button { Content = "刷新二维码", Style = Ui.Style("AccentButtonStyle") };
        refresh.Click += async (_, _) => await PollAsync();
        refresh.Visibility = Visibility.Collapsed;
        refresh.HorizontalAlignment = HorizontalAlignment.Center;
        commands.Children.Add(refresh);
        agreement.Opened += async (_, _) => await PollAsync();
        agreement.Closing += (_, _) => dialogLifetime.Cancel();
        try { await DialogAsync(agreement); }
        catch (Exception error) when (!closing) { Notice("无法打开登录界面 · " + error.Message); }
        finally { dialogLifetime.Cancel(); }

        async Task PollAsync()
        {
            if (polling || dialogLifetime.IsCancellationRequested)
                return;
            polling = true;
            var ct = dialogLifetime.Token;
            refresh.Visibility = Visibility.Collapsed;
            busy.Visibility = Visibility.Visible;
            image.Visibility = Visibility.Collapsed;
            status.Text = "正在获取二维码…";
            try
            {
                var qr = await client.GetQrAsync(ct);
                using var generator = new QRCodeGenerator();
                using var data = generator.CreateQrCode(qr.Url, QRCodeGenerator.ECCLevel.M);
                using var png = new PngByteQRCode(data);
                image.Source = await BitmapAsync(png.GetGraphic(6));
                ct.ThrowIfCancellationRequested();
                image.Visibility = Visibility.Visible;
                busy.Visibility = Visibility.Collapsed;
                status.Text = "打开哔哩哔哩 App 扫码";
                while (!ct.IsCancellationRequested)
                {
                    await Task.Delay(2000, ct);
                    var result = await client.PollQrAsync(qr.Key, ct);
                    ct.ThrowIfCancellationRequested();
                    switch (result.Code)
                    {
                        case 0:
                            try
                            {
                                var cookies = client.Session();
                                await QueueFileWork(() => profile.WriteSession(cookies));
                            }
                            catch (Exception error) { Notice("当前会话已登录，无法保存登录信息 · " + error.Message); }
                            UpdateLoginButton();
                            agreement.Hide();
                            return;
                        case 86101: status.Text = "打开哔哩哔哩 App 扫码"; break;
                        case 86090: status.Text = "已扫码，请在手机上确认"; break;
                        case 86038: throw new InvalidOperationException("二维码已过期。");
                        default: throw new InvalidOperationException(result.Message.Length > 0 ? result.Message : $"扫码登录失败（{result.Code}）。");
                    }
                }
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { }
            catch (Exception error)
            {
                if (!ct.IsCancellationRequested)
                {
                    status.Text = error.Message;
                    refresh.Visibility = Visibility.Visible;
                    image.Visibility = Visibility.Collapsed;
                }
            }
            finally { busy.Visibility = Visibility.Collapsed; polling = false; }
        }
    }

    private FrameworkElement BuildAccount()
    {
        LibrarySection section = LibrarySection.Favorites;
        IReadOnlyList<LibraryFolder> folders = [];
        long? folder = null;
        int follow = 1;
        LibraryToken? next = null;
        CancellationTokenSource? request = null;
        var entriesByInput = new Dictionary<string, LibraryEntry>();
        var accountItems = new ObservableCollection<string>();
        bool initialized = false;
        var options = Ui.Row(8);
        var uid = InputField("UP 主 UID", "", placeholder: "UP 主 UID");
        uid.Header = null;
        uid.Width = 135;
        var message = Ui.Text(secondary: true);
        message.IsTextSelectionEnabled = true;
        var list = new ListView
        {
            SelectionMode = ListViewSelectionMode.None, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            ItemsSource = accountItems, ItemTemplate = Ui.ListRowTemplate()
        };
        list.ContainerContentChanging += BindEntry;
        AutomationProperties.SetName(list, "账号内容列表");
        var more = new Button { Content = "加载更多", Visibility = Visibility.Collapsed };
        more.Click += async (_, _) => await LoadAsync(append: true);
        uid.KeyDown += async (_, args) =>
        {
            if (args.Key == VirtualKey.Enter)
            {
                args.Handled = true;
                await LoadAsync();
            }
        };
        var kind = Ui.Pick("列表", Enum.GetValues<LibrarySection>(), section, value => value switch
        {
            LibrarySection.Favorites => "收藏夹", LibrarySection.Follows => "追番 / 追剧", LibrarySection.Later => "稍后再看",
            LibrarySection.History => "观看历史", _ => "UP 主投稿"
        }, async value => { section = value; RenderOptions(); await LoadAsync(); }, header: false);
        var toolbar = Ui.Grid([Ui.Auto], Ui.Auto, Ui.Star, Ui.Auto);
        toolbar.ColumnSpacing = 8;
        Ui.Put(toolbar, kind);
        Ui.Put(toolbar, options, column: 1);
        Ui.Put(toolbar, Ui.Button("刷新", async () => await LoadAsync(refreshFolders: true), icon: Symbol.Refresh), column: 2);
        var grid = Ui.Grid([Ui.Auto, Ui.Auto, Ui.Star, Ui.Auto]);
        grid.RowSpacing = 8;
        Ui.Put(grid, toolbar);
        Ui.Put(grid, message, 1);
        Ui.Put(grid, Ui.Card(list, 8), 2);
        Ui.Put(grid, more, 3);
        grid.Loaded += async (_, _) =>
        {
            if (!initialized)
                await LoadAsync();
        };
        grid.Unloaded += (_, _) => request?.Cancel();
        reloadAccount = () =>
        {
            folders = [];
            folder = null;
            initialized = false;
            if (current == Page.Account)
                _ = LoadAsync();
        };
        RenderOptions();
        return grid;

        void BindEntry(ListViewBase sender, ContainerContentChangingEventArgs args)
        {
            if (args.InRecycleQueue)
                return;
            if (args.ItemContainer.ContentTemplateRoot is not ContentControl host)
            {
                if (args.Phase == 0)
                    args.RegisterUpdateCallback(1, BindEntry);
                return;
            }
            if (args.Item is not string input || !entriesByInput.TryGetValue(input, out var entry))
                return;
            var title = Ui.Text(entry.Title, 14, bold: true);
            title.MaxLines = 2;
            title.TextTrimming = TextTrimming.CharacterEllipsis;
            var row = Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
            row.Margin = new(0, 4, 0, 4);
            Ui.Put(row, title);
            Ui.Put(row, Ui.Row(8,
                Ui.Button("详情", async () => await OpenEntryAsync(entry, false)),
                Ui.Button("下载", async () => await OpenEntryAsync(entry, true))), column: 1);
            host.Content = row;
        }

        void RenderOptions()
        {
            options.Children.Clear();
            if (section == LibrarySection.Favorites && folders.Count > 0)
            {
                var chooser = Ui.Pick("收藏夹", folders, folders.FirstOrDefault(entry => entry.Id == folder) ?? folders[0],
                    entry => entry.Title, async value => { folder = value.Id; await LoadAsync(); }, header: false);
                chooser.MaxWidth = 200;
                options.Children.Add(chooser);
            }
            else if (section == LibrarySection.Follows)
                options.Children.Add(Ui.Pick("类型", new[] { 1, 2 }, follow, value => value == 1 ? "追番" : "追剧",
                    async value => { follow = value; await LoadAsync(); }, header: false));
            else if (section == LibrarySection.Space)
                options.Children.Add(uid);
        }

        async Task LoadAsync(bool append = false, bool refreshFolders = false)
        {
            if (closing)
                return;
            request?.Cancel();
            using var pending = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
            request = pending;
            var ct = pending.Token;
            var chosen = section;
            if (!append)
            {
                accountItems.Clear();
                entriesByInput.Clear();
                next = null;
            }
            more.Visibility = Visibility.Collapsed;
            message.Text = "正在加载…";
            try
            {
                if (chosen != LibrarySection.Space && !client.IsLoggedIn)
                {
                    message.Text = "请先扫码登录 B 站。";
                    return;
                }
                if (chosen == LibrarySection.Space && (!long.TryParse(uid.Text.Trim(), out long userId) || userId < 1))
                {
                    message.Text = "请输入 UP 主 UID。";
                    return;
                }
                if (chosen == LibrarySection.Favorites && (folders.Count == 0 || refreshFolders))
                {
                    var loaded = await client.FavoriteFoldersAsync(ct);
                    ct.ThrowIfCancellationRequested();
                    folders = loaded;
                    if (!folders.Any(entry => entry.Id == folder))
                        folder = folders.FirstOrDefault()?.Id;
                    RenderOptions();
                    if (folder is null)
                    {
                        message.Text = "没有收藏夹。";
                        return;
                    }
                }
                long? id = chosen == LibrarySection.Space ? long.Parse(uid.Text.Trim()) : folder;
                var page = await client.LibraryAsync(chosen, id, follow, append ? next : null, ct);
                ct.ThrowIfCancellationRequested();
                foreach (var entry in page.Entries)
                {
                    if (entriesByInput.TryAdd(entry.Input, entry))
                        accountItems.Add(entry.Input);
                }
                message.Text = list.Items.Count == 0 ? "没有可显示的内容。" : "";
                next = page.Next;
                more.Visibility = next is not null ? Visibility.Visible : Visibility.Collapsed;
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { }
            catch (Exception error) { if (!ct.IsCancellationRequested) message.Text = error.Message; }
            finally
            {
                if (ReferenceEquals(request, pending))
                {
                    request = null;
                    initialized = !ct.IsCancellationRequested;
                }
            }
        }
    }

    private async Task OpenEntryAsync(LibraryEntry entry, bool downloadAll)
    {
        if (searchBusy || streamBusy)
        {
            Notice("请等当前解析完成。");
            return;
        }
        ShowPage(Page.Download);
        input!.Text = entry.Input;
        await SearchAsync(downloadAll);
    }

    private FrameworkElement BuildToolbox()
    {
        var id = InputField("编号或视频链接", "");
        var converted = Ui.Text();
        converted.IsTextSelectionEnabled = true;
        void ConvertId()
        {
            try { converted.Text = Toolbox.ConvertId(id.Text); }
            catch (ArgumentException error) { converted.Text = error.Message; }
        }
        id.KeyDown += (_, args) => { if (args.Key == VirtualKey.Enter) { args.Handled = true; ConvertId(); } };
        var hash = InputField("弹幕发送者哈希", "");
        var senders = Ui.Text();
        senders.IsTextSelectionEnabled = true;
        var lookup = new Button { Content = "查找匹配 UID" };
        lookup.Click += async (_, _) =>
        {
            lookup.IsEnabled = false;
            string inputHash = hash.Text;
            var ct = lifetime.Token;
            senders.Text = "正在查找…";
            try
            {
                var candidates = await Task.Run(() => Toolbox.FindSenders(inputHash, ct), ct);
                senders.Text = candidates.Count == 0 ? "未找到匹配 UID。" : "候选 UID（哈希可能碰撞） · " + string.Join("、", candidates);
            }
            catch (Exception error) when (!closing) { senders.Text = error.Message; }
            finally { lookup.IsEnabled = true; }
        };

        var body = Ui.Column(12,
            Ui.FormSection("AV / BV 互转", id, Ui.Button("转换", ConvertId), converted),
            Ui.FormSection("弹幕发送者", hash, lookup, senders),
            BuildLocalMediaTools());
        body.Margin = new(0, 0, 8, 4);
        return Ui.Scroll(body);
    }

    private FrameworkElement BuildLocalMediaTools()
    {
        string? path = null, result = null, externalAudio = null;
        string[] externalSubtitles = [];
        var action = ToolAction.Audio;
        var container = MediaContainer.Mkv;
        var subtitleFormat = TextExportFormat.Srt;
        LocalMediaTracks tracks = new([], []);
        int? audioIndex = null, subtitleIndex = null;
        var keptSubtitles = new HashSet<int>();
        CancellationTokenSource? processing = null, probing = null;
        var pathLabel = Ui.Text("请选择本地媒体文件", secondary: true);
        pathLabel.TextWrapping = TextWrapping.NoWrap;
        pathLabel.TextTrimming = TextTrimming.CharacterEllipsis;
        var choose = new Button { Content = "选择文件…" };
        var chooseRow = Ui.Grid([Ui.Auto], Ui.Auto, Ui.Star);
        chooseRow.ColumnSpacing = 10;
        Ui.Put(chooseRow, choose);
        Ui.Put(chooseRow, pathLabel, column: 1);

        var x = Ui.Number("X", 0, 0, 8192, EndEditing);
        var y = Ui.Number("Y", 0, 0, 8192, EndEditing);
        var width = Ui.Number("宽", 120, 2, 8192, EndEditing);
        var height = Ui.Number("高", 60, 2, 8192, EndEditing);
        var coordinates = Ui.Row(8, x, y, width, height);
        var audioLabel = Ui.Text(secondary: true);
        var subtitlesLabel = Ui.Text(secondary: true);
        var sourceAudio = new ContentControl();
        var sourceSubtitles = Ui.Column(4);
        var extractStreams = new ContentControl();
        var probeStatus = Ui.Text(secondary: true);
        probeStatus.IsTextSelectionEnabled = true;
        var toolStatus = Ui.Text(secondary: true);
        toolStatus.IsTextSelectionEnabled = true;
        var reveal = Ui.Button("在资源管理器中显示", () => { if (result is not null) OpenPath(result, locate: true); });
        reveal.Visibility = Visibility.Collapsed;
        var start = new Button { Content = "开始处理" };
        var cancel = Ui.Button("取消", () => processing?.Cancel());
        cancel.Visibility = Visibility.Collapsed;
        var removeAudio = new Button { Content = "使用源音轨" };
        var removeSubtitles = new Button { Content = "移除字幕文件" };
        var mixControls = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var extractControls = new ContentControl();

        var containerPicker = Ui.Pick("输出封装格式", Enum.GetValues<MediaContainer>(), container, ContainerLabel, value =>
        {
            container = value;
            RenderTracks();
        });
        var chooseAudio = Ui.Button("选择外部音轨…", async () =>
        {
            try
            {
                string[] paths = await PickToolFilesAsync([".m4a", ".aac", ".flac", ".mp3", ".wav", ".opus", ".ogg", ".m4s", ".mp4", ".mkv"]);
                if (paths.Length > 0)
                {
                    externalAudio = paths[0];
                    RenderTracks();
                }
            }
            catch (Exception error) { toolStatus.Text = error.Message; }
        });
        removeAudio.Click += (_, _) => { externalAudio = null; RenderTracks(); };
        var chooseSubtitles = Ui.Button("选择字幕文件…", async () =>
        {
            try
            {
                string[] paths = await PickToolFilesAsync(container == MediaContainer.Mp4 ? [".srt"] : [".ass", ".srt"], multiple: true);
                if (paths.Length > 0)
                {
                    externalSubtitles = paths;
                    RenderTracks();
                }
            }
            catch (Exception error) { toolStatus.Text = error.Message; }
        });
        removeSubtitles.Click += (_, _) => { externalSubtitles = []; RenderTracks(); };
        mixControls.Content = Ui.Column(8, containerPicker, sourceAudio, Ui.Row(8, chooseAudio, removeAudio), audioLabel,
            sourceSubtitles, Ui.Row(8, chooseSubtitles, removeSubtitles), subtitlesLabel);
        extractControls.Content = Ui.Column(8, extractStreams,
            Ui.Pick("导出格式", new[] { TextExportFormat.Ass, TextExportFormat.Srt }, subtitleFormat, TextFormatLabel,
                value => subtitleFormat = value));
        var actionPicker = Ui.Pick("操作", Enum.GetValues<ToolAction>(), action, MediaProcessor.ToolLabel, async value =>
        {
            action = value;
            await ProbeAsync();
        });
        choose.Click += async (_, _) =>
        {
            try
            {
                string[] files = await PickToolFilesAsync(["*"]);
                if (files.Length == 0)
                    return;
                path = files[0];
                pathLabel.Text = Path.GetFileName(path);
                ToolTipService.SetToolTip(pathLabel, path);
                await ProbeAsync();
            }
            catch (Exception error) { toolStatus.Text = error.Message; }
        };
        start.Click += async (_, _) =>
        {
            if (path is null || processing is not null || closing)
                return;
            using var operation = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
            processing = operation;
            start.IsEnabled = choose.IsEnabled = actionPicker.IsEnabled = false;
            foreach (var field in new[] { x, y, width, height }) field.IsEnabled = false;
            mixControls.IsEnabled = extractControls.IsEnabled = false;
            cancel.Visibility = Visibility.Visible;
            reveal.Visibility = Visibility.Collapsed;
            toolStatus.Text = "正在处理…";
            try
            {
                var mix = new MediaMixOptions(container, externalAudio, audioIndex, externalSubtitles,
                    tracks.Subtitles.Where(track => keptSubtitles.Contains(track.Index) && track.CanMux(container)).ToArray());
                var subtitle = subtitleIndex is { } index ? new SubtitleExtraction(index, subtitleFormat) : null;
                result = await MediaProcessor.ExportAsync(path, action,
                    new((int)x.Value, (int)y.Value, (int)width.Value, (int)height.Value), TransferPath,
                    operation.Token, preferences.FfmpegPath, mix, subtitle);
                toolStatus.Text = "已保存 " + Path.GetFileName(result);
                reveal.Visibility = Visibility.Visible;
            }
            catch (OperationCanceledException) { toolStatus.Text = "已取消。"; }
            catch (Exception error) { toolStatus.Text = error.Message; }
            finally
            {
                processing = null;
                choose.IsEnabled = actionPicker.IsEnabled = true;
                foreach (var field in new[] { x, y, width, height }) field.IsEnabled = true;
                mixControls.IsEnabled = extractControls.IsEnabled = true;
                cancel.Visibility = Visibility.Collapsed;
                UpdateControls();
            }
        };
        UpdateControls();
        return Ui.FormSection("本地音视频", actionPicker, chooseRow, coordinates, mixControls, extractControls,
            probeStatus, Ui.Row(8, start, cancel), toolStatus, reveal);

        void UpdateControls()
        {
            coordinates.Visibility = action == ToolAction.Delogo ? Visibility.Visible : Visibility.Collapsed;
            mixControls.Visibility = action == ToolAction.Mux ? Visibility.Visible : Visibility.Collapsed;
            extractControls.Visibility = action == ToolAction.Subtitle ? Visibility.Visible : Visibility.Collapsed;
            probeStatus.Visibility = probeStatus.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            start.IsEnabled = path is not null && probing is null && processing is null &&
                (action != ToolAction.Subtitle || subtitleIndex is not null);
        }

        void RenderTracks()
        {
            audioLabel.Text = externalAudio is null ? "" : Path.GetFileName(externalAudio);
            subtitlesLabel.Text = string.Join("、", externalSubtitles.Select(Path.GetFileName));
            audioLabel.Visibility = externalAudio is null ? Visibility.Collapsed : Visibility.Visible;
            subtitlesLabel.Visibility = externalSubtitles.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            removeAudio.IsEnabled = externalAudio is not null;
            removeSubtitles.IsEnabled = externalSubtitles.Length > 0;
            sourceAudio.Content = Ui.Pick("源音轨", new[] { -1 }.Concat(tracks.Audio.Select(track => track.Index)),
                audioIndex ?? -1, index => index == -1 ? "保留全部源音轨" : tracks.Audio.First(track => track.Index == index).Label,
                index => audioIndex = index == -1 ? null : index);
            sourceAudio.Visibility = externalAudio is null ? Visibility.Visible : Visibility.Collapsed;
            sourceSubtitles.Children.Clear();
            foreach (var track in tracks.Subtitles)
            {
                var check = Ui.Check("保留字幕 " + track.Label, keptSubtitles.Contains(track.Index) && track.CanMux(container),
                    value => { if (value) keptSubtitles.Add(track.Index); else keptSubtitles.Remove(track.Index); });
                check.IsEnabled = track.CanMux(container);
                sourceSubtitles.Children.Add(check);
            }
            var text = tracks.Subtitles.Where(track => track.IsText).ToArray();
            extractStreams.Content = text.Length == 0 ? null : Ui.Pick("字幕轨", text.Select(track => track.Index),
                subtitleIndex ?? text[0].Index, index => text.First(track => track.Index == index).Label,
                index => { subtitleIndex = index; UpdateControls(); });
            UpdateControls();
        }

        async Task ProbeAsync()
        {
            probing?.Cancel();
            probing = null;
            tracks = new([], []);
            keptSubtitles.Clear();
            audioIndex = subtitleIndex = null;
            probeStatus.Text = "";
            if (path is null || action is not (ToolAction.Mux or ToolAction.Subtitle))
            {
                RenderTracks();
                return;
            }

            using var operation = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
            probing = operation;
            probeStatus.Text = "正在读取媒体轨…";
            RenderTracks();
            try
            {
                var found = await MediaProcessor.ProbeTracksAsync(path, preferences.FfmpegPath, operation.Token);
                if (probing != operation)
                    return;
                tracks = found;
                subtitleIndex = tracks.Subtitles.FirstOrDefault(track => track.IsText)?.Index;
                probeStatus.Text = action == ToolAction.Subtitle && subtitleIndex is null ? "源文件没有可提取的文本字幕轨。" : "";
            }
            catch (OperationCanceledException) when (operation.IsCancellationRequested) { }
            catch (Exception error) { if (probing == operation) probeStatus.Text = error.Message; }
            finally
            {
                if (probing == operation)
                {
                    probing = null;
                    RenderTracks();
                }
            }
        }
    }

    private async Task<string[]> PickToolFilesAsync(string[] extensions, bool multiple = false)
    {
        var picker = new FileOpenPicker { SuggestedStartLocation = PickerLocationId.VideosLibrary };
        foreach (string extension in extensions)
            picker.FileTypeFilter.Add(extension);
        InitializeWithWindow.Initialize(picker, hwnd);
        if (multiple)
            return (await picker.PickMultipleFilesAsync()).Select(file => file.Path).ToArray();
        return await picker.PickSingleFileAsync() is { } selected ? [selected.Path] : [];
    }
}
