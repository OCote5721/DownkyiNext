namespace DownKyi.Windows.Core;

public enum JobState { Waiting, Running, Pausing, Paused, Cancelling, Completed, Failed, Cancelled }

public sealed record DownloadKey(MediaKind Kind, long Cid, string Directory, PlaybackSelection Selection,
    MediaContent Content, bool Cover, bool Subtitle, bool Danmaku, bool ConvertFlv, MediaContainer? Container = null,
    TextExportFormat? SubtitleFormat = null, TextExportFormat? DanmakuFormat = null, bool EmbedSubtitles = false, bool EmbedDanmaku = false);

public sealed record DownloadJob(Guid Id, DownloadKey Key, MediaItem Item, MediaPart Part, Preferences Options,
    PlaybackSelection? Selection, string Directory, string? TransferRoot = null)
{
    public string Title => Item.Parts.Count == 1 ? Item.Title : $"{Item.Title} · P{Part.Number} {Part.Title}";
}

public sealed record DownloadRow(DownloadJob Job, JobState State = JobState.Waiting, string Status = "等待下载",
    TransferProgress? Progress = null, string? Error = null, PlaybackSelection? ResolvedSelection = null)
{
    public bool Active => State is JobState.Waiting or JobState.Running or JobState.Pausing or JobState.Paused or JobState.Cancelling;
}

public sealed record SavedPlayback(MediaContent Content, PlaybackSelection Selection);
public sealed record SavedFile(Guid Id, string Path, DateTimeOffset Date, int Number, DownloadKey? Key,
    SavedPlayback? Playback = null, Guid? JobId = null);
public sealed record QueueSnapshot(IReadOnlyList<DownloadRow> Rows, IReadOnlyList<SavedFile> History);
public sealed record QueueResult(int Added, int ExistingTasks, IReadOnlyList<MediaPart> SavedDuplicates)
{
    public int Duplicates => ExistingTasks + SavedDuplicates.Count;
}

public sealed class DownloadQueue
{
    private sealed record Worker(CancellationTokenSource Cancellation, Task Task);
    private readonly object gate = new();
    private readonly List<DownloadRow> rows = [];
    private readonly List<SavedFile> history = [];
    private readonly Dictionary<Guid, Worker> workers = [];
    private readonly string stateFile;
    private readonly JobRunner runner;
    private int limit;
    private bool stopping;
    private bool quitWhenDrained;
    private bool drainSucceeded;
    public event Action? Changed;
    public event Action? SuccessfulDrain;
    public string? PersistenceError { get; private set; }

    public DownloadQueue(string root, BilibiliClient client, int concurrency, Func<AriaSettings, string> ariaSecret,
        string? ffmpegPath = null)
    {
        stateFile = Path.Combine(root, "queue.json");
        runner = new(Path.Combine(root, "Transfers"), client, ariaSecret, ffmpegPath);
        limit = Math.Clamp(concurrency, 1, 6);
        try
        {
            if (LocalFiles.Read<QueueSnapshot>(stateFile) is { } saved)
            {
                history.AddRange(saved.History);
                foreach (var savedRow in saved.Rows)
                {
                    var row = savedRow.Active ? savedRow with { State = JobState.Paused, Status = "已暂停", Progress = null } : savedRow;
                    if (row.State is JobState.Paused or JobState.Failed &&
                        row.ResolvedSelection is null && row.Job.Selection is null && row.Job.Options.Content != MediaContent.Attachments)
                        row = row with { ResolvedSelection = runner.ReadSavedSelection(row.Job) };
                    rows.Add(row);
                }
                foreach (var row in rows.Where(row => row.State == JobState.Cancelled))
                    runner.CleanUp(row.Job);
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
        {
            PersistenceError = "无法读取下载记录或任务：" + error.Message;
            try { File.Move(stateFile, stateFile + ".unreadable-" + Guid.NewGuid().ToString("N")); }
            catch (Exception moveError) when (moveError is IOException or UnauthorizedAccessException) { }
        }
        RestorePublications();
    }

    private void RestorePublications()
    {
        // Successful rows from older versions already have durable history.
        var committed = rows.Where(row => row.State == JobState.Completed).ToArray();
        foreach (var row in committed)
            runner.CleanUp(row.Job);
        if (committed.Length > 0)
            rows.RemoveAll(row => row.State == JobState.Completed);

        var recovered = new List<DownloadRow>();
        foreach (var row in rows.Where(row => row.State is JobState.Paused or JobState.Failed).ToArray())
        {
            try
            {
                var (mediaSaved, complete) = runner.Restore(row.Job);
                if (!mediaSaved)
                    continue;
                if (complete)
                {
                    RecordOutputs(row.Job, runner.Outputs(row.Job), completed: true);
                    recovered.Add(row);
                }
                Change(row.Job.Id, row with
                {
                    State = complete ? JobState.Completed : row.State,
                    Status = complete ? "已恢复保存结果" : "成品已恢复 · 待保存附件",
                    Error = complete ? null : row.Error
                });
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
            {
                Change(row.Job.Id, row with { State = JobState.Failed, Status = "无法恢复成品 · 可重试", Error = error.Message });
            }
        }
        if (committed.Length == 0 && recovered.Count == 0)
            return;
        SaveAndNotify();
        if (PersistenceError is not null)
        {
            foreach (var row in recovered)
                Change(row.Job.Id, row with
                {
                    State = JobState.Failed, Status = "无法保存下载状态", Error = PersistenceError
                });
        }
    }

    public string WorkRoot => runner.Root;
    public string WorkDirectory(Guid id) { lock (gate) return runner.Work(Find(id).Job); }
    public string WorkDirectory(DownloadJob job) => runner.Work(job);
    public bool CanRetry(DownloadRow row) => row.State == JobState.Failed && Directory.Exists(runner.Work(row.Job));
    public bool HasRunning { get { lock (gate) return workers.Count != 0 || rows.Any(row => row.State == JobState.Waiting); } }
    public QueueSnapshot Snapshot() { lock (gate) return new(rows.ToArray(), history.ToArray()); }

    public QueueResult Add(MediaItem item, IEnumerable<MediaPart> parts, IReadOnlyDictionary<long, PlaybackSelection> selections,
        Preferences options, string directory, bool redownload = false)
    {
        directory = Path.TrimEndingDirectorySeparator(Path.GetFullPath(directory));
        if (options.Content == MediaContent.Attachments && !options.HasAttachments)
            throw new InvalidOperationException("请在视频设置中勾选要保存的附加文件。");
        _ = options.Network.CreateProxy();
        if (options.Content != MediaContent.Attachments)
        {
            if (options.Aria.Enabled)
                runner.ValidateAria(options.Aria);
        }
        string transferRoot = string.IsNullOrWhiteSpace(options.TransferDirectory)
            ? WorkRoot : Path.GetFullPath(options.TransferDirectory.Trim());
        options = options with { Container = options.NewJobContainer, SubtitleFormat = options.SubtitleExport, DanmakuFormat = options.DanmakuExport };

        lock (gate)
        {
            if (stopping)
                return new(0, 0, []);
            int added = 0, existingTasks = 0;
            var savedDuplicates = new List<MediaPart>();
            if (workers.Count == 0)
            {
                quitWhenDrained = true;
                drainSucceeded = true;
            }
            foreach (var part in parts)
            {
                var explicitSelection = selections.GetValueOrDefault(part.Id);
                var selection = explicitSelection ?? new PlaybackSelection(options.Choice.Quality, options.Choice.Codec, options.Choice.Audio);
                string folderKey = OperatingSystem.IsWindows() ? directory.ToUpperInvariant() : directory;
                var key = new DownloadKey(part.Kind, part.Cid, folderKey, selection, options.Content,
                    options.Cover, options.SubtitleExport != TextExportFormat.None, options.DanmakuExport != TextExportFormat.None,
                    true, options.Content is MediaContent.Both or MediaContent.Video ? options.Container : null,
                    options.SubtitleExport, options.DanmakuExport, options.MuxSubtitles, options.MuxDanmaku);
                if (rows.Any(row => (row.Active || CanRetry(row)) && SameDownload(row.Job.Key, key)))
                {
                    existingTasks++;
                    continue;
                }
                if (!redownload && history.Any(file => SameDownload(file.Key, key) && File.Exists(file.Path)))
                {
                    savedDuplicates.Add(part);
                    continue;
                }
                rows.Add(new(new DownloadJob(Guid.NewGuid(), key, item, part, options, explicitSelection, directory, transferRoot)));
                added++;
            }
            if (added > 0)
            {
                quitWhenDrained &= options.QuitWhenDone;
                SaveAndNotify();
                Pump();
            }
            return new(added, existingTasks, savedDuplicates.ToArray());
        }
    }

    private static bool SameDownload(DownloadKey? previous, DownloadKey current)
    {
        if (previous == current)
            return true;
        if (previous is not { Container: null, SubtitleFormat: null, DanmakuFormat: null } ||
            current.Container is not null && (current.Container != MediaContainer.Mp4 || !previous.ConvertFlv))
            return false;
        return previous with
        {
            Container = current.Container,
            ConvertFlv = true,
            SubtitleFormat = previous.Subtitle ? TextExportFormat.Srt : TextExportFormat.None,
            DanmakuFormat = previous.Danmaku ? TextExportFormat.Ass : TextExportFormat.None
        } == current;
    }

    public void SetConcurrency(int value)
    {
        lock (gate) { limit = Math.Clamp(value, 1, 6); Pump(); }
    }

    public void SetFfmpegPath(string? path) => runner.SetFfmpegPath(path);

    public void Pause(Guid? id = null)
    {
        lock (gate)
        {
            foreach (var row in Select(id, JobState.Waiting, JobState.Running))
            {
                bool running = workers.TryGetValue(row.Job.Id, out var worker);
                Change(row.Job.Id, row with { State = running ? JobState.Pausing : JobState.Paused,
                    Status = running ? "正在暂停…" : "已暂停", Progress = null });
                worker?.Cancellation.Cancel();
            }
            SaveAndNotify();
        }
    }

    public void Resume(Guid? id = null)
    {
        lock (gate)
        {
            if (stopping)
                return;
            var selected = Select(id, JobState.Paused);
            if (workers.Count == 0 && selected.Length > 0)
            {
                quitWhenDrained = selected.All(row => row.Job.Options.QuitWhenDone);
                drainSucceeded = true;
            }
            foreach (var row in selected)
                Change(row.Job.Id, row with { State = JobState.Waiting, Status = "等待继续下载", Error = null });
            SaveAndNotify();
            Pump();
        }
    }

    public void Retry(Guid id)
    {
        lock (gate)
        {
            if (stopping || Select(id, JobState.Failed).FirstOrDefault() is not { } row || !CanRetry(row))
                return;
            quitWhenDrained = false;
            Change(id, row with { State = JobState.Waiting, Status = "等待重试", Error = null });
            SaveAndNotify();
            Pump();
        }
    }

    public void Cancel(Guid? id = null)
    {
        lock (gate)
        {
            foreach (var row in Select(id, JobState.Waiting, JobState.Running, JobState.Paused, JobState.Pausing, JobState.Failed)
                         .Where(row => row.State != JobState.Failed || CanRetry(row)))
            {
                Change(row.Job.Id, row with { State = JobState.Cancelling, Status = "正在取消…", Progress = null });
                if (workers.TryGetValue(row.Job.Id, out var worker))
                    worker.Cancellation.Cancel();
                else
                {
                    var cancellation = new CancellationTokenSource();
                    workers.Add(row.Job.Id, new(cancellation, Task.Run(() => FinishAsync(row.Job, cancelled: true, null))));
                }
            }
            SaveAndNotify();
        }
    }

    public void ClearFinished()
    {
        lock (gate) { rows.RemoveAll(row => !row.Active && !CanRetry(row)); SaveAndNotify(); }
    }

    public void RemoveHistory(Guid? id = null)
    {
        lock (gate) { history.RemoveAll(row => id is null || row.Id == id); SaveAndNotify(); }
    }

    public async Task StopAsync()
    {
        Task[] pending;
        lock (gate)
        {
            stopping = true;
            Pause();
            pending = workers.Values.Select(worker => worker.Task).ToArray();
        }
        await Task.WhenAll(pending);
    }

    private DownloadRow[] Select(Guid? id, params JobState[] states) =>
        rows.Where(row => (id is null || row.Job.Id == id) && states.Contains(row.State)).ToArray();
    private DownloadRow Find(Guid id) => rows.First(row => row.Job.Id == id);
    private void Change(Guid id, DownloadRow value) => rows[rows.FindIndex(row => row.Job.Id == id)] = value;

    private void Pump()
    {
        if (stopping)
            return;
        foreach (var row in rows.Where(row => row.State == JobState.Waiting).Take(Math.Max(0, limit - workers.Count)).ToArray())
        {
            Guid id = row.Job.Id;
            var cts = new CancellationTokenSource();
            Change(id, row with { State = JobState.Running, Status = "正在解析播放流…" });
            workers.Add(id, new(cts, Task.Run(() => RunAsync(row.Job, cts.Token))));
        }
        Changed?.Invoke();
    }

    private async Task RunAsync(DownloadJob job, CancellationToken ct)
    {
        string? error = null;
        try
        {
            await runner.RunAsync(job, (status, progress) =>
            {
                lock (gate)
                {
                    var row = Find(job.Id);
                    if (row.State != JobState.Running)
                        return;
                    Change(job.Id, row with { Status = status, Progress = progress });
                    Changed?.Invoke();
                }
            }, selection =>
            {
                lock (gate)
                {
                    var row = Find(job.Id);
                    if (row.ResolvedSelection == selection)
                        return;
                    Change(job.Id, row with { ResolvedSelection = selection });
                    Changed?.Invoke();
                }
            }, ct);
        }
        catch (Exception failure) when (!ct.IsCancellationRequested) { error = failure.Message; }
        catch (Exception) when (ct.IsCancellationRequested) { }
        await FinishAsync(job, ct.IsCancellationRequested, error);
    }

    private async Task FinishAsync(DownloadJob job, bool cancelled, string? error)
    {
        Guid id = job.Id;
        bool pause;
        lock (gate)
        {
            var row = Find(id);
            cancelled |= row.State is JobState.Cancelling or JobState.Pausing;
            pause = cancelled && row.State == JobState.Pausing;
        }
        if (cancelled || error is not null)
        {
            try { await runner.SuspendAsync(job, discard: cancelled && !pause); }
            catch (Exception failure) { error = error is null ? failure.Message : error + "\n" + failure.Message; }
        }

        if (pause)
        {
            lock (gate)
            {
                if (Find(id).State == JobState.Pausing)
                {
                    workers.Remove(id, out var worker);
                    worker?.Cancellation.Dispose();
                    Change(id, Find(id) with { State = JobState.Paused, Status = "已暂停", Progress = null, Error = error });
                    SaveAndNotify();
                    Pump();
                    return;
                }
            }
            try { await runner.SuspendAsync(job, discard: true); }
            catch (Exception failure) { error = failure.Message; }
        }

        JobRunner.JobOutputs outputs;
        try { outputs = runner.Outputs(job); }
        catch (Exception failure) { outputs = new([], null); error ??= failure.Message; }
        var files = outputs.Files;
        lock (gate)
        {
            cancelled |= Find(id).State == JobState.Cancelling;
            var state = cancelled ? JobState.Cancelled : error is null ? JobState.Completed : JobState.Failed;
            RecordOutputs(job, outputs, state == JobState.Completed);
            string status = state switch
            {
                JobState.Completed => $"已完成 · 已保存 {files.Count} 个文件",
                JobState.Cancelled => $"已取消 · 已保存 {files.Count} 个文件",
                _ when Find(id).Status == "正在解析播放流…" => "播放流解析失败",
                _ when Find(id).Status == "正在准备内嵌字幕和弹幕…" => "内嵌字幕或弹幕处理失败",
                _ when Find(id).Status == "正在混流…" => "混流失败 · 可重试",
                _ when Find(id).Status == "正在保存成品…" => "保存失败 · 可重试",
                _ when files.Count > 0 => $"附件失败 · 已保存 {files.Count} 个文件",
                _ => $"下载失败 · 已保存 {files.Count} 个文件"
            };
            Change(id, Find(id) with { State = state, Status = status, Progress = null, Error = error });
            workers.Remove(id, out var worker);
            worker?.Cancellation.Dispose();
            drainSucceeded &= state == JobState.Completed;
            SaveAndNotify();
            if (PersistenceError is null && state == JobState.Cancelled)
                runner.CleanUp(job);
            else if (PersistenceError is { } failure && state == JobState.Completed)
            {
                drainSucceeded = false;
                Change(id, Find(id) with { State = JobState.Failed, Status = "无法保存下载状态", Error = failure });
            }
            Pump();
            if (!stopping && drainSucceeded && quitWhenDrained && !rows.Any(row => row.Active || CanRetry(row)))
                SuccessfulDrain?.Invoke();
        }
    }

    private void RecordOutputs(DownloadJob job, JobRunner.JobOutputs outputs, bool completed)
    {
        var files = outputs.Files;
        for (int index = 0; index < files.Count; index++)
        {
            int previous = history.FindIndex(file => string.Equals(file.Path, files[index], StringComparison.OrdinalIgnoreCase));
            var key = completed && index == 0 ? job.Key : null;
            var playback = index == 0 ? outputs.Playback : null;
            if (previous < 0)
                history.Add(new(Guid.NewGuid(), files[index], DateTimeOffset.Now, job.Part.Number, key, playback, job.Id));
            else
            {
                var file = history[previous];
                if (file.JobId is Guid owner && owner != job.Id)
                    history[previous] = new(file.Id, files[index], DateTimeOffset.Now, job.Part.Number, key, playback, job.Id);
                else if (key is not null || playback is not null)
                    history[previous] = file with { Key = key ?? file.Key, Playback = playback ?? file.Playback, JobId = job.Id };
            }
        }
    }

    private void SaveAndNotify()
    {
        try
        {
            LocalFiles.Write(stateFile, new QueueSnapshot(rows.Select(row => row with { Progress = null }).ToArray(), history.ToArray()));
            PersistenceError = null;
            var completed = rows.Where(row => row.State == JobState.Completed).ToArray();
            if (completed.Length > 0)
            {
                // Keep the durable completed state until cleanup finishes, so startup can recover interrupted cleanup.
                foreach (var row in completed)
                    runner.CleanUp(row.Job);
                rows.RemoveAll(row => row.State == JobState.Completed);
                try { LocalFiles.Write(stateFile, new QueueSnapshot(rows.Select(row => row with { Progress = null }).ToArray(), history.ToArray())); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            PersistenceError = "无法保存下载状态：" + error.Message;
        }
        Changed?.Invoke();
    }
}
