using System.Security.Cryptography;

namespace DownKyi.Windows.Core;

internal sealed class JobRunner(string root, BilibiliClient client, Func<AriaSettings, string> ariaSecret, string? ffmpegPath)
{
    private string? configuredFfmpeg = ffmpegPath;
    internal sealed record SavedOutputs(List<string> Paths, HashSet<string> Attachments, string? Media = null,
        Dictionary<string, string>? SubtitleTracks = null, PublishedFileIdentity? MediaIdentity = null);
    internal sealed record JobOutputs(IReadOnlyList<string> Files, SavedPlayback? Playback);

    public string Root => root;
    public string Work(DownloadJob job) => Path.Combine(job.TransferRoot ?? root, job.Id.ToString("N"));
    private static string OutputState(string work) => Path.Combine(work, "outputs.json");
    private static string SelectionState(string work) => Path.Combine(work, "selection.json");
    private static string Publication(string work, string id) => Path.Combine(work, "publish-" + id + ".json");
    private static SavedOutputs ReadOutputs(string work) => LocalFiles.Read<SavedOutputs>(OutputState(work)) ?? new([], []);

    public PlaybackSelection? ReadSavedSelection(DownloadJob job)
    {
        try { return LocalFiles.Read<PlaybackSelection>(SelectionState(Work(job))); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Text.Json.JsonException) { return null; }
    }

    public JobOutputs Outputs(DownloadJob job)
    {
        string work = Work(job);
        var saved = ReadOutputs(work);
        var files = saved.Paths.Where(path => path == saved.Media
            ? LocalFiles.IsSavedPublication(path, Publication(work, "media"), saved.MediaIdentity)
            : File.Exists(path)).OrderByDescending(path => path == saved.Media).ToArray();
        string? media = files.Length > 0 && files[0] == saved.Media ? saved.Media : null;
        var selection = media is not null ? ReadSavedSelection(job) ?? job.Selection : null;
        return new(files, selection is null ? null : new SavedPlayback(job.Options.Content, selection));
    }

    public void CleanUp(DownloadJob job)
    {
        string work = Work(job);
        if (!Directory.Exists(work))
            return;
        try
        {
            foreach (string path in Directory.EnumerateFiles(work, "publish-*.json"))
                LocalFiles.CleanPublication(job.Directory, path);
            LocalFiles.RemoveWork(work);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Text.Json.JsonException) { }
    }

    public void ValidateAria(AriaSettings options) { using var aria = new AriaClient(options, ariaSecret(options)); }
    public void SetFfmpegPath(string? path) => Volatile.Write(ref configuredFfmpeg, path);
    private string GetFfmpeg() => MediaProcessor.RequireFfmpeg(Volatile.Read(ref configuredFfmpeg));

    public async Task SuspendAsync(DownloadJob job, bool discard)
    {
        if (job.Options.Aria.Enabled && job.Options.Content != MediaContent.Attachments)
        {
            using var aria = new AriaClient(job.Options.Aria, ariaSecret(job.Options.Aria));
            await aria.SuspendWorkAsync(Work(job), discard);
        }
    }

    public (bool MediaSaved, bool Complete) Restore(DownloadJob job)
    {
        if (job.Options.Content == MediaContent.Attachments)
            return default;
        string work = Work(job);
        var saved = RecoverMedia(job, work, ReadOutputs(work), CancellationToken.None);
        return (saved.Media is not null, saved.Media is not null && Requests(job).All(saved.Attachments.Contains));
    }

    private static SavedOutputs RecoverMedia(DownloadJob job, string work, SavedOutputs saved, CancellationToken ct)
    {
        string checkpoint = Publication(work, "media");
        if (saved.Media is { } media)
        {
            if (LocalFiles.IsSavedPublication(media, checkpoint, saved.MediaIdentity))
                return saved;
            if (saved.MediaIdentity is null && LocalFiles.Read<LocalFiles.PublishCheckpoint>(checkpoint)?.Identity is null &&
                LocalFiles.Read<MuxPlan>(Path.Combine(work, MuxPlan.FileName)) is { Ready: true } legacyPlan &&
                HasSameContent(legacyPlan.Output(work), media))
                return SaveMedia(work, saved, media, PublishedFileIdentity.Read(media));
        }

        string? recovered = LocalFiles.RecoverPublication(job.Directory, job.Options.FileName(job.Item, job.Part), checkpoint, ct);
        if (saved.Media is not null)
            saved.Paths.Remove(saved.Media);
        if (recovered is null)
            return saved with { Media = null };
        return SaveMedia(work, saved, recovered, LocalFiles.PublicationIdentity(recovered, checkpoint));
    }

    private static bool HasSameContent(string source, string target)
    {
        if (!File.Exists(source) || !File.Exists(target))
            return false;
        using var original = File.OpenRead(source);
        using var published = File.OpenRead(target);
        return original.Length == published.Length && SHA256.HashData(original).SequenceEqual(SHA256.HashData(published));
    }

    private static SavedOutputs SaveMedia(string work, SavedOutputs saved, string path, PublishedFileIdentity? identity)
    {
        if (identity is null)
            throw new IOException("无法确认已保存成品的文件身份。");
        saved.Paths.Remove(path);
        saved.Paths.Insert(0, path);
        var next = saved with { Media = path, MediaIdentity = identity };
        LocalFiles.Write(OutputState(work), next);
        return next;
    }

    private static IEnumerable<string> Requests(DownloadJob job)
    {
        var options = job.Options;
        if (options.Cover && (job.Part.Cover ?? job.Item.Cover) is not null)
            yield return "封面";
        if (options.SubtitleExport != TextExportFormat.None && !options.MuxSubtitles)
            yield return "字幕";
        if (options.DanmakuExport != TextExportFormat.None && !options.MuxDanmaku)
            yield return "弹幕";
    }

    public async Task RunAsync(DownloadJob job, Action<string, TransferProgress?> update,
        Action<PlaybackSelection> selected, CancellationToken ct)
    {
        string work = Work(job);
        Directory.CreateDirectory(work);
        string outputState = OutputState(work);
        var saved = ReadOutputs(work);
        var options = job.Options;
        string name = options.FileName(job.Item, job.Part);

        if (options.Content != MediaContent.Attachments)
        {
            saved = RecoverMedia(job, work, saved, ct);
            if (saved.Media is null)
            {
                string planFile = Path.Combine(work, MuxPlan.FileName);
                var plan = LocalFiles.Read<MuxPlan>(planFile);
                if (plan is null)
                {
                    plan = await DownloadMediaAsync(job, work, update, selected, ct);
                    LocalFiles.Write(planFile, plan);
                }
                else if (ReadSavedSelection(job) is { } resolved)
                    selected(resolved);
                string output = plan.Output(work);
                if (!plan.Ready || new FileInfo(output) is not { Exists: true, Length: > 0 })
                {
                    update("正在混流…", null);
                    string ffmpeg = GetFfmpeg();
                    if (plan.TextTracks is null && (options.MuxSubtitles || options.MuxDanmaku))
                    {
                        update("正在准备内嵌字幕和弹幕…", null);
                        plan = plan with { TextTracks = await PrepareTextTracksAsync(job, work, ct) };
                        LocalFiles.Write(planFile, plan);
                    }
                    update("正在混流…", null);
                    try { await MediaProcessor.RunAsync(ffmpeg, work, plan.Arguments(work), output, ct); }
                    catch (Exception error) when (!ct.IsCancellationRequested)
                    {
                        throw new IOException("混流失败 · " + error.Message, error);
                    }
                    LocalFiles.Write(planFile, plan with { Ready = true });
                }
                update("正在保存成品…", null);
                string publication = Publication(work, "media");
                string final = await LocalFiles.PublishAsync(output, job.Directory, name, publication, ct);
                saved = SaveMedia(work, saved, final, LocalFiles.PublicationIdentity(final, publication));
            }
            else if (ReadSavedSelection(job) is { } publishedSelection)
                selected(publishedSelection);
            name = Path.GetFileNameWithoutExtension(saved.Media!);
        }

        var errors = new List<string>();
        foreach (string request in Requests(job).Where(request => !saved.Attachments.Contains(request)))
        {
            ct.ThrowIfCancellationRequested();
            update("正在下载" + request + "…", null);
            try
            {
                if (request == "字幕")
                {
                    var tracks = saved.SubtitleTracks ?? new Dictionary<string, string>();
                    saved = saved with { SubtitleTracks = tracks };
                    var present = tracks.Where(track => LocalFiles.IsSavedPublication(track.Value,
                            Publication(work, "subtitle-" + BilibiliClient.TrackFileId(track.Key))))
                        .Select(track => track.Key).ToHashSet();
                    var batch = await client.SubtitleBatchAsync(job.Part, options.SubtitleExport, options.Network, ct, present, work);
                    foreach (var attachment in batch.Tracks)
                    {
                        string trackId = attachment.TrackId!;
                        string id = "subtitle-" + BilibiliClient.TrackFileId(trackId);
                        try
                        {
                            string final = await SaveAttachmentAsync(attachment, id);
                            if (tracks.TryGetValue(trackId, out var previous) && previous != final)
                                saved.Paths.Remove(previous);
                            tracks[trackId] = final;
                            LocalFiles.Write(outputState, saved);
                        }
                        catch (Exception error) when (!ct.IsCancellationRequested) { batch.Errors.Add(attachment.Language + " · " + error.Message); }
                    }
                    if (batch.Errors.Count > 0)
                        throw new IOException(string.Join("\n", batch.Errors));
                }
                else
                {
                    IReadOnlyList<Attachment> attachments = request == "封面"
                        ? [await client.CoverAsync((job.Part.Cover ?? job.Item.Cover)!, options.Network, ct)]
                        : await client.DanmakuAsync(job.Part, options.Comments, options.Network, ct, options.DanmakuExport);
                    foreach (var attachment in attachments)
                        await SaveAttachmentAsync(attachment, request == "封面" ? "cover" : "danmaku");
                }
                saved.Attachments.Add(request);
                LocalFiles.Write(outputState, saved);
            }
            catch (Exception error) when (!ct.IsCancellationRequested) { errors.Add(request + " · " + error.Message); }
        }
        ct.ThrowIfCancellationRequested();
        if (errors.Count != 0)
            throw new IOException(string.Join("\n", errors));
        if (!saved.Paths.Any(File.Exists))
            throw new IOException("没有可保存的所选文件。");

        async Task<string> SaveAttachmentAsync(Attachment attachment, string id)
        {
            string source = Path.Combine(work, id + "." + attachment.Extension);
            LocalFiles.WriteBytes(source, attachment.Content);
            string final = await LocalFiles.PublishAsync(source, job.Directory, name + attachment.Suffix, Publication(work, id), ct);
            if (!saved.Paths.Contains(final))
                saved.Paths.Add(final);
            return final;
        }
    }

    private async Task<IReadOnlyList<MuxTextTrack>> PrepareTextTracksAsync(DownloadJob job, string work, CancellationToken ct)
    {
        var options = job.Options;
        var tracks = new List<MuxTextTrack>();
        if (options.MuxSubtitles)
        {
            var batch = await client.SubtitleBatchAsync(job.Part, options.SubtitleExport, options.Network, ct, cache: work);
            if (batch.Errors.Count > 0)
                throw new IOException("字幕 · " + string.Join("\n", batch.Errors));
            foreach (var attachment in batch.Tracks)
            {
                string file = "subtitle-" + BilibiliClient.TrackFileId(attachment.TrackId!) + "." + attachment.Extension;
                tracks.Add(new(file, "字幕 · " + attachment.Language, attachment.Language));
            }
        }
        if (options.MuxDanmaku)
        {
            var attachments = await client.DanmakuAsync(job.Part, options.Comments, options.Network, ct, options.DanmakuExport);
            foreach (var attachment in attachments)
            {
                string file = "danmaku." + attachment.Extension;
                LocalFiles.WriteBytes(Path.Combine(work, file), attachment.Content);
                tracks.Add(new(file, "弹幕"));
            }
        }
        return tracks;
    }

    private async Task<MuxPlan> DownloadMediaAsync(DownloadJob job, string work, Action<string, TransferProgress?> update,
        Action<PlaybackSelection> reportSelection, CancellationToken ct)
    {
        var options = job.Options;
        var selected = LocalFiles.Read<PlaybackSelection>(SelectionState(work)) ?? job.Selection;
        var playback = await client.PlaybackAsync(job.Part, selected?.Quality ?? options.Choice.Quality, ct, options.Network);
        selected ??= playback.Default(options.Choice);
        bool video = options.Content != MediaContent.Audio;
        bool audio = options.Content != MediaContent.Video;
        string extension = !video ? "m4a" : options.Container == MediaContainer.Mkv ? "mkv" : "mp4";
        long completedBytes = 0;
        using var aria = options.Aria.Enabled ? new AriaClient(options.Aria, ariaSecret(options.Aria)) : null;
        using var http = aria is null ? new HttpTransfer(options.Network) : null;
        if (playback.IsProgressive)
        {
            if (!selected.Progressive || selected.Quality != playback.ProgressiveQuality)
                throw new InvalidOperationException("所选播放流已变化，请重新解析分集。");
            SaveSelection();
            int count = playback.Segments.Count;
            for (int index = 0; index < count; index++)
                await Fetch(playback.Segments[index], $"segment-{index}.media", index + 1, count);
            if (video && options.Container is null && !options.ConvertFlv)
            {
                using var first = File.OpenRead(Path.Combine(work, "segment-0.media"));
                byte[] header = new byte[3];
                if (first.Read(header) == 3 && header.SequenceEqual("FLV"u8.ToArray()))
                    extension = "flv";
            }
            return new(extension, video, audio, Segments: count);
        }

        var tracks = playback.Tracks(selected);
        if (audio && !video && tracks.Audio is null)
            throw new InvalidOperationException("B 站未提供独立音频流。");
        SaveSelection();
        audio &= tracks.Audio is not null;
        int total = (video ? 1 : 0) + (audio ? 1 : 0);
        if (video)
            await Fetch(tracks.Video.Sources, "video.m4s", 1, total);
        if (audio)
            await Fetch(tracks.Audio!.Sources, "audio.m4s", total, total);
        return new(extension, video, audio, tracks.Video.Codec == 12);

        void SaveSelection()
        {
            LocalFiles.Write(SelectionState(work), selected);
            reportSelection(selected);
        }

        async Task Fetch(IReadOnlyList<Uri> sources, string name, int index, int count)
        {
            string path = Path.Combine(work, name);
            string status = $"正在下载音视频（{index}/{count}）";
            long previousBytes = completedBytes;
            update(status, previousBytes == 0 ? null : new(previousBytes, null, 0));
            if (aria is not null)
                await aria.DownloadAsync(sources, path, job.TransferRoot ?? root, options.Network.ResolvedUserAgent, ReportProgress, ct);
            else
                await http!.DownloadAsync(sources, path, ReportProgress, ct);
            completedBytes += new FileInfo(path).Length;

            void ReportProgress(TransferProgress progress) => update(status, progress with
            {
                Received = previousBytes + progress.Received,
                Total = index == count && progress.Total is long totalBytes ? previousBytes + totalBytes : null
            });
        }
    }
}

