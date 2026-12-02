using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.CompilerServices;
using System.Threading.Tasks;
using DownKyi.Windows.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage.Pickers;
using Windows.Storage.Streams;
using WinRT.Interop;
using DispatcherQueueTimer = Microsoft.UI.Dispatching.DispatcherQueueTimer;

namespace DownKyi.Windows;

public sealed partial class MainWindow
{
    private sealed record PartRow(string Key, MediaPart Part);
    private sealed record PartControls(CheckBox Selection, TextBlock Duration, ContentControl Tracks, Border Separator)
    {
        public PartRow? Row { get; set; }
        public Playback? Playback { get; set; }
        public string? Error { get; set; }
        public bool Binding { get; set; }
    }
    private readonly HashSet<long> selected = new();
    private readonly Dictionary<long, Playback> playbacks = new();
    private readonly Dictionary<long, PlaybackSelection> selections = new();
    private readonly Dictionary<long, string> streamErrors = new();
    private TextBox? input;
    private Button? parseLink;
    private Button? parseParts;
    private Button? toggleVisible;
    private Button? startDownload;
    private Button? viewQueue;
    private TextBlock? folderLabel;
    private TextBlock? downloadStatus;
    private ContentControl? downloadBody;
    private ListView? partList;
    private TextBlock? partsEmpty;
    private string[] visiblePartKeys = [];
    private PartRow[] partRows = [];
    private Dictionary<string, PartRow> partsByKey = new();
    private readonly ConditionalWeakTable<ContentControl, PartControls> partControls = new();
    private readonly HashSet<PartControls> pendingPartTracks = new(ReferenceEqualityComparer.Instance);
    private DispatcherQueueTimer? partTrackTimer;
    private TextBox? filter;
    private ComboBox? quickQuality;
    private ComboBox? quickCodec;
    private ComboBox? quickAudio;
    private StackPanel? quickChoices;
    private MediaItem? media;
    private bool searchBusy;
    private bool streamBusy;
    private string? searchError;
    private bool choosingFolder;

    private FrameworkElement BuildDownload()
    {
        input = InputField("B 站链接或编号", "", placeholder: "粘贴 B 站链接，或输入 BV、av、ss、ep、md 号");
        input.Header = null;
        input.TextChanged += (_, _) => RefreshParseButton();
        parseLink = Ui.Button("解析", async () => await SearchAsync(), accent: true);
        var search = Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
        search.ColumnSpacing = 8;
        Ui.Put(search, input);
        Ui.Put(search, parseLink, column: 1);

        downloadBody = new() { HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
        folderLabel = Ui.Text(DirectoryPath, 13, secondary: true);
        folderLabel.TextTrimming = TextTrimming.CharacterEllipsis;
        folderLabel.TextWrapping = TextWrapping.NoWrap;
        folderLabel.VerticalAlignment = VerticalAlignment.Center;
        var location = Ui.Grid([Ui.Auto], Ui.Auto, Ui.Star);
        location.ColumnSpacing = 8;
        Ui.Put(location, Ui.Button("下载目录…", async () => await BrowseDirectoryAsync(save: true)));
        Ui.Put(location, folderLabel, column: 1);
        quickChoices = Ui.Row(10);
        BuildQuickChoices();

        downloadStatus = Ui.Text(secondary: true);
        downloadStatus.IsTextSelectionEnabled = true;
        downloadStatus.MaxLines = 2;
        downloadStatus.TextTrimming = TextTrimming.CharacterEllipsis;
        downloadStatus.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetLiveSetting(downloadStatus, AutomationLiveSetting.Polite);
        startDownload = Ui.Button("下载所选（0）", async () => await EnqueueAsync(offerRedownload: true), accent: true);
        viewQueue = Ui.Button("查看下载任务", () => ShowPage(Page.Queue));
        var last = Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
        last.ColumnSpacing = 8;
        Ui.Put(last, downloadStatus);
        Ui.Put(last, Ui.Row(8, viewQueue, startDownload), column: 1);
        var footer = Ui.Column(8, location, quickChoices, last);
        var grid = Ui.Grid([Ui.Auto, Ui.Star, Ui.Auto, Ui.Auto]);
        grid.RowSpacing = 13;
        grid.Margin = new(16, 16, 16, 16);
        Ui.Put(grid, search);
        Ui.Put(grid, downloadBody, 1);
        Ui.Put(grid, Ui.Separator(), 2);
        Ui.Put(grid, footer, 3);
        RenderDownloadBody();
        RefreshDownloadFooter();
        return grid;
    }

    private void BuildQuickChoices()
    {
        quickChoices!.Children.Clear();
        var choice = preferences.Choice;
        quickQuality = Ui.Pick("默认画质", MediaLabels.QualityOrder, choice.Quality, MediaLabels.Quality,
            value => ChangePreferences(current => current with { Choice = current.Choice with { Quality = value } }), header: false);
        quickCodec = Ui.Pick("优先编码", new[] { 7, 12, 13 }, choice.Codec, value => MediaLabels.Codec(value),
            value => ChangePreferences(current => current with { Choice = current.Choice with { Codec = value } }), header: false);
        quickAudio = Ui.Pick("默认音质", MediaLabels.AudioOrder, choice.Audio, MediaLabels.Audio,
            value => ChangePreferences(current => current with { Choice = current.Choice with { Audio = value } }), header: false);
        quickChoices.Children.Add(QuickChoice("默认画质", quickQuality));
        quickChoices.Children.Add(QuickChoice("优先编码", quickCodec));
        quickChoices.Children.Add(QuickChoice("默认音质", quickAudio));
    }

    private static StackPanel QuickChoice(string title, ComboBox picker)
    {
        var label = Ui.Text(title, 13);
        label.VerticalAlignment = picker.VerticalAlignment = VerticalAlignment.Center;
        picker.MinWidth = 76;
        return Ui.Row(6, label, picker);
    }

    private async Task SearchAsync(bool downloadAll = false)
    {
        if (input is null || searchBusy || streamBusy || closing || !BiliInput.TryParse(input.Text, out _))
            return;
        searchBusy = true;
        string value = input.Text;
        var options = preferences;
        media = null;
        selected.Clear();
        playbacks.Clear();
        selections.Clear();
        streamErrors.Clear();
        searchError = null;
        downloadStatus!.Text = "";
        RenderDownloadBody();
        RefreshDownloadFooter();
        try
        {
            media = await client.SearchAsync(value, lifetime.Token);
            long[] ids = (downloadAll || options.ParseScope == ParseScope.All ? media.Parts :
                options.ParseScope == ParseScope.Section
                    ? media.Parts.Where(part => part.Section == media.Parts.First(initial => initial.Id == media.InitialPart).Section)
                    : media.Parts.Where(part => part.Id == media.InitialPart)).Select(part => part.Id).ToArray();
            selected.UnionWith(ids);
        }
        catch (OperationCanceledException) when (closing) { return; }
        catch (Exception error) { searchError = error.Message; }
        finally
        {
            searchBusy = false;
            if (!closing)
            {
                RenderDownloadBody();
                RefreshDownloadFooter();
            }
        }
        if (media is null || closing)
            return;
        if (options.AutoParseStreams && options.Content != MediaContent.Attachments)
            await ParsePartsAsync();
        if (downloadAll || options.AutoDownload)
            await EnqueueAsync();
    }

    private void RenderDownloadBody()
    {
        partList = null;
        partsEmpty = null;
        visiblePartKeys = [];
        partRows = [];
        partsByKey = new();
        partControls.Clear();
        pendingPartTracks.Clear();
        partTrackTimer?.Stop();
        filter = null;
        parseParts = null;
        toggleVisible = null;
        if (searchBusy)
        {
            var progress = new ProgressRing { IsActive = true, Width = 32, Height = 32, HorizontalAlignment = HorizontalAlignment.Center };
            var label = Ui.Text("正在解析链接…", secondary: true);
            label.HorizontalAlignment = HorizontalAlignment.Center;
            var loading = Ui.Column(10, progress, label);
            loading.HorizontalAlignment = HorizontalAlignment.Center;
            loading.VerticalAlignment = VerticalAlignment.Center;
            downloadBody!.Content = loading;
            return;
        }
        if (media is not { } item)
        {
            downloadBody!.Content = Ui.Empty(searchError is null ? Symbol.Link : Symbol.ReportHacked,
                searchError ?? "粘贴视频、番剧或课程链接开始下载");
            return;
        }

        var detail = Ui.Grid([Ui.Auto], Ui.Auto, Ui.Star, Ui.Auto);
        detail.ColumnSpacing = 12;
        if (item.Cover is { } cover)
        {
            var image = new Image { Width = 104, Height = 64, Stretch = Stretch.UniformToFill };
            AutomationProperties.SetName(image, "作品封面");
            var imageMenu = new MenuFlyout();
            imageMenu.Items.Add(MenuItem("复制封面链接", Symbol.Copy, () =>
            {
                var data = new DataPackage();
                data.SetText(cover.AbsoluteUri);
                Clipboard.SetContent(data);
            }));
            imageMenu.Items.Add(MenuItem("复制封面图片", Symbol.Copy, async () => await CopyCoverAsync(cover)));
            var coverFrame = new Border { Child = image, CornerRadius = new(6), ContextFlyout = imageMenu };
            Ui.Put(detail, coverFrame);
            _ = LoadArtworkAsync(cover, bitmap => image.Source = bitmap);
        }
        var title = Ui.Text(item.Title, 19, bold: true);
        title.MaxLines = 2;
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        title.IsTextSelectionEnabled = true;
        var info = Ui.Column(3, title);
        var metadata = new[] { item.Category, item.Published?.ToLocalTime().ToString("g") };
        string description = string.Join(" · ", metadata.Where(value => !string.IsNullOrWhiteSpace(value)));
        if (description.Length > 0)
            info.Children.Add(Ui.Text(description, 12, secondary: true));
        info.VerticalAlignment = VerticalAlignment.Center;
        Ui.Put(detail, info, column: 1);
        if (item.Uploader is { Length: > 0 } author)
        {
            var authorLabel = Ui.Text(author, 13);
            authorLabel.MaxLines = 1;
            authorLabel.TextTrimming = TextTrimming.CharacterEllipsis;
            authorLabel.MaxWidth = 122;
            authorLabel.VerticalAlignment = VerticalAlignment.Center;
            var authorRow = Ui.Row(6);
            authorRow.VerticalAlignment = VerticalAlignment.Center;
            if (item.Avatar is { } avatar)
            {
                var portrait = new Ellipse { Width = 26, Height = 26 };
                authorRow.Children.Add(portrait);
                _ = LoadArtworkAsync(avatar, bitmap =>
                    portrait.Fill = new ImageBrush { ImageSource = bitmap, Stretch = Stretch.UniformToFill });
            }
            if (item.UploaderId is > 0)
            {
                var link = Ui.Link(author, $"https://space.bilibili.com/{item.UploaderId}");
                link.Padding = new(0);
                link.Content = authorLabel;
                AutomationProperties.SetName(link, author);
                authorRow.Children.Add(link);
            }
            else
                authorRow.Children.Add(authorLabel);
            Ui.Put(detail, authorRow, column: 2);
        }

        var heading = Ui.Column(6, detail);
        if (item.Statistics is { Count: > 0 } stats)
            heading.Children.Add(Ui.Text(string.Join("    ", stats.Select(pair => $"{pair.Value:N0} {pair.Key}")), 12, secondary: true));
        if (!string.IsNullOrWhiteSpace(item.Summary))
        {
            var summary = Ui.Text(item.Summary, 13);
            summary.IsTextSelectionEnabled = true;
            var viewer = Ui.Scroll(summary);
            viewer.MaxHeight = 84;
            heading.Children.Add(new Expander { Header = "简介", Content = viewer, HorizontalAlignment = HorizontalAlignment.Stretch });
        }

        var controls = Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
        controls.ColumnSpacing = 8;
        filter = InputField("搜索分集名称", "", placeholder: "搜索分集名称");
        filter.Header = null;
        filter.MaxWidth = 230;
        filter.Width = 230;
        filter.HorizontalAlignment = HorizontalAlignment.Left;
        filter.Visibility = item.Parts.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        filter.TextChanged += (_, _) => UpdatePartItems();
        Ui.Put(controls, filter);
        parseParts = Ui.Button("解析所选分集", async () => await ParsePartsAsync());
        toggleVisible = Ui.Button("全选", () =>
        {
            var ids = VisibleParts().Select(part => part.Id).ToArray();
            if (ids.All(selected.Contains))
                selected.ExceptWith(ids);
            else selected.UnionWith(ids);
            RenderParts();
        });
        Ui.Put(controls, Ui.Row(8, parseParts, toggleVisible), column: 1);
        partList = new ListView
        {
            SelectionMode = ListViewSelectionMode.None, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            ItemTemplate = Ui.ListRowTemplate()
        };
        partList.ContainerContentChanging += PartContainerChanged;
        AutomationProperties.SetName(partList, "分集列表");
        partRows = item.Parts.Select((part, index) => new PartRow(index.ToString(), part)).ToArray();
        partsByKey = partRows.ToDictionary(row => row.Key);
        partsEmpty = Ui.Text("没有匹配的分集", secondary: true);
        partsEmpty.IsHitTestVisible = false;
        partsEmpty.Margin = new(10, 5, 0, 0);
        var listArea = new Grid();
        listArea.Children.Add(partList);
        listArea.Children.Add(partsEmpty);
        var grid = Ui.Grid([Ui.Auto, Ui.Auto, Ui.Star]);
        grid.RowSpacing = 9;
        Ui.Put(grid, heading);
        Ui.Put(grid, controls, 1);
        Ui.Put(grid, listArea, 2);
        downloadBody!.Content = grid;
        UpdatePartItems();
    }

    private IEnumerable<MediaPart> VisibleParts()
    {
        string value = filter?.Text.Trim() ?? "";
        return (media?.Parts ?? []).Where(part => MatchesPart(part, value));
    }

    private static bool MatchesPart(MediaPart part, string value) => value.Length == 0 ||
        part.Title.Contains(value, StringComparison.CurrentCultureIgnoreCase) || $"P{part.Number}".Equals(value, StringComparison.OrdinalIgnoreCase);

    private void RenderParts()
    {
        if (partList is null)
            return;
        UpdatePartItems();
        foreach (var (_, controls) in partControls)
        {
            if (controls.Row is { } part)
                BindPart(controls, part);
        }
    }

    private void UpdatePartItems()
    {
        if (partList is null)
            return;
        string value = filter?.Text.Trim() ?? "";
        var keys = partRows.Where(row => MatchesPart(row.Part, value)).Select(row => row.Key).ToArray();
        if (!keys.SequenceEqual(visiblePartKeys))
        {
            visiblePartKeys = keys;
            partList.ItemsSource = keys;
        }
        partsEmpty!.Visibility = keys.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        RefreshDownloadFooter();
    }

    private void PartContainerChanged(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (sender != partList)
            return;
        if (args.ItemContainer.ContentTemplateRoot is not ContentControl host)
        {
            if (!args.InRecycleQueue && args.Phase == 0)
                args.RegisterUpdateCallback(1, PartContainerChanged);
            return;
        }
        if (args.InRecycleQueue)
        {
            if (partControls.TryGetValue(host, out var recycled))
            {
                pendingPartTracks.Remove(recycled);
                recycled.Row = null;
            }
            return;
        }
        if (args.Item is not string key || !partsByKey.TryGetValue(key, out var part))
            return;
        args.ItemContainer.Padding = new(0);
        args.ItemContainer.MinHeight = 30;
        BindPart(partControls.GetValue(host, CreatePartControls), part);
    }

    private PartControls CreatePartControls(ContentControl host)
    {
        PartControls? controls = null;
        var check = Ui.Check("", false, value =>
        {
            if (controls is not { Binding: false, Row.Part.Id: { } id })
                return;
            if (value) selected.Add(id);
            else selected.Remove(id);
            RefreshDownloadFooter();
        });
        var duration = Ui.Text(size: 12, secondary: true);
        duration.VerticalAlignment = VerticalAlignment.Center;
        var row = Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
        Ui.Put(row, check);
        Ui.Put(row, duration, column: 1);
        var tracks = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var divider = Ui.Separator();
        host.Content = Ui.Column(4, row, tracks, divider);
        return controls = new(check, duration, tracks, divider);
    }

    private void BindPart(PartControls controls, PartRow data)
    {
        var part = data.Part;
        bool newRow = controls.Row != data;
        controls.Row = data;
        if (newRow)
        {
            string title = $"P{part.Number}  {part.Title}";
            controls.Selection.Content = title;
            AutomationProperties.SetName(controls.Selection, title);
            controls.Duration.Visibility = part.Duration is > 0 ? Visibility.Visible : Visibility.Collapsed;
            if (part.Duration is > 0)
                controls.Duration.Text = TimeSpan.FromSeconds(part.Duration.Value).ToString(part.Duration >= 3600 ? @"h\:mm\:ss" : @"m\:ss");
        }
        controls.Binding = true;
        controls.Selection.IsChecked = selected.Contains(part.Id);
        controls.Binding = false;
        controls.Separator.Visibility = data.Key != visiblePartKeys.LastOrDefault() ? Visibility.Visible : Visibility.Collapsed;

        var playback = playbacks.GetValueOrDefault(part.Id);
        var error = streamErrors.GetValueOrDefault(part.Id);
        if (!newRow && ReferenceEquals(controls.Playback, playback) && controls.Error == error)
            return;
        controls.Playback = playback;
        controls.Error = error;
        controls.Tracks.Content = error is not null ? Ui.Text(error, 12, secondary: true) : null;
        controls.Tracks.Visibility = playback is not null || error is not null ? Visibility.Visible : Visibility.Collapsed;
        controls.Tracks.MinHeight = playback is { IsProgressive: false } ? 36 : 0;
        if (playback is null)
        {
            pendingPartTracks.Remove(controls);
            return;
        }
        pendingPartTracks.Add(controls);
        if (partTrackTimer is null)
        {
            partTrackTimer = DispatcherQueue.CreateTimer();
            partTrackTimer.Interval = TimeSpan.FromMilliseconds(16);
            partTrackTimer.Tick += (_, _) => RenderNextPartTracks();
        }
        if (!partTrackTimer.IsRunning)
            partTrackTimer.Start();
    }

    private void RenderNextPartTracks()
    {
        if (closing)
            pendingPartTracks.Clear();
        if (pendingPartTracks.FirstOrDefault() is { } controls)
        {
            pendingPartTracks.Remove(controls);
            if (controls is { Row.Part.Id: { } id, Playback: { } playback })
                controls.Tracks.Content = BuildTrackOptions(id, playback);
        }
        if (pendingPartTracks.Count == 0)
            partTrackTimer!.Stop();
    }

    private FrameworkElement BuildTrackOptions(long id, Playback playback)
    {
        var choice = selections[id];
        if (playback.IsProgressive)
            return Ui.Text("可用画质 · " + (choice.Quality > 0 ? MediaLabels.Quality(choice.Quality) : "接口未标明"), 12, secondary: true);
        var row = Ui.Row(8);
        row.Margin = new(28, 0, 0, 4);
        var qualities = playback.Video.Select(track => track.Quality).Distinct().OrderDescending();
        var quality = Ui.Pick("画质", qualities, choice.Quality, MediaLabels.Quality, value =>
        {
            var old = selections[id];
            selections[id] = old with { Quality = value, Codec = Playback.PreferredCodec(playback.Codecs(value), old.Codec) };
            row.Children[^1] = CodecPicker();
        }, header: false);
        row.Children.Add(QuickChoice("画质", quality));
        if (playback.Audio.Count > 0)
        {
            row.Children.Add(QuickChoice("音质", Ui.Pick("音质", MediaLabels.AudioOrder.Where(value => playback.Audio.Any(track => track.Quality == value)),
                choice.Audio ?? 0, MediaLabels.Audio, value => selections[id] = selections[id] with { Audio = value }, header: false)));
        }
        else
            row.Children.Add(Ui.Text("无独立音轨", 12, secondary: true));
        row.Children.Add(CodecPicker());
        return row;

        FrameworkElement CodecPicker() => QuickChoice("编码",
            Ui.Pick("编码", playback.Codecs(selections[id].Quality), selections[id].Codec, MediaLabels.Codec,
                value => selections[id] = selections[id] with { Codec = value }, header: false));
    }

    private async Task ParsePartsAsync()
    {
        if (media is null || searchBusy || streamBusy || selected.Count == 0)
            return;
        var parts = media.Parts.Where(part => selected.Contains(part.Id)).ToArray();
        var options = preferences;
        streamBusy = true;
        RefreshDownloadFooter();
        int parsed = 0;
        try
        {
            foreach (var part in parts)
            {
                downloadStatus!.Text = $"正在解析播放流（{Array.IndexOf(parts, part) + 1}/{parts.Length}）";
                try
                {
                    var playback = await client.PlaybackAsync(part, 127, lifetime.Token, options.Network);
                    playbacks[part.Id] = playback;
                    selections[part.Id] = playback.Default(options.Choice);
                    streamErrors.Remove(part.Id);
                    parsed++;
                }
                catch (Exception error) when (!closing)
                {
                    playbacks.Remove(part.Id);
                    selections.Remove(part.Id);
                    streamErrors[part.Id] = error.Message;
                }
            }
            downloadStatus!.Text = $"已解析 {parsed}/{parts.Length} 个分集的播放流。";
        }
        catch (OperationCanceledException) when (closing) { }
        finally
        {
            streamBusy = false;
            if (!closing)
            {
                RenderParts();
                UpdateLoginButton();
            }
        }
    }

    private bool enqueueBusy;

    private async Task EnqueueAsync(bool offerRedownload = false)
    {
        if (media is not { } item || selected.Count == 0 || streamBusy || searchBusy || choosingFolder || enqueueBusy || closing)
            return;
        var options = preferences;
        var parts = item.Parts.Where(part => selected.Contains(part.Id)).ToArray();
        var streams = new Dictionary<long, PlaybackSelection>(selections);
        enqueueBusy = true;
        RefreshDownloadFooter();
        UpdateLoginButton();
        try
        {
            if (options.Content != MediaContent.Attachments)
            {
                try { _ = await Task.Run(() => MediaProcessor.CheckFfmpegAsync(options.FfmpegPath, lifetime.Token)); }
                catch (Exception error) when (!closing)
                {
                    if (!await ConfirmAsync("FFmpeg 不可用", error.Message +
                        "\n\n可以先下载原始音视频流，配置好 FFmpeg 后再重试混流。", "继续下载"))
                        return;
                }
            }
            if (closing)
                return;
            string? directory = options.KeepDirectory ? DirectoryPath : await BrowseDirectoryAsync(save: false);
            if (directory is null || closing)
                return;
            var result = await QueueFileWork(() => queue.Add(item, parts, streams, options, directory));
            if (closing)
                return;
            int added = result.Added;
            int existingTasks = result.ExistingTasks;
            int existingFiles = result.SavedDuplicates.Count;
            if (offerRedownload && existingFiles > 0 &&
                await ConfirmAsync("重新下载已有成品？", $"有 {existingFiles} 项已保存。重新下载会另存一份，保留原文件。", "重新下载") &&
                !closing)
            {
                var repeated = await QueueFileWork(() => queue.Add(item, result.SavedDuplicates, streams, options, directory, redownload: true));
                added += repeated.Added;
                existingTasks += repeated.ExistingTasks;
                existingFiles = repeated.SavedDuplicates.Count;
            }
            if (closing)
                return;
            var summary = new List<string> { $"已加入 {added} 项下载任务" };
            if (existingTasks > 0)
                summary.Add($"{existingTasks} 项已有任务，可在下载任务中查看");
            if (existingFiles > 0)
                summary.Add($"跳过 {existingFiles} 项已有成品");
            downloadStatus!.Text = string.Join("。", summary) + "。";
        }
        catch (Exception) when (closing) { }
        catch (Exception error)
        {
            downloadStatus!.Text = error.Message;
            Notice(error.Message);
        }
        finally
        {
            enqueueBusy = false;
            if (!closing)
            {
                RefreshDownloadFooter();
                UpdateLoginButton();
            }
        }
    }

    private async Task<string?> BrowseDirectoryAsync(bool save)
    {
        string? path = await PickDirectoryAsync(PickerLocationId.Downloads);
        if (path is not null && save)
            ChangePreferences(value => value with { Directory = path });
        return path;
    }

    private async Task<string?> PickDirectoryAsync(PickerLocationId startLocation)
    {
        if (choosingFolder)
            return null;
        choosingFolder = true;
        try
        {
            var picker = new FolderPicker { SuggestedStartLocation = startLocation };
            picker.FileTypeFilter.Add("*");
            InitializeWithWindow.Initialize(picker, hwnd);
            return (await picker.PickSingleFolderAsync())?.Path;
        }
        catch (Exception error) { Notice("无法选择下载目录 · " + error.Message); return null; }
        finally { choosingFolder = false; }
    }

    private void RefreshParseButton()
    {
        if (parseLink is { } button && input is { } field)
            button.IsEnabled = !searchBusy && !streamBusy && !closing && BiliInput.TryParse(field.Text, out _);
    }

    private void RefreshDownloadFooter()
    {
        if (startDownload is null)
            return;
        bool available = !searchBusy && !streamBusy;
        input!.IsEnabled = available;
        RefreshParseButton();
        if (partList is not null)
            partList.IsEnabled = !streamBusy;
        if (parseParts is not null)
            parseParts.IsEnabled = available && selected.Count > 0;
        if (toggleVisible is not null)
        {
            var visible = VisibleParts().ToArray();
            toggleVisible.Content = visible.Length > 0 && visible.All(part => selected.Contains(part.Id)) ? "取消全选" : "全选";
            toggleVisible.IsEnabled = available && visible.Length > 0;
        }
        string download = $"下载所选（{selected.Count}）";
        startDownload.Content = download;
        AutomationProperties.SetName(startDownload, download);
        startDownload.IsEnabled = available && !enqueueBusy && selected.Count > 0 &&
            (preferences.Content != MediaContent.Attachments || preferences.HasAttachments);
        bool useMedia = preferences.Content != MediaContent.Attachments;
        quickQuality!.IsEnabled = quickCodec!.IsEnabled = useMedia;
        quickAudio!.IsEnabled = useMedia && preferences.Content != MediaContent.Video;
        folderLabel!.Text = DirectoryPath;
        ToolTipService.SetToolTip(folderLabel, DirectoryPath);
        viewQueue!.Visibility = queueView.Snapshot.Rows.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private async Task LoadArtworkAsync(Uri address, Action<BitmapImage> assign)
    {
        try
        {
            var data = await client.FetchAsync(address, lifetime.Token);
            assign(await BitmapAsync(data.Content));
        }
        catch (Exception error) when (error is not OutOfMemoryException) { }
    }

    private async Task CopyCoverAsync(Uri cover)
    {
        try
        {
            var attachment = await client.CoverAsync(cover, preferences.Network, lifetime.Token);
            var stream = await MemoryStreamAsync(attachment.Content);
            var data = new DataPackage();
            data.SetBitmap(RandomAccessStreamReference.CreateFromStream(stream));
            Clipboard.SetContent(data);
            Clipboard.Flush();
        }
        catch (Exception error) { Notice("无法复制封面 · " + error.Message); }
    }

    private static async Task<BitmapImage> BitmapAsync(byte[] bytes)
    {
        using var stream = await MemoryStreamAsync(bytes);
        var image = new BitmapImage();
        await image.SetSourceAsync(stream);
        return image;
    }

    private static async Task<InMemoryRandomAccessStream> MemoryStreamAsync(byte[] bytes)
    {
        var stream = new InMemoryRandomAccessStream();
        using var writer = new DataWriter(stream);
        writer.WriteBytes(bytes);
        await writer.StoreAsync();
        writer.DetachStream();
        stream.Seek(0);
        return stream;
    }
}
