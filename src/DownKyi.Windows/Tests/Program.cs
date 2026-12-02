using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using DownKyi.Windows.Core;

string root = Path.Combine(Path.GetTempPath(), "DownKyi.Windows.Tests-" + Guid.NewGuid().ToString("N"));
Directory.CreateDirectory(root);
try
{
    await Run("Bilibili input, WBI, metadata, login and exact playback", BiliAsync);
    await Run("Account pagination and subtitle/danmaku formats", LibraryAsync);
    await Run("HTTP verified range resume and full restart", RangeAsync);
    await Run("Aria2 authentication, pause, resume and file verification", AriaAsync);
    await Run("Queue concurrency, duplicate detection, pause and restart", QueueAsync);
    await Run("FFmpeg stream copy, output collision protection and mix retry", MediaAsync);
    await Run("Interrupted media publication and file identity", PublicationAsync);
    await Run("MKV text tracks, MP4 sidecars, local tools and attachment retry", TextTracksAsync);
    await Run("Filename templates, settings and toolbox", SettingsAsync);
}
finally { LocalFiles.RemoveWork(root); }

async Task BiliAsync()
{
    Equal(2, BiliInput.Parse("分享 https://m.bilibili.com/video/BV17x411w7KC?p=2。").Page, "page");
    Equal("170001", BiliInput.Parse("AV170001").Value, "av");
    Equal(MediaKind.Cheese, BiliInput.Parse("https://www.bilibili.com/cheese/play/ep3489").Kind, "course");
    Throws<ArgumentException>(() => BiliInput.Parse("https://bilibili.com.example/video/BV17x411w7KC"));
    var signed = BilibiliClient.WbiParameters(new() { ["foo"] = "114", ["bar"] = "514", ["baz"] = "1919810" },
        Fixture.Image, Fixture.Sub, 1702204169);
    Equal("dec3c784d374f1ef5f7a6ff633c23dde", signed["w_rid"], "WBI");
    using var handler = new Fixture();
    using var client = new BilibiliClient(handler);
    var item = await client.SearchAsync("https://b23.tv/example", default);
    Equal("示例视频", item.Title, "title");
    Equal(102L, item.InitialPart, "short-link part");
    Equal("游戏", item.Category, "category");
    Equal("示例简介", item.Summary, "summary");
    Equal(23L, item.UploaderId, "uploader");
    Equal("https", item.Avatar?.Scheme, "avatar");
    Equal(123L, item.Statistics!["播放"], "statistics");
    var episode = await client.SearchAsync("ep17", default);
    Equal(17L, episode.InitialPart, "season selection");
    Equal(100, episode.Parts.Last().Duration, "episode duration");
    var course = await client.SearchAsync("https://www.bilibili.com/cheese/play/ep25", default);
    Equal(25L, course.InitialPart, "course selection");
    Equal(100, course.Parts[0].Duration, "course duration");

    var qr = await client.GetQrAsync(default);
    Equal("fixture", qr.Key, "QR key");
    Equal(0, (await client.PollQrAsync(qr.Key, default)).Code, "QR state");
    Assert(client.IsLoggedIn, "session restored from Bilibili redirect URL");
    using var restored = new BilibiliClient(handler);
    restored.RestoreSession(client.Session());
    Assert(restored.IsLoggedIn, "session round trip");
    client.Logout();
    Assert(!client.IsLoggedIn, "logout");

    var playback = await client.PlaybackAsync(item.Parts[1], 127, default);
    var choice = playback.Default(new());
    Equal(64, choice.Quality, "guest quality");
    Equal(7, choice.Codec, "codec fallback");
    Equal(30280, choice.Audio, "default audio");
    Equal("720p", playback.Tracks(choice).Video.Sources[0].Segments[^1], "matching video");
    Throws<InvalidOperationException>(() => playback.Tracks(choice with { Codec = 13 }));
    using var progressive = JsonDocument.Parse("""{"quality":32,"durl":[{"order":2,"url":"https://media.invalid/2.flv"},{"order":1,"url":"https://media.invalid/1.flv"}]}""");
    var segments = BilibiliClient.ReadPlayback(progressive.RootElement, 64, false);
    Assert(segments.IsProgressive && segments.Default(new()).Quality == 32 &&
        segments.Segments[0][0].AbsolutePath == "/1.flv", "progressive order");
}

async Task LibraryAsync()
{
    using var handler = new Fixture();
    using var client = new BilibiliClient(handler);
    var folders = await client.FavoriteFoldersAsync(default);
    Equal(2, folders.Count, "created and collected folders");
    var first = await client.LibraryAsync(LibrarySection.Favorites, folders[0].Id, 1, null, default);
    Equal("BV17x411w7KC", first.Entries[0].Input, "favorite video");
    Equal(2, first.Next?.Page, "next page");
    var second = await client.LibraryAsync(LibrarySection.Favorites, folders[0].Id, 1, first.Next, default);
    Assert(second.Next is null && second.Entries[0].Input == "av170001", "last page");
    var history = await client.LibraryAsync(LibrarySection.History, null, 1, null, default);
    Assert(history.Next?.ViewAt == 15 && history.Entries[0].Input == "ep17", "history cursor");
    Assert((await client.LibraryAsync(LibrarySection.History, null, 1, history.Next, default)).Next is null, "repeated cursor");

    var item = await client.SearchAsync("BV17x411w7KC", default);
    var subtitles = await client.SubtitlesAsync(item.Parts[0], new(), default);
    Equal(".zh-CN", subtitles[0].Suffix, "subtitle language");
    Equal("1\n00:00:01,250 --> 00:00:02,000\n字幕示例\n\n", Encoding.UTF8.GetString(subtitles[0].Content), "SRT");
    var settings = new DanmakuSettings { CustomResolution = true, Width = 1280, Height = 720 };
    var danmaku = await client.DanmakuAsync(item.Parts[0], settings, new(), default);
    string script = Encoding.UTF8.GetString(danmaku[0].Content);
    Assert(script.Contains("PlayResX: 1280") && script.Contains("0:00:01.00,0:00:05.00") && script.Contains("Hello"), "ASS");
    var filtered = await client.DanmakuAsync(item.Parts[0], settings with { Top = false }, new(), default);
    Assert(!Encoding.UTF8.GetString(filtered[0].Content).Contains("Hello"), "top filter");
    Throws<InvalidDataException>(() => AttachmentFormats.DecodeDanmaku([0x0a, 0x81]));
}

async Task RangeAsync()
{
    string path = Path.Combine(root, "partial");
    var original = Encoding.UTF8.GetBytes("0123456789");
    await File.WriteAllBytesAsync(path, original[..4]);
    File.WriteAllText(path + ".http.json", """{"eTag":"\"v1\"","total":10,"complete":false}""");
    using var handler = new Handler((req, _) =>
    {
        Equal("bytes=4-", req.Headers.Range?.ToString(), "range");
        Equal("\"v1\"", req.Headers.IfRange?.EntityTag?.Tag, "validator");
        var response = new HttpResponseMessage(HttpStatusCode.PartialContent) { Content = new ByteArrayContent(original[4..]) };
        response.Content.Headers.ContentRange = new ContentRangeHeaderValue(4, 9, 10);
        return Task.FromResult(response);
    });
    var url = new Uri("https://media.invalid/part");
    using (var transfer = new HttpTransfer(new(), handler))
        await transfer.DownloadAsync([url], path, _ => { }, default);
    byte[] resumed = await File.ReadAllBytesAsync(path);
    Assert(original.SequenceEqual(resumed), "resumed result");

    await File.WriteAllBytesAsync(path, original[..4]);
    File.WriteAllText(path + ".http.json", """{"eTag":"\"v1\"","total":10,"complete":false}""");
    int requests = 0;
    byte[] changed = "abcdefghij"u8.ToArray();
    using var restart = new Handler((req, _) =>
    {
        if (++requests == 1)
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.RequestedRangeNotSatisfiable));
        Assert(req.Headers.Range is null, "without Range after an invalid offset");
        return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(changed) });
    });
    using (var transfer = new HttpTransfer(new(), restart))
        await transfer.DownloadAsync([url], path, _ => { }, default);
    byte[] full = await File.ReadAllBytesAsync(path);
    Assert(changed.SequenceEqual(full), "full replacement");
}

async Task AriaAsync()
{
    string work = Path.Combine(root, "aria", "test");
    Directory.CreateDirectory(work);
    string path = Path.Combine(work, "example.media");
    string expectedServerDirectory = work;
    string? gid = null;
    string status = "active";
    string[] urls = [];
    var operations = new List<string>();
    using var handler = new Handler(async (request, ct) =>
    {
        Assert(request.Content?.Headers.ContentLength is > 0, "RPC uses fixed-length JSON HTTP bodies");
        using var input = JsonDocument.Parse(await request.Content!.ReadAsStringAsync(ct));
        var call = input.RootElement;
        var values = call.GetProperty("params");
        string method = call.GetProperty("method").GetString()!;
        operations.Add(method);
        Equal("token:fixture", values[0].GetString(), "RPC auth");
        object result;
        switch (method)
        {
            case "aria2.getVersion": result = new { version = "1.37.0" }; break;
            case "aria2.addUri":
                var options = values[2];
                gid = options.GetProperty("gid").GetString();
                urls = values[1].EnumerateArray().Select(element => element.GetString()!).ToArray();
                Equal(expectedServerDirectory, options.GetProperty("dir").GetString(), "RPC server directory");
                Equal(Path.GetFileName(path), options.GetProperty("out").GetString(), "RPC filename");
                result = gid!;
                break;
            case "aria2.forcePause": status = "paused"; result = gid!; break;
            case "aria2.getUris": result = urls.Select(uri => new { uri }).ToArray(); break;
            case "aria2.changeUri":
                Equal("https://media.invalid/refresh", values[4][0].GetString(), "fresh source");
                result = new[] { 1, 1 };
                break;
            case "aria2.unpause":
                await File.WriteAllBytesAsync(path, [1, 2, 3], ct);
                status = "complete"; result = gid!; break;
            case "aria2.tellStatus":
                result = new { status, totalLength = "3", completedLength = status == "complete" ? "3" : "1", downloadSpeed = "1" };
                break;
            case "aria2.removeDownloadResult": result = "OK"; break;
            default: throw new InvalidOperationException(method);
        }
        return Fixture.Json(JsonSerializer.Serialize(new { id = call.GetProperty("id").GetString(), result }));
    });
    using var client = new AriaClient(new(), "fixture", handler);
    Equal("1.37.0", await client.VersionAsync(default), "RPC version");
    using var cancel = new CancellationTokenSource();
    await ThrowsAsync<OperationCanceledException>(() => client.DownloadAsync([new Uri("https://media.invalid/old")], path,
        root, "fixture", _ => cancel.Cancel(), cancel.Token));
    await client.SuspendWorkAsync(work, discard: false);
    await client.DownloadAsync([new Uri("https://media.invalid/refresh")], path, root, "fixture", _ => { }, default);
    Assert(File.Exists(path) && !File.Exists(path + ".aria2-gid"), "local completion");
    Equal(1, operations.Count(method => method == "aria2.addUri"), "resume existing Aria2 task");
    Assert(operations.Contains("aria2.forcePause") && operations.Contains("aria2.unpause"), "pause and resume RPC");

    path = Path.Combine(work, "remote.media");
    await File.WriteAllBytesAsync(path, [1, 2, 3]);
    expectedServerDirectory = "/srv/shared/test";
    var remoteOptions = new AriaSettings(Address: "http://aria.invalid:6800/jsonrpc", SharedDirectory: "/srv/shared");
    using var remote = new AriaClient(remoteOptions, "fixture", handler);
    await remote.DownloadAsync([new Uri("https://media.invalid/remote")], path, Path.GetDirectoryName(work)!,
        "fixture", _ => { }, default);
    Assert(File.Exists(path + ".aria2.json"), "remote shared result verified at local path");
    using var unmapped = new AriaClient(remoteOptions with { SharedDirectory = "" }, "fixture", handler);
    await ThrowsAsync<InvalidOperationException>(() => unmapped.DownloadAsync([new Uri("https://media.invalid/remote")],
        Path.Combine(work, "unmapped.media"), Path.GetDirectoryName(work)!, "fixture", _ => { }, default));
}

async Task QueueAsync()
{
    string store = Path.Combine(root, "queue");
    string target = Path.Combine(root, "queue-output");
    using var fixture = new Fixture { StallCovers = true };
    using var client = new BilibiliClient(fixture);
    var item = Sample(5);
    var settings = new Preferences { Cover = true, Content = MediaContent.Attachments, Concurrency = 2 };
    var queue = new DownloadQueue(store, client, 2, _ => "");
    Equal(5, queue.Add(item, item.Parts, new Dictionary<long, PlaybackSelection>(), settings, target).Added, "enqueue");
    await Until(() => fixture.CoverAttempts >= 2);
    Equal(2, queue.Snapshot().Rows.Count(row => row.State == JobState.Running), "concurrency");
    Equal(5, queue.Add(item, item.Parts, new Dictionary<long, PlaybackSelection>(), settings, target).Duplicates, "active dedup");
    await queue.StopAsync();
    Assert(queue.Snapshot().Rows.All(row => row.State == JobState.Paused), "pause before shutdown");
    var resumed = new DownloadQueue(store, client, 2, _ => "");
    Assert(resumed.Snapshot().Rows.All(row => row.State == JobState.Paused), "restore paused");
    fixture.StallCovers = false;
    resumed.Resume();
    await Until(() => resumed.Snapshot().Rows.Count == 0);
    var history = resumed.Snapshot().History;
    Equal(5, history.Count, "history");
    Assert(history.All(file => File.Exists(file.Path) && file.Playback is null), "attachment outputs on disk without media details");
    var choices = new Dictionary<long, PlaybackSelection>();
    resumed.ClearFinished();
    var duplicates = resumed.Add(item, item.Parts, choices, settings, target);
    Equal(5, duplicates.SavedDuplicates.Count, "history dedup remains after finished tasks are cleared");
    var part = duplicates.SavedDuplicates[0];
    var first = history.Single(file => file.Number == part.Number);
    byte[] original = await File.ReadAllBytesAsync(first.Path);
    fixture.CoverGate = new(TaskCreationOptions.RunContinuationsAsynchronously);
    Equal(1, resumed.Add(item, [part], choices, settings, target, redownload: true).Added, "explicit redownload queues a saved part");
    Equal(1, resumed.Add(item, [part], choices, settings, target, redownload: true).ExistingTasks, "redownload still deduplicates running jobs");
    fixture.CoverGate.SetResult();
    await Until(() => resumed.Snapshot().Rows.Count == 0);
    var repeated = resumed.Snapshot().History.Single(file => !history.Any(previous => previous.Id == file.Id));
    byte[] preserved = await File.ReadAllBytesAsync(first.Path);
    Assert(repeated.Path.EndsWith(" (2).jpg") && original.SequenceEqual(preserved),
        "redownload writes a new copy and preserves the original");
    File.Delete(first.Path);
    File.Delete(repeated.Path);
    Equal(1, resumed.Add(item, [part], choices, settings, target).Added, "missing copies do not require explicit redownload");
    await Until(() => resumed.Snapshot().Rows.Count == 0);
    var filesToKeep = resumed.Snapshot().History.Where(file => File.Exists(file.Path)).ToArray();
    resumed.RemoveHistory();
    Assert(resumed.Snapshot().History.Count == 0 && filesToKeep.All(file => File.Exists(file.Path)), "record removal preserves files");
}

async Task MediaAsync()
{
    string ffmpeg = MediaProcessor.FindFfmpeg() ?? throw new InvalidOperationException(MediaProcessor.MissingFfmpeg);
    string missing = Path.Combine(root, "missing-ffmpeg.exe");
    Equal(ffmpeg, MediaProcessor.FindFfmpeg($"\"{ffmpeg}\""), "explicit FFmpeg path");
    Assert((await MediaProcessor.CheckFfmpegAsync(ffmpeg, default)).StartsWith("ffmpeg version "), "FFmpeg version test");
    Assert(MediaProcessor.FindFfmpeg(missing) is null, "invalid FFmpeg path does not fall back to PATH");
    string store = Path.Combine(root, "mix");
    string path = Path.Combine(root, "mix-target");
    var item = Sample(1);
    var options = new Preferences();
    Guid id = Guid.NewGuid();
    string work = Path.Combine(store, "Transfers", id.ToString("N"));
    Directory.CreateDirectory(work);
    string sample = Path.Combine(work, "segment-0.media");
    await MediaProcessor.RunAsync(ffmpeg, work,
        ["-f", "lavfi", "-i", "color=size=128x96:rate=15:duration=1", "-f", "lavfi", "-i", "sine=frequency=440:duration=1",
         "-c:v", "libx264", "-c:a", "aac", "-f", "mp4"], sample, default);
    string copy = Path.Combine(work, "tool-input.mp4");
    File.Copy(sample, copy);
    string audio = await MediaProcessor.ExportAsync(copy, ToolAction.Audio, new(0, 0, 10, 10), root, default, ffmpeg);
    Assert(new FileInfo(audio).Length > 0, "audio export");
    string video = await MediaProcessor.ExportAsync(copy, ToolAction.Video, new(0, 0, 10, 10), root, default);
    Assert(new FileInfo(video).Length > 0, "video export");
    string delogo = await MediaProcessor.ExportAsync(copy, ToolAction.Delogo, new(10, 12, 30, 24), root, default);
    Assert(new FileInfo(delogo).Length > 0, "delogo");
    var key = new DownloadKey(MediaKind.Video, 1, path.ToUpperInvariant(), new(120, 7, 30280), MediaContent.Both, false, false, false, true);
    var job = new DownloadJob(id, key, item, item.Parts[0], options, null, path);
    var plan = new MuxPlan("mp4", true, true, Segments: 1);
    LocalFiles.Write(Path.Combine(work, MuxPlan.FileName), plan);
    LocalFiles.Write(Path.Combine(store, "queue.json"), new QueueSnapshot([new(job, JobState.Failed)], []));
    await File.WriteAllTextAsync(path, "blocked destination");
    using var client = new BilibiliClient();
    var queue = new DownloadQueue(store, client, 1, _ => "", missing);
    queue.Retry(id);
    await Until(() => queue.Snapshot().Rows[0].State == JobState.Failed);
    Assert(queue.Snapshot().Rows[0].Error?.Contains("FFmpeg 路径", StringComparison.Ordinal) == true, "queue uses the configured FFmpeg path");
    queue.SetFfmpegPath(ffmpeg);
    queue.Retry(id);
    await Until(() => queue.Snapshot().Rows[0].State == JobState.Failed);
    Assert(LocalFiles.Read<MuxPlan>(Path.Combine(work, MuxPlan.FileName))?.Ready == true, "mixed file retained when saving fails");
    File.Delete(sample);
    File.Delete(path);
    Directory.CreateDirectory(path);
    string existing = Path.Combine(path, LocalFiles.SafeName(options.FileName(item, item.Parts[0])) + ".mp4");
    await File.WriteAllTextAsync(existing, "original file");
    var restored = new DownloadQueue(store, client, 1, _ => "");
    restored.Retry(id);
    await Until(() => restored.Snapshot().Rows.Count == 0);
    string saved = restored.Snapshot().History[0].Path;
    Assert(saved.EndsWith(" (2).mp4") && new FileInfo(saved).Length > 100 && !Directory.Exists(work), "publish retry and cleanup");
    Equal("original file", await File.ReadAllTextAsync(existing), "no overwrite");
}

async Task PublicationAsync()
{
    using var fixture = new Fixture();
    using var client = new BilibiliClient(fixture);
    var item = Sample(1);
    var options = new Preferences { Container = MediaContainer.Mkv };
    foreach (string stage in new[] { "moved", "prepared", "recorded", "replacement" })
    {
        string store = Path.Combine(root, stage);
        string directory = Path.Combine(store, "output");
        var job = PendingJob(item, options, directory);
        string work = Path.Combine(store, "Transfers", job.Id.ToString("N"));
        Directory.CreateDirectory(work);
        string source = Path.Combine(work, "output.mkv");
        await File.WriteAllTextAsync(source, "ours");
        string checkpoint = Path.Combine(work, "publish-media.json");
        string name = options.FileName(item, job.Part);
        string final = await LocalFiles.PublishAsync(source, directory, name, checkpoint, default);
        IReadOnlyList<SavedFile> history = [];
        if (stage is "prepared" or "replacement")
        {
            using var record = JsonDocument.Parse(File.ReadAllBytes(checkpoint));
            string temporary = record.RootElement.GetProperty("temporary").GetString()!;
            File.Move(final, temporary);
            if (stage == "replacement")
                await File.WriteAllTextAsync(final, "same");
        }
        if (stage == "recorded")
        {
            File.WriteAllText(Path.Combine(work, "outputs.json"), JsonSerializer.Serialize(new
            {
                paths = new[] { final }, attachments = Array.Empty<string>(), media = final
            }));
            history = [new(Guid.NewGuid(), final, DateTimeOffset.Now, job.Part.Number, null)];
        }
        File.Delete(source);
        LocalFiles.Write(Path.Combine(store, "queue.json"), new QueueSnapshot([new(job, JobState.Running)], history));
        var queue = new DownloadQueue(store, client, 1, _ => "", Path.Combine(store, "missing.exe"));
        var snapshot = queue.Snapshot();
        Equal(0, snapshot.Rows.Count, stage + " recovered and retired without source streams or FFmpeg");
        string restored = snapshot.History.Single().Path;
        Equal("ours", await File.ReadAllTextAsync(restored), stage + " recovered media bytes");
        Assert(!Directory.Exists(work), stage + " clears work after persisting the restored queue");
        if (stage == "replacement")
        {
            Equal("same", await File.ReadAllTextAsync(final), "same-length collision stays intact");
            Assert(restored.EndsWith(" (2).mkv"), "prepared file gets a suffixed name");
        }
    }
    Equal(0, fixture.PlaybackAttempts, "publication restore does not fetch streams");

    string conflict = Path.Combine(root, "moved-replaced");
    Directory.CreateDirectory(conflict);
    string mixed = Path.Combine(conflict, "source.mp4");
    await File.WriteAllTextAsync(mixed, "ours");
    string state = Path.Combine(conflict, "publish.json");
    string moved = await LocalFiles.PublishAsync(mixed, conflict, "result", state, default);
    File.Move(moved, moved + ".replaced");
    await File.WriteAllTextAsync(moved, "same");
    string replaced = await LocalFiles.PublishAsync(mixed, conflict, "result", state, default);
    Assert(replaced != moved && await File.ReadAllTextAsync(moved) == "same", "moves cannot be recovered by filename and size");
}

async Task TextTracksAsync()
{
    string ffmpeg = MediaProcessor.FindFfmpeg() ?? throw new InvalidOperationException(MediaProcessor.MissingFfmpeg);
    var item = Sample(1);
    string sample = Path.Combine(root, "text-track-source.mp4");
    await MediaProcessor.RunAsync(ffmpeg, root,
        ["-f", "lavfi", "-i", "color=size=128x96:rate=15:duration=3", "-f", "lavfi", "-i", "sine=frequency=440:duration=3",
         "-c:v", "libx264", "-c:a", "aac"], sample, default);
    using var fixture = new Fixture();
    using var client = new BilibiliClient(fixture);
    var options = new Preferences(SubtitleFormat: TextExportFormat.Ass, DanmakuFormat: TextExportFormat.Srt,
        EmbedSubtitles: true, EmbedDanmaku: true, TransferDirectory: Path.Combine(root, "custom-transfers"));
    string mkvStore = Path.Combine(root, "text-mkv");
    string mkvDirectory = Path.Combine(mkvStore, "output");
    string missing = Path.Combine(root, "unavailable.exe");
    var queue = new DownloadQueue(mkvStore, client, 1, _ => "", missing);
    fixture.PlaybackGate = new(TaskCreationOptions.RunContinuationsAsynchronously);
    Equal(1, queue.Add(item, item.Parts, new Dictionary<long, PlaybackSelection>(), options, mkvDirectory).Added,
        "missing FFmpeg permits enqueue");
    var job = queue.Snapshot().Rows.Single().Job;
    Equal(MediaContainer.Mkv, job.Options.Container, "new tasks default to MKV");
    Equal(options.TransferDirectory, job.TransferRoot, "new queue persists transfer root");
    Assert(job.Selection is null && queue.Snapshot().Rows.Single().ResolvedSelection is null, "direct download begins without stream details");
    PlaybackSelection? runningSelection = null;
    TransferProgress? nextTrackProgress = null;
    void CaptureRunningSelection()
    {
        var current = queue.Snapshot().Rows.Single();
        if (current is { State: JobState.Running, ResolvedSelection: { } selected })
            runningSelection = selected;
        if (current is { Status: "正在下载音视频（2/2）", Progress: { } progress })
            nextTrackProgress = progress;
    }
    queue.Changed += CaptureRunningSelection;
    string work = queue.WorkDirectory(job.Id);
    Directory.CreateDirectory(work);
    StageDownloadedTrack("video.m4s");
    StageDownloadedTrack("audio.m4s");
    fixture.PlaybackGate.SetResult();
    await Until(() => queue.Snapshot().Rows.Single().State == JobState.Failed);
    queue.Changed -= CaptureRunningSelection;
    var actual = new PlaybackSelection(64, 7, 30280);
    Equal(actual, runningSelection, "direct download reports the selected stream while running");
    Assert(nextTrackProgress is { Received: > 0, Total: null }, "next track keeps bytes from the previous track and leaves the unknown total unset");
    Assert(queue.Snapshot().Rows.Single().Status.StartsWith("混流失败") && File.Exists(Path.Combine(work, "mux.json")),
        "missing FFmpeg leaves downloaded streams available for mix");
    int playbackRequests = fixture.PlaybackAttempts;
    queue = new DownloadQueue(mkvStore, client, 1, _ => "", ffmpeg);
    Equal(actual, queue.Snapshot().Rows.Single().ResolvedSelection, "task retains resolved quality after reopening the queue");
    Equal(work, queue.WorkDirectory(job.Id), "reopened queue uses the original transfer root");
    queue.Retry(job.Id);
    await Until(() => queue.Snapshot().Rows.Count == 0);
    Equal(playbackRequests, fixture.PlaybackAttempts, "mix retry uses local streams");
    string queuePath = Path.Combine(mkvStore, "queue.json");
    var stored = LocalFiles.Read<QueueSnapshot>(queuePath)!;
    var saved = stored.History.Single();
    Equal(new SavedPlayback(MediaContent.Both, actual), saved.Playback, "history persists the resolved streams through a mix retry");
    Equal(0, stored.Rows.Count, "completed task also leaves the persisted queue");
    LocalFiles.Write(queuePath, stored with { Rows = [new(job, JobState.Completed)] });
    var legacy = new DownloadQueue(mkvStore, client, 1, _ => "", ffmpeg);
    Equal(0, legacy.Snapshot().Rows.Count, "older completed rows are removed on startup");
    Equal(saved, legacy.Snapshot().History.Single(), "retiring older completed tasks preserves history");
    string mkv = saved.Path;
    var tracks = await MediaProcessor.ProbeTracksAsync(mkv, ffmpeg, default);
    Equal(2, tracks.Subtitles.Count, "both text tracks embedded");
    Equal("ass", tracks.Subtitles[0].Codec, "ordinary subtitles first");
    Equal("subrip", tracks.Subtitles[1].Codec, "danmaku second");
    string extractedAss = await MediaProcessor.ExportAsync(mkv, ToolAction.Subtitle, new(0, 0, 0, 0),
        root, default, ffmpeg, subtitle: new(tracks.Subtitles[0].Index, TextExportFormat.Ass));
    string extractedSrt = await MediaProcessor.ExportAsync(mkv, ToolAction.Subtitle, new(0, 0, 0, 0),
        root, default, ffmpeg, subtitle: new(tracks.Subtitles[1].Index, TextExportFormat.Srt));
    Assert((await File.ReadAllTextAsync(extractedAss)).Contains("字幕示例") &&
           (await File.ReadAllTextAsync(extractedSrt)).Contains("Hello"), "real FFmpeg subtitle extraction");
    string manual = await MediaProcessor.ExportAsync(mkv, ToolAction.Mux, new(0, 0, 0, 0), root, default, ffmpeg,
        mix: new(MediaContainer.Mp4, null, tracks.Audio.Single().Index, [extractedSrt], [tracks.Subtitles[0]]));
    Assert(manual.EndsWith(".mp4") && (await MediaProcessor.ProbeTracksAsync(manual, ffmpeg, default)).Subtitles.Count == 2,
        "toolbox MP4 mix maps selected source audio, source subtitle and external SRT");

    string mp4Store = Path.Combine(root, "text-mp4");
    string mp4Directory = Path.Combine(mp4Store, "output");
    var mp4Job = PendingJob(item, options with { Container = MediaContainer.Mp4 }, mp4Directory);
    string mp4Work = Path.Combine(mp4Store, "Transfers", mp4Job.Id.ToString("N"));
    Directory.CreateDirectory(mp4Work);
    File.Copy(sample, Path.Combine(mp4Work, "segment-0.media"));
    LocalFiles.Write(Path.Combine(mp4Work, MuxPlan.FileName), new MuxPlan("mp4", true, true, Segments: 1));
    LocalFiles.Write(Path.Combine(mp4Store, "queue.json"), new QueueSnapshot([new(mp4Job, JobState.Running)], []));
    fixture.SecondSubtitle = true;
    fixture.FailSecondSubtitle = true;
    var mp4Queue = new DownloadQueue(mp4Store, client, 1, _ => "", ffmpeg);
    mp4Queue.Resume();
    await Until(() => mp4Queue.Snapshot().Rows.Single().State == JobState.Failed);
    var committed = mp4Queue.Snapshot().History.Select(file => file.Path).ToArray();
    string mp4 = committed.Single(path => path.EndsWith(".mp4"));
    Assert(committed.Any(path => path.EndsWith(".zh-CN.ass")) && committed.Any(path => path.EndsWith(".弹幕.srt")),
        "MP4 saves successful subtitle and danmaku sidecars");
    Equal(0, (await MediaProcessor.ProbeTracksAsync(mp4, ffmpeg, default)).Subtitles.Count, "MP4 keeps new queue text external");
    int firstTrackRequests = fixture.FirstSubtitleAttempts;
    int danmakuRequests = fixture.DanmakuAttempts;
    fixture.FailSecondSubtitle = false;
    File.Delete(Path.Combine(mp4Work, "segment-0.media"));
    File.Delete(Path.Combine(mp4Work, "output.mp4"));
    mp4Queue = new DownloadQueue(mp4Store, client, 1, _ => "", missing);
    mp4Queue.Retry(mp4Job.Id);
    await Until(() => mp4Queue.Snapshot().Rows.Count == 0);
    Assert(mp4Queue.Snapshot().History.Any(file => file.Path.EndsWith(".en-US.ass")), "retry saves missing subtitle language");
    Equal(firstTrackRequests, fixture.FirstSubtitleAttempts, "retry skips saved subtitle body");
    Equal(danmakuRequests, fixture.DanmakuAttempts, "retry skips saved danmaku");
    Equal(playbackRequests, fixture.PlaybackAttempts, "attachment retry does not touch media");

    void StageDownloadedTrack(string file)
    {
        string destination = Path.Combine(work, file);
        File.Copy(sample, destination);
        File.WriteAllText(destination + ".http.json", JsonSerializer.Serialize(new
        {
            total = new FileInfo(destination).Length, complete = true
        }));
    }
}

static DownloadJob PendingJob(MediaItem item, Preferences options, string directory)
{
    var part = item.Parts[0];
    var key = new DownloadKey(part.Kind, part.Cid, directory.ToUpperInvariant(), new(120, 7, 30280), options.Content,
        options.Cover, options.Subtitle, options.Danmaku, options.ConvertFlv, options.Container);
    return new(Guid.NewGuid(), key, item, part, options, null, directory);
}

Task SettingsAsync()
{
    var item = Sample(12);
    var options = new Preferences { Theme = ThemePreference.Dark, PadPartNumber = true, NamePattern = "{title}{partSuffix} {cid}" };
    Equal("示例 - P01 第一集 1", options.FileName(item, item.Parts[0]), "file name fields");
    Equal("_AUX.txt", LocalFiles.SafeName("AUX.txt"), "Windows reserved filename");
    Equal("目录_标题", LocalFiles.SafeName("目录/标题..."), "Windows invalid filename");
    string config = Path.Combine(root, "settings.json");
    LocalFiles.Write(config, options);
    Equal(options, LocalFiles.Read<Preferences>(config), "settings round trip");
    File.WriteAllText(config, """{"theme":2,"network":{"useProxy":true},"comments":{"top":false}}""");
    Equal(new Preferences(Theme: ThemePreference.Dark, Network: new(UseProxy: true), Comments: new(Top: false)),
        LocalFiles.Read<Preferences>(config), "missing settings retain defaults");
    File.WriteAllText(config, """{"directory":"C:\\Downloads","convertFlv":false,"subtitle":true,"danmaku":true}""");
    var legacy = LocalFiles.Read<Preferences>(config)!;
    Assert(legacy is { Container: null, NewJobContainer: MediaContainer.Mkv, ConvertFlv: false,
        SubtitleExport: TextExportFormat.Srt, DanmakuExport: TextExportFormat.Ass }, "legacy download options and new default");
    foreach (var (listen, parse, action) in new[]
    {
        (false, false, ClipboardLinkAction.None), (true, false, ClipboardLinkAction.Fill),
        (false, true, ClipboardLinkAction.Parse), (true, true, ClipboardLinkAction.Parse)
    })
    {
        File.WriteAllText(config, JsonSerializer.Serialize(new { listenClipboard = listen, autoParseClipboard = parse }));
        Equal(action, LocalFiles.Read<Preferences>(config)!.ClipboardAction, "legacy clipboard settings");
        LocalFiles.Write(config, options with { ClipboardAction = action });
        Equal(action, LocalFiles.Read<Preferences>(config)!.ClipboardAction, "clipboard selection round trip");
    }
    Equal("BV17x411w7KC", Toolbox.ConvertId("AV170001"), "AV to BV");
    Equal("av170001", Toolbox.ConvertId("BV17x411w7KC"), "BV to AV");
    Assert(Toolbox.FindSenders("884863d2").Contains(123UL), "CRC sender candidate");
    return Task.CompletedTask;
}

static MediaItem Sample(int count)
{
    var parts = Enumerable.Range(1, count).Select(number =>
        new MediaPart(number, number == 1 ? "第一集" : $"第 {number} 集", number, 20, 170001, "BV17x411w7KC", number, MediaKind.Video)).ToArray();
    return new("示例", new Uri("https://media.invalid/cover.jpg"), parts, 1);
}

static async Task Run(string title, Func<Task> test)
{
    await test();
    Console.WriteLine("PASS " + title);
}

static async Task Until(Func<bool> condition)
{
    using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(12));
    while (!condition())
        await Task.Delay(30, timeout.Token);
}

static void Assert(bool correct, string description)
{
    if (!correct)
        throw new InvalidOperationException(description);
}

static void Equal<T>(T expected, T actual, string description) =>
    Assert(EqualityComparer<T>.Default.Equals(expected, actual), $"{description}: expected {expected}, got {actual}");

static void Throws<T>(Action test) where T : Exception
{
    try { test(); }
    catch (T) { return; }
    throw new InvalidOperationException($"Expected {typeof(T).Name}");
}

static async Task ThrowsAsync<T>(Func<Task> test) where T : Exception
{
    try { await test(); }
    catch (T) { return; }
    throw new InvalidOperationException($"Expected {typeof(T).Name}");
}

sealed class Handler(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> response) : HttpMessageHandler
{
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct) => response(request, ct);
}

sealed class Fixture : HttpMessageHandler
{
    public const string Image = "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png";
    public const string Sub = "https://i0.hdslb.com/bfs/wbi/9392db7c331e4d0b50ce9d8c48d5b168.png";
    private int coverAttempts;
    public int CoverAttempts => Volatile.Read(ref coverAttempts);
    public bool StallCovers { get; set; }
    public TaskCompletionSource? CoverGate { get; set; }
    public TaskCompletionSource? PlaybackGate { get; set; }
    public int PlaybackAttempts { get; private set; }
    public bool SecondSubtitle { get; set; }
    public bool FailSecondSubtitle { get; set; }
    public int FirstSubtitleAttempts { get; private set; }
    public int DanmakuAttempts { get; private set; }

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
    {
        Uri url = request.RequestUri!;
        if (url.Host == "b23.tv")
        {
            var redirect = new HttpResponseMessage(HttpStatusCode.Found);
            redirect.Headers.Location = new Uri("https://www.bilibili.com/video/BV17x411w7KC?p=2");
            return redirect;
        }
        switch (url.AbsolutePath)
        {
            case "/x/web-interface/nav":
                return Json(JsonSerializer.Serialize(new
                {
                    code = 0, data = new { mid = 23, isLogin = true, vipStatus = 0, wbi_img = new { img_url = Image, sub_url = Sub } }
                }));
            case "/x/web-interface/wbi/view":
                return Json("""{"code":0,"data":{"aid":170001,"bvid":"BV17x411w7KC","title":"示例视频","pic":"https://media.invalid/cover.jpg","pages":[{"cid":101,"page":1,"part":"开始","duration":20},{"cid":102,"page":2,"part":"继续","duration":42}],"tname":"游戏","desc":"示例简介","pubdate":1700000000,"owner":{"name":"作者","mid":23,"face":"http://media.invalid/avatar"},"stat":{"view":123,"danmaku":45}}}""");
            case "/pgc/view/web/season":
                return Json("""{"code":0,"result":{"title":"番剧","episodes":[{"id":15,"cid":201,"title":"1"},{"id":17,"cid":202,"title":"2","duration":100000}]}}""");
            case "/pugv/view/web/season":
                return Json("""{"code":0,"data":{"title":"课程","episodes":[{"id":25,"cid":301,"title":"1","duration":100}]}}""");
            case "/x/player/wbi/playurl":
                PlaybackAttempts++;
                if (PlaybackGate is { } gate)
                    await gate.Task.WaitAsync(ct);
                return Json("""{"code":0,"data":{"dash":{"video":[{"id":120,"codecid":12,"base_url":"https://media.invalid/4k"},{"id":74,"codecid":7,"base_url":"https://media.invalid/720p60"},{"id":64,"codecid":7,"base_url":"https://media.invalid/720p"}],"audio":[{"id":30280,"baseUrl":"https://media.invalid/audio"}]}}}""");
            case "/x/passport-login/web/qrcode/generate":
                return Json("""{"code":0,"data":{"url":"https://passport.bilibili.com/login","qrcode_key":"fixture"}}""");
            case "/x/passport-login/web/qrcode/poll":
                return Json("""{"code":0,"data":{"code":0,"url":"https://www.bilibili.com/?SESSDATA=fixture%2Cescape&bili_jct=abc&Expires=3600"}}""");
            case "/x/v3/fav/folder/created/list":
                return Json("""{"code":0,"data":{"has_more":false,"list":[{"id":1,"title":"创建"}]}}""");
            case "/x/v3/fav/folder/collected/list":
                return Json("""{"code":0,"data":{"has_more":false,"list":[{"id":2,"title":"收藏"}]}}""");
            case "/x/v3/fav/resource/list":
                return url.Query.Contains("pn=2")
                    ? Json("""{"code":0,"data":{"has_more":false,"medias":[{"id":170001,"type":2,"title":"第 2 页"}]}}""")
                    : Json("""{"code":0,"data":{"has_more":true,"medias":[{"bvid":"BV17x411w7KC","title":"第 1 页"}]}}""");
            case "/x/web-interface/history/cursor":
                return Json("""{"code":0,"data":{"cursor":{"max":1,"view_at":15,"business":"pgc"},"list":[{"title":"番剧","history":{"epid":17}}]}}""");
            case "/x/player/wbi/v2":
                return SecondSubtitle
                    ? Json("""{"code":0,"data":{"subtitle":{"subtitles":[{"id":1,"lan":"zh-CN","subtitle_url":"https://media.invalid/sub.json"},{"id":2,"lan":"en-US","subtitle_url":"https://media.invalid/sub-en.json"}]}}}""")
                    : Json("""{"code":0,"data":{"subtitle":{"subtitles":[{"lan":"zh-CN","subtitle_url":"https://media.invalid/sub.json"}]}}}""");
            case "/sub.json":
                FirstSubtitleAttempts++;
                return Json("""{"body":[{"from":1.25,"to":2,"content":"字幕示例"}]}""");
            case "/sub-en.json":
                return FailSecondSubtitle ? new(HttpStatusCode.ServiceUnavailable) :
                    Json("""{"body":[{"from":1,"to":2,"content":"Caption"}]}""");
            case "/x/v2/dm/web/seg.so":
                DanmakuAttempts++;
                return new(HttpStatusCode.OK) { Content = new ByteArrayContent([0x0a, 0x0c, 0x10, 0xe8, 0x07, 0x18, 0x05, 0x3a, 0x05, 0x48, 0x65, 0x6c, 0x6c, 0x6f]) };
            case "/cover.jpg":
                Interlocked.Increment(ref coverAttempts);
                if (StallCovers)
                    await Task.Delay(Timeout.Infinite, ct);
                if (CoverGate is { } coverGate)
                    await coverGate.Task.WaitAsync(ct);
                var body = new ByteArrayContent([1, 2, 3]);
                body.Headers.ContentType = new MediaTypeHeaderValue("image/jpeg");
                return new(HttpStatusCode.OK) { Content = body };
            default: throw new InvalidOperationException(url.AbsoluteUri);
        }
    }

    public static HttpResponseMessage Json(string text) =>
        new(HttpStatusCode.OK) { Content = new StringContent(text, Encoding.UTF8, "application/json") };
}
