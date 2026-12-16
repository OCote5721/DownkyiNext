using System.Security.Cryptography;

namespace DownKyi.Windows.Core;

internal sealed class JobRunner(string root, BilibiliClient client, Func<AriaSettings, string> ariaSecret, string? ffmpegPath,
    HttpMessageHandler? mediaFixture = null, HttpMessageHandler? ariaFixture = null)
{
    private string? configuredFfmpeg = ffmpegPath;
    internal sealed record SavedOutputs(List<string> Paths, HashSet<string> Attachments, string? Media = null,
        Dictionary<string, string>? SubtitleTracks = null, PublishedFileIdentity? MediaIdentity = null);
    internal sealed record JobOutputs(IReadOnlyList<string> Files, SavedPlayback? Playback);

    public string Root => root;
    public string Work(DownloadJob job) => Path.Combine(job.TransferRoot ?? root, job.Id.ToString("N"));
    private static string OutputState(string work) => Path.Combine(work, "outputs.json");
    private static string SelectionState(string work) => Path.Combine(work, "selection.json");
    private static string SubtitleManifest(string work) => Path.Combine(work, "subtitle-manifest.json");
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
            if (LocalFiles.Read<MuxPlan>(Path.Combine(work, MuxPlan.FileName)) is { Extension: "mkv" or "mp4" or "flv" or "m4a" } plan)
                File.Delete(LocalFiles.DirectMuxOutput(job.Id, job.Directory, plan.Extension));
            LocalFiles.RemoveWork(work);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Text.Json.JsonException) { }
    }

    public void ValidateAria(AriaSettings options) { using var aria = new AriaClient(options, ariaSecret(options)); }
    public DownloadJob ChangeDirectory(DownloadJob job, string directory)
    {
        directory = Path.TrimEndingDirectorySeparator(Path.GetFullPath(directory));
        if (string.Equals(job.Directory, directory, StringComparison.OrdinalIgnoreCase))
            return job;
        string work = Work(job);
        string planFile = Path.Combine(work, MuxPlan.FileName);
        var plan = LocalFiles.Read<MuxPlan>(planFile) ?? throw new IOException("找不到混流计划。");
        string output = plan.Output(work);
        string publication = Publication(work, "media");
        if (!plan.Ready || new FileInfo(output) is not { Exists: true, Length: > 0 })
        {
            var checkpoint = LocalFiles.Read<LocalFiles.PublishCheckpoint>(publication);
            string? candidate = checkpoint is null ? null :
                new[] { checkpoint.Target, checkpoint.Temporary }.FirstOrDefault(path =>
                    string.Equals(Path.GetDirectoryName(path), job.Directory, StringComparison.OrdinalIgnoreCase) &&
                    checkpoint.Identity is not null && ReadAvailableIdentity(path) == checkpoint.Identity);
            var saved = ReadOutputs(work);
            if (candidate is null && saved.Media is { } media &&
                saved.MediaIdentity is { } identity && ReadAvailableIdentity(media) == identity)
                candidate = media;
            if (candidate is not null)
            {
                string staged = output + ".relocate-" + Guid.NewGuid().ToString("N");
                try
                {
                    File.Copy(candidate, staged);
                    using (var copy = new FileStream(staged, FileMode.Open, FileAccess.Write, FileShare.Read))
                        copy.Flush(flushToDisk: true);
                    File.Move(staged, output, overwrite: true);
                    LocalFiles.Write(planFile, plan with { Ready = true });
                }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                {
                    // A verified copy may be unavailable when its volume is offline or the work volume is full.
                    // The original mux plan still refers to the locally downloaded source streams.
                }
                finally
                {
                    try { File.Delete(staged); }
                    catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
                }
            }
        }
        return job with { Directory = directory, Key = job.Key with
        {
            Directory = OperatingSystem.IsWindows() ? directory.ToUpperInvariant() : directory
        } };
    }

    private static PublishedFileIdentity? ReadAvailableIdentity(string path)
    {
        try { return PublishedFileIdentity.Read(path); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; }
    }
    public void SetFfmpegPath(string? path) => Volatile.Write(ref configuredFfmpeg, path);
    private string GetFfmpeg() => MediaProcessor.RequireFfmpeg(Volatile.Read(ref configuredFfmpeg));

    public async Task SuspendAsync(DownloadJob job, bool discard)
    {
        if (job.Options.Aria.Enabled && job.Options.Content != MediaContent.Attachments)
        {
            using var aria = new AriaClient(job.Options.Aria, ariaSecret(job.Options.Aria), ariaFixture);
            await aria.SuspendWorkAsync(Work(job), discard);
        }
    }

    public async Task ResumeExternalAsync(DownloadJob job, CancellationToken ct)
    {
        using var aria = new AriaClient(job.Options.Aria, ariaSecret(job.Options.Aria), ariaFixture);
        await aria.ResumeWorkAsync(Work(job), ct);
    }

    public (bool MediaSaved, bool Complete) Restore(DownloadJob job)
    {
        string work = Work(job);
        var saved = RecoverAttachments(job, work, ReadOutputs(work), CancellationToken.None);
        if (job.Options.Content != MediaContent.Attachments)
            saved = RecoverMedia(job, work, saved, CancellationToken.None);
        bool hasOutput = saved.Media is not null || saved.Paths.Any(File.Exists);
        return (hasOutput, hasOutput && (job.Options.Content == MediaContent.Attachments || saved.Media is not null) &&
            Requests(job).All(saved.Attachments.Contains));
    }

    private static SavedOutputs RecoverMedia(DownloadJob job, string work, SavedOutputs saved, CancellationToken ct)
    {
        string checkpoint = Publication(work, "media");
        if (saved.Media is { } media &&
            string.Equals(Path.GetDirectoryName(media), job.Directory, StringComparison.OrdinalIgnoreCase))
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

    private static SavedOutputs RecoverAttachments(DownloadJob job, string work, SavedOutputs saved, CancellationToken ct,
        HashSet<string>? recoveredSubtitles = null)
    {
        foreach (string request in Requests(job).Where(request => request != "字幕" && !saved.Attachments.Contains(request)))
        {
            string id = request == "封面" ? "cover" : "danmaku";
            string checkpoint = Publication(work, id);
            var pending = LocalFiles.Read<LocalFiles.PublishCheckpoint>(checkpoint);
            if (pending is null)
                continue;
            string stem = Path.GetFileNameWithoutExtension(pending.Target);
            if (LocalFiles.RecoverPublication(job.Directory, stem, checkpoint, ct) is not { } final)
                continue;
            if (!saved.Paths.Contains(final))
                saved.Paths.Add(final);
            saved.Attachments.Add(request);
            LocalFiles.Write(OutputState(work), saved);
        }
        if (!Directory.Exists(work) || !Requests(job).Contains("字幕") || saved.Attachments.Contains("字幕"))
            return saved;
        recoveredSubtitles ??= [];
        bool changed = false;
        foreach (string checkpoint in Directory.EnumerateFiles(work, "publish-subtitle-*.json"))
        {
            var pending = LocalFiles.Read<LocalFiles.PublishCheckpoint>(checkpoint);
            if (pending is null)
                continue;
            string stem = Path.GetFileNameWithoutExtension(pending.Target);
            if (LocalFiles.RecoverPublication(job.Directory, stem, checkpoint, ct) is not { } final)
                continue;
            recoveredSubtitles.Add(Path.GetFileNameWithoutExtension(checkpoint)["publish-subtitle-".Length..]);
            if (!saved.Paths.Contains(final))
            {
                saved.Paths.Add(final);
                changed = true;
            }
        }
        if (LocalFiles.Read<string[]>(SubtitleManifest(work)) is { } expected && expected.All(recoveredSubtitles.Contains))
        {
            saved.Attachments.Add("字幕");
            changed = true;
        }
        if (changed)
            LocalFiles.Write(OutputState(work), saved);
        return saved;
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
        var recoveredSubtitles = new HashSet<string>();
        var saved = RecoverAttachments(job, work, ReadOutputs(work), ct, recoveredSubtitles);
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
                string publication = Publication(work, "media");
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
                    bool localMix = PublishedFileIdentity.MixesInWorkDirectory(work, job.Directory);
                    string muxOutput = localMix ? output : LocalFiles.DirectMuxOutput(job.Id, job.Directory, plan.Extension);
                    try
                    {
                        if (!localMix)
                            File.Delete(muxOutput);
                        await MediaProcessor.RunAsync(ffmpeg, work, plan.Arguments(work), muxOutput, ct);
                    }
                    catch (Exception error) when (!ct.IsCancellationRequested)
                    {
                        throw new IOException("混流失败 · " + error.Message, error);
                    }
                    if (localMix)
                        LocalFiles.Write(planFile, plan with { Ready = true });
                    else
                        LocalFiles.RecordDirectOutput(output, muxOutput, name, publication);
                }
                update("正在保存成品…", null);
                var previous = LocalFiles.Read<LocalFiles.PublishCheckpoint>(publication);
                if (previous is not null && Path.GetDirectoryName(previous.Temporary) is { } previousDirectory &&
                    !string.Equals(previousDirectory, job.Directory, StringComparison.OrdinalIgnoreCase))
                    LocalFiles.CleanPublication(previousDirectory, publication);
                string final = await LocalFiles.PublishAsync(output, job.Directory, name, publication, ct, tryHardLink: true);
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
                    var batch = await client.SubtitleBatchAsync(job.Part, options.SubtitleExport, options.Network, ct, present, work,
                        recoveredSubtitles, manifest => LocalFiles.Write(SubtitleManifest(work), manifest));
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
            update("正在保存成品…", null);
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
        using var aria = options.Aria.Enabled ? new AriaClient(options.Aria, ariaSecret(options.Aria), ariaFixture) : null;
        using var http = new HttpTransfer(options.Network, mediaFixture);
        if (playback.IsProgressive)
        {
            if (!selected.Progressive || selected.Quality != playback.ProgressiveQuality)
                throw new InvalidOperationException("所选播放流已变化，请重新解析分集。");
            SaveSelection();
            int count = playback.Segments.Count;
            await FetchStreamsAsync(playback.Segments.Select((sources, index) => (sources, $"segment-{index}.media")).ToArray(),
                parallel: false);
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
        var streams = new List<(IReadOnlyList<Uri> Sources, string Name)>();
        if (video)
            streams.Add((tracks.Video.Sources, "video.m4s"));
        if (audio)
            streams.Add((tracks.Audio!.Sources, "audio.m4s"));
        await FetchStreamsAsync(streams, parallel: aria is null && streams.Count > 1);
        return new(extension, video, audio, tracks.Video.Codec == 12);

        void SaveSelection()
        {
            LocalFiles.Write(SelectionState(work), selected);
            reportSelection(selected);
        }

        async Task FetchStreamsAsync(IReadOnlyList<(IReadOnlyList<Uri> Sources, string Name)> inputs, bool parallel)
        {
            using var transfer = CancellationTokenSource.CreateLinkedTokenSource(ct);
            var token = transfer.Token;
            var samples = new TransferProgress?[inputs.Count];
            var progressGate = new object();
            int current = 0;
            var probes = aria is null ? [] : Enumerable.Range(1, inputs.Count - 1).Select(ProbeAsync).ToArray();
            try
            {
                if (parallel)
                    await Task.WhenAll(Enumerable.Range(0, inputs.Count).Select(FetchAsync));
                else
                    for (int index = 0; index < inputs.Count; index++)
                        await FetchAsync(index);
            }
            finally
            {
                await transfer.CancelAsync();
                try { await Task.WhenAll(probes); }
                catch (OperationCanceledException) when (token.IsCancellationRequested) { }
            }

            async Task FetchAsync(int index)
            {
                var (sources, name) = inputs[index];
                string path = Path.Combine(work, name);
                lock (progressGate)
                {
                    current = index;
                    if (samples[index] is null)
                        Report(index, new(0, null, 0));
                }
                try
                {
                    if (aria is not null)
                        await aria.DownloadAsync(sources, path, job.TransferRoot ?? root, options.Network.ResolvedUserAgent,
                            sample => Report(index, sample), token, http);
                    else
                        await http.DownloadAsync(sources, path, sample => Report(index, sample), token);
                    long length = new FileInfo(path).Length;
                    Report(index, new(length, length, 0));
                }
                catch
                {
                    await transfer.CancelAsync();
                    throw;
                }
            }

            async Task ProbeAsync(int index)
            {
                string path = Path.Combine(work, inputs[index].Name);
                long? verified;
                try { verified = AriaClient.CompletedLength(path); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
                {
                    // A probe is optional. The transfer itself will report unreadable checkpoint errors.
                    return;
                }
                long? size = verified ?? await http.ProbeSizeAsync(inputs[index].Sources, token);
                if (size is > 0)
                    Report(index, new(verified ?? 0, size, 0, Estimated: verified is null), probe: true);
            }

            void Report(int index, TransferProgress sample, bool probe = false)
            {
                lock (progressGate)
                {
                    var previous = samples[index];
                    if (probe && previous?.Total is not null)
                        return;
                    if (probe && previous is not null && sample.Estimated)
                        sample = previous with { Total = sample.Total, Estimated = true };
                    if (previous is not null && sample.Total is null)
                        sample = sample with { Total = previous.Total, Received = Math.Max(sample.Received, previous.Received),
                            Estimated = previous.Estimated };
                    samples[index] = sample;
                    var active = samples[current];
                    string status = active?.ExternalPaused == true ? "已由 Aria2 暂停" :
                        active?.ExternalWaiting == true ? "等待 Aria2 下载" :
                        parallel ? "正在下载音视频…" : $"正在下载音视频（{current + 1}/{inputs.Count}）";
                    update(status, new(samples.Sum(value => value?.Received ?? 0),
                        samples.All(value => value?.Total is > 0) ? samples.Sum(value => value!.Total!.Value) : null,
                        samples.Sum(value => value?.BytesPerSecond ?? 0),
                        Estimated: samples.Any(value => value?.Estimated == true)));
                }
            }
        }
    }
}

