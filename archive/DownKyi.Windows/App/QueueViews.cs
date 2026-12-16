using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.IO;
using System.Linq;
using System.Runtime.CompilerServices;
using System.Threading;
using System.Threading.Tasks;
using DownKyi.Windows.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace DownKyi.Windows;

public sealed partial class MainWindow
{
    private sealed record RetryOptions(string WorkDirectory, bool HasMuxPlan);
    private sealed record QueueView(QueueSnapshot Snapshot, bool HasRunning, string? Error, Dictionary<Guid, RetryOptions> Retries);
    private sealed record JobControls(TextBlock Title, TextBlock Playback, TextBlock Status, Grid Metrics, TextBlock Size, TextBlock Speed, ProgressBar Progress,
        StackPanel Actions)
    {
        public DownloadRow? Row { get; set; }
        public RetryOptions? Retry { get; set; }
    }

    private sealed record HistoryControls(TextBlock Title, TextBlock Playback, TextBlock Details, Button Open, MenuFlyoutItem Reveal)
    {
        public SavedFile? File { get; set; }
        public CancellationTokenSource? Lookup { get; set; }
    }

    private QueueView queueView;
    private readonly ConditionalWeakTable<ContentControl, JobControls> jobControls = new();
    private Dictionary<string, DownloadRow> jobsByKey = new();
    private ObservableCollection<string> jobItems = [];
    private ListView? jobList;
    private FrameworkElement? queueEmpty;
    private FrameworkElement? queueCommands;
    private Button? allPause;
    private Button? allContinue;
    private Button? allCancel;
    private Button? clearEnded;
    private TextBlock? queueError;
    private ListView? historyList;
    private FrameworkElement? historyEmpty;
    private FrameworkElement? historyCommands;
    private Button? clearHistory;
    private ComboBox? historySortPicker;
    private IReadOnlyList<SavedFile> shownHistory = [];
    private HistorySort? shownHistorySort;
    private ObservableCollection<string> historyItems = [];
    private Dictionary<string, SavedFile> historyFiles = new();
    private readonly ConditionalWeakTable<ContentControl, HistoryControls> historyControls = new();
    private readonly SemaphoreSlim fileSizeLookups = new(4);
    private bool jobsNeedRefresh = true;
    private bool historyNeedsRefresh = true;

    private FrameworkElement BuildQueue()
    {
        allPause = Ui.Button("暂停全部", async () => await RunQueueCommandAsync(() => queue.Pause()));
        allContinue = Ui.Button("继续全部", async () => await RunQueueCommandAsync(() => queue.Resume()));
        allCancel = Ui.Button("取消全部", async () =>
        {
            if (await ConfirmAsync("取消全部任务？", "已保存的成品会保留。", "取消任务"))
                await RunQueueCommandAsync(() => queue.Cancel());
        });
        clearEnded = Ui.Button("清除已取消或无法重试的任务", async () => await RunQueueCommandAsync(queue.ClearFinished));
        var commands = Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
        Ui.Put(commands, Ui.Row(8, allPause, allContinue, allCancel));
        Ui.Put(commands, clearEnded, column: 1);
        queueCommands = commands;

        queueError = Ui.Text(secondary: true);
        queueError.IsTextSelectionEnabled = true;
        jobList = new ListView
        {
            SelectionMode = ListViewSelectionMode.None, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            ItemTemplate = Ui.ListRowTemplate()
        };
        jobList.ContainerContentChanging += JobContainerChanged;
        AutomationProperties.SetName(jobList, "下载任务列表");
        queueEmpty = Ui.Empty(Symbol.List, "加入下载的分集会显示在这里");
        var items = new Grid();
        items.Children.Add(jobList);
        items.Children.Add(queueEmpty);
        var grid = Ui.Grid([Ui.Auto, Ui.Auto, Ui.Star]);
        grid.RowSpacing = 8;
        Ui.Put(grid, queueError);
        Ui.Put(grid, commands, 1);
        Ui.Put(grid, items, 2);
        return grid;
    }

    private FrameworkElement BuildHistory()
    {
        historySortPicker = Ui.Pick("排序", Enum.GetValues<HistorySort>(), preferences.HistorySort, SortLabel,
            value => ChangePreferences(options => options with { HistorySort = value }), header: false);
        clearHistory = Ui.Button("清空记录…", async () =>
        {
            if (await ConfirmAsync("清空下载记录？", "已保存的文件会保留在原目录。", "清空记录"))
                await RunQueueCommandAsync(() => queue.RemoveHistory());
        });
        var commands = Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
        var sortLabel = Ui.Text("排序", 13);
        sortLabel.VerticalAlignment = VerticalAlignment.Center;
        Ui.Put(commands, Ui.Row(8, sortLabel, historySortPicker));
        Ui.Put(commands, clearHistory, column: 1);
        historyCommands = commands;
        historyList = new ListView { SelectionMode = ListViewSelectionMode.None, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        historyList.ItemTemplate = Ui.ListRowTemplate();
        historyList.ContainerContentChanging += HistoryContainerChanged;
        AutomationProperties.SetName(historyList, "下载记录列表");
        historyEmpty = Ui.Empty(Symbol.Clock, "已保存的文件会显示在这里");
        var rows = new Grid();
        rows.Children.Add(historyList);
        rows.Children.Add(historyEmpty);
        var grid = Ui.Grid([Ui.Auto, Ui.Star]);
        grid.RowSpacing = 10;
        Ui.Put(grid, commands);
        Ui.Put(grid, rows, 1);
        return grid;
    }

    private QueueView ReadQueueView()
    {
        var snapshot = queue.Snapshot();
        var retries = new Dictionary<Guid, RetryOptions>();
        foreach (var row in snapshot.Rows.Where(queue.CanRetry))
        {
            string work = queue.WorkDirectory(row.Job);
            retries[row.Job.Id] = new(work, File.Exists(Path.Combine(work, MuxPlan.FileName)));
        }
        return new(snapshot, queue.HasRunning, queue.PersistenceError, retries);
    }

    private void RefreshQueue(QueueView state)
    {
        jobsNeedRefresh = historyNeedsRefresh = true;
        queueView = state;
        var snapshot = state.Snapshot;
        int active = snapshot.Rows.Count(row => row.Active);
        queueBadge.Visibility = active > 0 ? Visibility.Visible : Visibility.Collapsed;
        queueBadge.Value = Math.Max(0, active);
        if (viewQueue is not null)
            viewQueue.Visibility = snapshot.Rows.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        RefreshVisibleQueue();
        UpdateLoginButton();
    }

    private void RefreshVisibleQueue()
    {
        if (current == Page.Queue && jobsNeedRefresh)
        {
            RefreshJobs(queueView.Snapshot.Rows);
            jobsNeedRefresh = false;
        }
        if (current == Page.History && historyNeedsRefresh)
        {
            RefreshHistory(queueView.Snapshot.History);
            historyNeedsRefresh = false;
        }
    }

    private void RefreshJobs(IReadOnlyList<DownloadRow> rows)
    {
        queueError!.Text = queueView.Error ?? "";
        queueError.Visibility = queueError.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        allPause!.IsEnabled = rows.Any(row => row.State is JobState.Waiting or JobState.Running);
        allContinue!.IsEnabled = rows.Any(row => row.State == JobState.Paused);
        allCancel!.IsEnabled = rows.Any(row => row.Active && row.State != JobState.Cancelling || queueView.Retries.ContainsKey(row.Job.Id));
        clearEnded!.Visibility = rows.Any(row => !row.Active && !queueView.Retries.ContainsKey(row.Job.Id))
            ? Visibility.Visible : Visibility.Collapsed;
        queueCommands!.Visibility = rows.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        queueEmpty!.Visibility = rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;

        var keys = rows.Select(row => row.Job.Id.ToString("N")).ToArray();
        jobsByKey = rows.ToDictionary(row => row.Job.Id.ToString("N"));
        if (jobItems.Count == 0 && keys.Length > 0)
        {
            jobItems = new(keys);
            jobList!.ItemsSource = jobItems;
        }
        else if (!keys.SequenceEqual(jobItems))
        {
            for (int index = jobItems.Count - 1; index >= 0; index--)
            {
                if (!jobsByKey.ContainsKey(jobItems[index]))
                    jobItems.RemoveAt(index);
            }
            for (int index = jobItems.Count; index < keys.Length; index++)
                jobItems.Add(keys[index]);
        }

        foreach (var (_, controls) in jobControls)
        {
            if (controls.Row is { } old && jobsByKey.TryGetValue(old.Job.Id.ToString("N"), out var row))
                BindJob(controls, row);
        }
    }

    private void JobContainerChanged(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.ItemContainer.ContentTemplateRoot is not ContentControl host)
        {
            if (!args.InRecycleQueue && args.Phase == 0)
                args.RegisterUpdateCallback(1, JobContainerChanged);
            return;
        }
        if (args.InRecycleQueue)
        {
            if (jobControls.TryGetValue(host, out var recycled))
                recycled.Row = null;
            return;
        }
        if (args.Item is string key && jobsByKey.TryGetValue(key, out var row))
            BindJob(jobControls.GetValue(host, CreateJobControls), row);
    }

    private JobControls CreateJobControls(ContentControl host)
    {
        var title = Ui.Text(size: 15, bold: true);
        title.MaxLines = 2;
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        var status = Ui.Text(secondary: true);
        status.IsTextSelectionEnabled = true;
        var actions = Ui.Row(6);
        var header = Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
        header.ColumnSpacing = 8;
        var playback = Ui.Text(size: 13, secondary: true);
        Ui.Put(header, Ui.Column(2, title, playback, status));
        Ui.Put(header, actions, column: 1);
        var progress = new ProgressBar { Maximum = 100 };
        var size = Ui.Text(size: 13, secondary: true);
        var speed = Ui.Text(size: 13, secondary: true);
        var metrics = Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
        Ui.Put(metrics, size);
        Ui.Put(metrics, speed, column: 1);
        var panel = Ui.Column(7, header, progress, metrics);
        panel.Margin = new(0, 6, 0, 8);
        host.Content = panel;
        return new(title, playback, status, metrics, size, speed, progress, actions);
    }

    private void BindJob(JobControls controls, DownloadRow row)
    {
        Guid id = row.Job.Id;
        var retry = queueView.Retries.GetValueOrDefault(id);
        var previous = controls.Row;
        if (previous == row && controls.Retry == retry)
            return;

        bool newJob = previous?.Job.Id != id;
        var selection = row.ResolvedSelection ?? row.Job.Selection;
        if (newJob || selection != (previous!.ResolvedSelection ?? previous.Job.Selection))
        {
            controls.Playback.Text = PlaybackDetails(selection, row.Job.Options.Content);
            controls.Playback.Visibility = controls.Playback.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        }
        if (newJob)
            controls.Title.Text = row.Job.Title;
        controls.Row = row;
        controls.Status.Text = string.IsNullOrWhiteSpace(row.Error) ? row.Status : $"{row.Status} · {row.Error}";
        controls.Progress.Visibility = row.State == JobState.Running ? Visibility.Visible : Visibility.Collapsed;
        controls.Progress.IsIndeterminate = row.State == JobState.Running && row.Progress?.Fraction is null;
        controls.Progress.Value = 100 * (row.Progress?.Fraction ?? 0);
        if (row.Progress is { } progressData)
        {
            controls.Size.Text = $"{FileSize(progressData.Received)} / {(progressData.Total is { } total ? FileSize(total) : "未知")}";
            controls.Speed.Text = FileSize((long)progressData.BytesPerSecond) + "/s";
        }
        controls.Metrics.Visibility = row.Progress is not null ? Visibility.Visible : Visibility.Collapsed;
        if (!newJob && previous?.State == row.State && controls.Retry == retry)
            return;
        controls.Retry = retry;
        controls.Actions.Children.Clear();
        if (row.State is JobState.Waiting or JobState.Running)
            controls.Actions.Children.Add(Ui.Button("暂停", async () => await RunQueueCommandAsync(() => queue.Pause(id))));
        if (row.State == JobState.Paused)
            controls.Actions.Children.Add(Ui.Button("继续", async () => await RunQueueCommandAsync(() => queue.Resume(id))));
        if (retry is not null)
        {
            controls.Actions.Children.Add(Ui.Button(retry.HasMuxPlan ? "重试混流" : "重试下载",
                async () => await RunQueueCommandAsync(() => queue.Retry(id))));
            controls.Actions.Children.Add(Ui.Button("中间文件", () => OpenPath(retry.WorkDirectory)));
        }
        if (row.Active && row.State != JobState.Cancelling || retry is not null)
            controls.Actions.Children.Add(Ui.Button("取消", async () => await RunQueueCommandAsync(() => queue.Cancel(id))));
    }

    private void RefreshHistory(IReadOnlyList<SavedFile> history)
    {
        var sort = preferences.HistorySort;
        historySortPicker!.SelectedIndex = (int)sort;
        if (shownHistorySort == sort && history.SequenceEqual(shownHistory))
            return;

        var sorted = sort switch
        {
            HistorySort.PartNumber => history.OrderBy(file => file.Number).ThenByDescending(file => file.Date),
            HistorySort.Name => history.OrderBy(file => Path.GetFileName(file.Path), StringComparer.CurrentCultureIgnoreCase),
            _ => history.OrderByDescending(file => file.Date)
        };
        var keys = new List<string>(history.Count);
        var files = new Dictionary<string, SavedFile>(history.Count);
        foreach (var file in sorted)
        {
            string key = file.Id.ToString("N");
            if (files.TryAdd(key, file))
                keys.Add(key);
        }

        historyFiles = files;
        clearHistory!.IsEnabled = keys.Count > 0;
        historyCommands!.Visibility = keys.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        historyEmpty!.Visibility = keys.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (shownHistorySort != sort || !UpdateHistoryItems(keys))
        {
            historyItems = new(keys);
            historyList!.ItemsSource = historyItems;
        }
        shownHistory = history;
        shownHistorySort = sort;
        foreach (var (_, controls) in historyControls)
        {
            if (controls.File is { } previous && files.TryGetValue(previous.Id.ToString("N"), out var file) && file != previous)
                _ = BindHistoryFileAsync(controls, file);
        }
    }

    private bool UpdateHistoryItems(List<string> keys)
    {
        if (keys.Count == 0)
        {
            historyItems.Clear();
            return true;
        }
        if (historyItems.Count == 0)
            return false;

        // A single insertion or removal leaves the other realized rows and their scroll position intact.
        int prefix = 0, suffix = 0;
        int common = Math.Min(historyItems.Count, keys.Count);
        while (prefix < common && historyItems[prefix] == keys[prefix])
            prefix++;
        while (prefix + suffix < common && historyItems[historyItems.Count - 1 - suffix] == keys[keys.Count - 1 - suffix])
            suffix++;

        int removed = historyItems.Count - prefix - suffix;
        int added = keys.Count - prefix - suffix;
        if (removed > 0 && added > 0)
            return false;
        for (int index = 0; index < removed; index++)
            historyItems.RemoveAt(prefix);
        for (int index = 0; index < added; index++)
            historyItems.Insert(prefix + index, keys[prefix + index]);
        return true;
    }

    private async void HistoryContainerChanged(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.ItemContainer.ContentTemplateRoot is not ContentControl host)
        {
            if (!args.InRecycleQueue && args.Phase == 0)
                args.RegisterUpdateCallback(1, HistoryContainerChanged);
            return;
        }
        if (args.InRecycleQueue)
        {
            if (historyControls.TryGetValue(host, out var recycled))
            {
                recycled.File = null;
                recycled.Lookup?.Cancel();
            }
            return;
        }
        if (closing || args.Item is not string key || !historyFiles.TryGetValue(key, out var file))
            return;

        await BindHistoryFileAsync(historyControls.GetValue(host, CreateHistoryControls), file);
    }

    private Task BindHistoryFileAsync(HistoryControls controls, SavedFile file)
    {
        controls.File = file;
        controls.Title.Text = Path.GetFileName(file.Path);
        ToolTipService.SetToolTip(controls.Title, file.Path);
        controls.Playback.Text = file.Playback is { } actual ? PlaybackDetails(actual.Selection, actual.Content)
            : file.Key is { } recorded && IsMediaOutput(file)
                ? PlaybackDetails(recorded.Selection, recorded.Content) : "";
        controls.Playback.Visibility = controls.Playback.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        controls.Details.Text = file.Date.ToLocalTime().ToString("g");
        controls.Open.IsEnabled = controls.Reveal.IsEnabled = false;
        return RefreshHistoryFileAsync(controls, file);
    }

    private void RefreshVisibleHistoryFiles()
    {
        if (closing || current != Page.History)
            return;
        foreach (var (_, controls) in historyControls)
        {
            if (controls.File is { } file && controls.Lookup is null)
                _ = RefreshHistoryFileAsync(controls, file);
        }
    }

    private async Task RefreshHistoryFileAsync(HistoryControls controls, SavedFile file)
    {
        controls.Lookup?.Cancel();
        using var request = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        controls.Lookup = request;
        try
        {
            long? size = await ReadFileSizeAsync(file.Path, request.Token);
            if (!request.IsCancellationRequested && ReferenceEquals(controls.Lookup, request))
            {
                controls.Details.Text = file.Date.ToLocalTime().ToString("g") + " · " +
                    (size is long length ? FileSize(length) : "文件已移动或删除");
                controls.Open.IsEnabled = controls.Reveal.IsEnabled = size.HasValue;
            }
        }
        catch (OperationCanceledException) { }
        finally
        {
            if (ReferenceEquals(controls.Lookup, request))
                controls.Lookup = null;
        }
    }

    private async Task<long?> ReadFileSizeAsync(string path, CancellationToken ct)
    {
        await fileSizeLookups.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            return await Task.Run(() => LocalFiles.FileLength(path), ct).ConfigureAwait(false);
        }
        finally { fileSizeLookups.Release(); }
    }

    private static bool IsMediaOutput(SavedFile file) => file.Playback is not null ||
        Path.GetExtension(file.Path).ToLowerInvariant() is ".mkv" or ".mp4" or ".flv" or ".m4a";

    private HistoryControls CreateHistoryControls(ContentControl host)
    {
        var title = Ui.Text(size: 14, bold: true);
        title.MaxLines = 2;
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        var playback = Ui.Text(size: 13, secondary: true);
        var details = Ui.Text(size: 12, secondary: true);
        HistoryControls? controls = null;
        var open = Ui.Button("打开文件", () =>
        {
            if (controls?.File is { } file)
                OpenPath(file.Path);
        });
        var reveal = MenuItem("在资源管理器中显示", Symbol.Folder, () =>
        {
            if (controls?.File is { } file)
                OpenPath(file.Path, locate: true);
        });
        var more = new DropDownButton { Content = "更多" };
        AutomationProperties.SetName(more, "更多");
        var flyout = new MenuFlyout
        {
            Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedRight,
            ShouldConstrainToRootBounds = false
        };
        flyout.Items.Add(reveal);
        flyout.Items.Add(MenuItem("移除记录…", Symbol.Delete, async () =>
        {
            if (controls?.File is { } file && await ConfirmAsync("移除下载记录？",
                Path.GetFileName(file.Path) + "\n已保存的文件会保留在原目录。", "移除记录"))
                await RunQueueCommandAsync(() => queue.RemoveHistory(file.Id));
        }));
        more.Flyout = flyout;
        var item = Ui.Grid([Ui.Auto], Ui.Star, Ui.Auto);
        item.ColumnSpacing = 10;
        item.Margin = new(0, 6, 0, 6);
        Ui.Put(item, Ui.Column(3, title, playback, details));
        Ui.Put(item, Ui.Row(8, open, more), column: 1);
        host.Content = item;
        return controls = new(title, playback, details, open, reveal);
    }

    private static string PlaybackDetails(PlaybackSelection? selection, MediaContent content)
    {
        if (selection is null || content == MediaContent.Attachments)
            return "";
        var labels = new List<string>(3);
        if (content != MediaContent.Audio)
        {
            labels.Add(MediaLabels.Quality(selection.Quality));
            if (selection.Codec is { } codec)
                labels.Add(MediaLabels.Codec(codec));
        }
        if (content != MediaContent.Video && selection.Audio is { } audio)
            labels.Add(MediaLabels.Audio(audio));
        return string.Join(" · ", labels);
    }

    private static string FileSize(long bytes)
    {
        if (bytes < 1024) return $"{bytes} B";
        if (bytes < 1024 * 1024) return $"{bytes / 1024.0:0.0} KiB";
        if (bytes < 1024L * 1024 * 1024) return $"{bytes / (1024.0 * 1024):0.0} MiB";
        return $"{bytes / (1024.0 * 1024 * 1024):0.0} GiB";
    }

    private static string SortLabel(HistorySort sort) => sort switch
    {
        HistorySort.PartNumber => "分集序号", HistorySort.Name => "文件名", _ => "下载时间"
    };
}
