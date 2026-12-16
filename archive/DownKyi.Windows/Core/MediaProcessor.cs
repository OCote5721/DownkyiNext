using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace DownKyi.Windows.Core;

public sealed record MuxTextTrack(string FileName, string Title, string? Language = null);

public sealed record MuxPlan(string Extension, bool Video, bool Audio, bool Hevc = false, int Segments = 0, bool Ready = false,
    IReadOnlyList<MuxTextTrack>? TextTracks = null)
{
    public const string FileName = "mux.json";
    public string Output(string work) => Path.Combine(work, "output." + Extension);

    public string[] Arguments(string work)
    {
        if (Extension is not ("mkv" or "mp4" or "m4a" or "flv") || Segments is < 0 or > 100000 || !Video && !Audio)
            throw new InvalidDataException("混流配置无效。");
        var args = new List<string>();
        if (Segments > 0)
        {
            var names = Enumerable.Range(0, Segments).Select(index => $"segment-{index}.media").ToList();
            foreach (string name in names)
                Require(work, name);
            if (Segments == 1)
                args.AddRange(["-i", names[0]]);
            else
            {
                File.WriteAllLines(Path.Combine(work, "segments.txt"), names.Select(name => $"file '{name}'"), new UTF8Encoding(false));
                args.AddRange(["-f", "concat", "-safe", "1", "-i", "segments.txt"]);
            }
            if (Video) args.AddRange(["-map", "0:v:0"]);
            if (Audio) args.AddRange(["-map", Video ? "0:a:0?" : "0:a:0"]);
        }
        else
        {
            if (Video)
            {
                Require(work, "video.m4s");
                args.AddRange(["-i", "video.m4s"]);
            }
            if (Audio)
            {
                Require(work, "audio.m4s");
                args.AddRange(["-i", "audio.m4s"]);
            }
            if (Video) args.AddRange(["-map", "0:v:0"]);
            if (Audio) args.AddRange(["-map", Video ? "1:a:0" : "0:a:0"]);
        }
        if (TextTracks is { Count: > 0 } tracks)
        {
            int firstInput = Segments > 0 || !Video || !Audio ? 1 : 2;
            int firstMap = args.IndexOf("-map");
            for (int index = 0; index < tracks.Count; index++)
            {
                var track = tracks[index];
                if (Path.GetFileName(track.FileName) != track.FileName ||
                    Path.GetExtension(track.FileName) is not (".ass" or ".srt"))
                    throw new InvalidDataException("字幕轨配置无效。");
                Require(work, track.FileName);
                args.InsertRange(firstMap + index * 2, ["-i", track.FileName]);
                args.AddRange(["-map", FormattableString.Invariant($"{firstInput + index}:s:0"),
                    FormattableString.Invariant($"-metadata:s:s:{index}"), "title=" + track.Title]);
                if (track.Language is { Length: > 0 } language)
                    args.AddRange([FormattableString.Invariant($"-metadata:s:s:{index}"), "language=" + language]);
            }
            if (Extension == "mp4")
                args.AddRange(["-c", "copy", "-c:s", "mov_text"]);
            else
                args.AddRange(["-c", "copy"]);
        }
        else
            args.AddRange(["-c", "copy"]);
        if (Video && Hevc && Extension == "mp4")
            args.AddRange(["-tag:v", "hvc1"]);
        return args.ToArray();
    }

    private static void Require(string directory, string name)
    {
        if (new FileInfo(Path.Combine(directory, name)) is not { Exists: true, Length: > 0 })
            throw new IOException($"找不到完整的已下载文件 {name}。");
    }
}

public enum ToolAction { Audio, Video, Delogo, Mux, Subtitle }
public sealed record VideoRegion(int X, int Y, int Width, int Height);
public sealed record LocalMediaTrack(int Index, string Codec, string? Language = null, string? Title = null)
{
    public bool IsText => Codec is "ass" or "ssa" or "subrip" or "srt" or "webvtt" or "text" or "mov_text";
    internal bool CopiesToMkv => Codec is "ass" or "ssa" or "subrip" or "srt" or "webvtt" or "text" or
        "hdmv_pgs_subtitle" or "dvd_subtitle" or "dvb_subtitle";
    public bool CanMux(MediaContainer container) => IsText || container == MediaContainer.Mkv && CopiesToMkv;
    public string Label => string.Join(" · ", new[] { $"#{Index} ({Codec})", Title, Language }.Where(value => !string.IsNullOrWhiteSpace(value)));
}
public sealed record LocalMediaTracks(IReadOnlyList<LocalMediaTrack> Audio, IReadOnlyList<LocalMediaTrack> Subtitles);
public sealed record MediaMixOptions(MediaContainer Container, string? AudioSource, int? AudioIndex,
    IReadOnlyList<string> SubtitleFiles, IReadOnlyList<LocalMediaTrack> SourceSubtitles);
public sealed record SubtitleExtraction(int Index, TextExportFormat Format);

public static class MediaProcessor
{
    public const string MissingFfmpeg = "找不到 FFmpeg。请在「设置 → 视频」选择 ffmpeg.exe，或将 FFmpeg 加入 PATH。";

    public static string? FindFfmpeg(string? configuredPath = null)
    {
        string explicitPath = configuredPath?.Trim().Trim('"') ?? "";
        if (explicitPath.Length != 0)
            return Path.IsPathFullyQualified(explicitPath) && File.Exists(explicitPath) ? explicitPath : null;
        string executable = OperatingSystem.IsWindows() ? "ffmpeg.exe" : "ffmpeg";
        return FindTool(executable);
    }

    private static string? FindTool(string executable)
    {
        string local = Path.Combine(AppContext.BaseDirectory, "tools", executable);
        if (File.Exists(local))
            return local;
        foreach (string path in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
        {
            string directory = path.Trim().Trim('"');
            if (!Path.IsPathFullyQualified(directory))
                continue;
            string candidate = Path.Combine(directory, executable);
            if (File.Exists(candidate))
                return candidate;
        }
        return null;
    }

    internal static string RequireFfmpeg(string? configuredPath) => FindFfmpeg(configuredPath)
        ?? throw new InvalidOperationException(string.IsNullOrWhiteSpace(configuredPath)
            ? MissingFfmpeg : "设置中的 FFmpeg 路径不可用。请重新选择 ffmpeg.exe，或清空路径以自动检测。");

    public static async Task<string> CheckFfmpegAsync(string? configuredPath, CancellationToken ct)
    {
        string executable = RequireFfmpeg(configuredPath);
        var (code, output, error) = await CaptureAsync(executable, ["-version"], ct);
        string version = output.Split('\n', 2)[0].Trim();
        if (code != 0 || !version.StartsWith("ffmpeg version ", StringComparison.OrdinalIgnoreCase))
            throw new IOException("指定的程序未返回 FFmpeg 版本。 " + error.Trim());
        return version;
    }

    public static async Task<LocalMediaTracks> ProbeTracksAsync(string source, string? ffmpegPath, CancellationToken ct)
    {
        string ffmpeg = RequireFfmpeg(ffmpegPath);
        string name = OperatingSystem.IsWindows() ? "ffprobe.exe" : "ffprobe";
        string companion = Path.Combine(Path.GetDirectoryName(ffmpeg)!, name);
        string? ffprobe = File.Exists(companion) ? companion : FindTool(name);
        var audio = new List<LocalMediaTrack>();
        var subtitles = new List<LocalMediaTrack>();
        if (ffprobe is not null)
        {
            var (code, output, error) = await CaptureAsync(ffprobe, ["-v", "error", "-show_entries",
                "stream=index,codec_type,codec_name:stream_tags=title,language,handler_name", "-of", "json", source], ct);
            if (code != 0)
                throw new IOException("无法读取媒体轨。 " + error.Trim());
            using var json = JsonDocument.Parse(output);
            foreach (var stream in json.RootElement.Get("streams").Items())
            {
                if (stream.Long("index") is not { } index || index is < 0 or > int.MaxValue || stream.Text("codec_name") is not { } codec)
                    continue;
                var tags = stream.Get("tags");
                Add(stream.Text("codec_type"), new((int)index, codec, tags.Text("language"), tags.Text("title", "handler_name")));
            }
        }
        else
        {
            // FFmpeg lists input streams even without an output file.
            var (_, _, log) = await CaptureAsync(ffmpeg, ["-hide_banner", "-nostdin", "-i", source], ct);
            if (!log.Contains("Input #0,", StringComparison.Ordinal))
                throw new IOException("无法读取媒体轨。 " + log.Trim());
            foreach (Match stream in Regex.Matches(log,
                @"Stream #0:(\d+)(?:\[[^\]]*\])?(?:\(([^)]*)\))?: (Audio|Subtitle): ([\w-]+)", RegexOptions.CultureInvariant))
                if (int.TryParse(stream.Groups[1].Value, out int index))
                    Add(stream.Groups[3].Value.ToLowerInvariant(), new(index, stream.Groups[4].Value, stream.Groups[2].Value));
        }
        return new(audio, subtitles);

        void Add(string? type, LocalMediaTrack track)
        {
            if (type == "audio") audio.Add(track);
            if (type == "subtitle") subtitles.Add(track);
        }
    }

    private static async Task<(int ExitCode, string Output, string Error)> CaptureAsync(string executable,
        IEnumerable<string> arguments, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        var start = new ProcessStartInfo(executable)
        {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
        };
        foreach (string argument in arguments)
            start.ArgumentList.Add(argument);
        using var process = Process.Start(start) ?? throw new IOException("无法启动 " + Path.GetFileName(executable));
        Task<string> output = process.StandardOutput.ReadToEndAsync();
        Task<string> error = process.StandardError.ReadToEndAsync();
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(15));
        try { await process.WaitForExitAsync(timeout.Token); }
        catch (OperationCanceledException)
        {
            try { if (!process.HasExited) process.Kill(entireProcessTree: true); }
            catch (InvalidOperationException) { }
            await process.WaitForExitAsync();
            await Task.WhenAll(output, error);
            ct.ThrowIfCancellationRequested();
            throw new TimeoutException(Path.GetFileName(executable) + " 响应超时。");
        }
        return (process.ExitCode, await output, await error);
    }

    public static async Task RunAsync(string executable, string workingDirectory, IEnumerable<string> arguments,
        string output, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        var start = new ProcessStartInfo
        {
            FileName = executable, WorkingDirectory = workingDirectory, UseShellExecute = false,
            CreateNoWindow = true, RedirectStandardError = true
        };
        foreach (string argument in new[] { "-hide_banner", "-nostdin", "-y", "-loglevel", "error" }.Concat(arguments).Append(output))
            start.ArgumentList.Add(argument);
        using var process = Process.Start(start) ?? throw new IOException("无法启动 FFmpeg。");
        var stderr = process.StandardError.ReadToEndAsync();
        try { await process.WaitForExitAsync(ct); }
        catch (OperationCanceledException)
        {
            if (!process.HasExited)
            {
                try { process.Kill(entireProcessTree: true); } catch (InvalidOperationException) { }
            }
            await process.WaitForExitAsync();
            await stderr;
            File.Delete(output);
            throw;
        }
        string log = await stderr;
        if (process.ExitCode != 0 || new FileInfo(output) is not { Exists: true, Length: > 0 })
        {
            File.Delete(output);
            throw new IOException($"FFmpeg 处理失败（退出码 {process.ExitCode}）。\n{log.Trim()[..Math.Min(3000, log.Trim().Length)]}");
        }
    }

    public static async Task<string> ExportAsync(string source, ToolAction action, VideoRegion region,
        string workRoot, CancellationToken ct, string? ffmpegPath = null, MediaMixOptions? mix = null, SubtitleExtraction? subtitle = null)
    {
        string exe = RequireFfmpeg(ffmpegPath);
        string work = Path.Combine(workRoot, "tool-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(work);
        try
        {
            string extension = action == ToolAction.Audio ? "m4a" : "mp4";
            var args = new List<string> { "-i", source };
            switch (action)
            {
                case ToolAction.Audio: args.AddRange(["-map", "0:a:0", "-c", "copy"]); break;
                case ToolAction.Video: args.AddRange(["-map", "0:v:0", "-c", "copy"]); break;
                case ToolAction.Mux:
                    if (mix is null)
                        throw new ArgumentException("请选择混流设置。");
                    extension = mix.Container == MediaContainer.Mkv ? "mkv" : "mp4";
                    AddMuxArguments(args, mix);
                    break;
                case ToolAction.Subtitle:
                    if (subtitle is not { Index: >= 0, Format: not TextExportFormat.None })
                        throw new ArgumentException("请选择字幕轨和导出格式。");
                    extension = subtitle.Format.Extension();
                    args.AddRange(["-map", FormattableString.Invariant($"0:{subtitle.Index}"), "-c:s", extension]);
                    break;
                case ToolAction.Delogo:
                    if (region.X < 0 || region.Y < 0 || region.Width < 2 || region.Height < 2)
                        throw new ArgumentException("请输入有效的水印区域。");
                    string filter = FormattableString.Invariant($"delogo=x={region.X}:y={region.Y}:w={region.Width}:h={region.Height}");
                    args.AddRange(["-map", "0:v:0", "-map", "0:a:0?", "-vf", filter, "-c:v", "libx264", "-c:a", "copy"]);
                    break;
                default: throw new ArgumentOutOfRangeException(nameof(action));
            }
            string output = Path.Combine(work, "output." + extension);
            await RunAsync(exe, work, args, output, ct);
            return await LocalFiles.PublishAsync(output, Path.GetDirectoryName(source)!,
                Path.GetFileNameWithoutExtension(source) + " - " + ToolLabel(action), Path.Combine(work, "publish.json"), ct);
        }
        finally
        {
            LocalFiles.CleanPublication(Path.GetDirectoryName(source)!, Path.Combine(work, "publish.json"));
            LocalFiles.RemoveWork(work);
        }
    }

    private static void AddMuxArguments(List<string> args, MediaMixOptions mix)
    {
        var maps = new List<string> { "-map", "0:v:0" };
        if (mix.AudioSource is { } audio)
        {
            args.AddRange(["-i", audio]);
            maps.AddRange(["-map", "1:a:0"]);
        }
        else
            maps.AddRange(["-map", mix.AudioIndex is { } index ? FormattableString.Invariant($"0:{index}") : "0:a?"]);
        foreach (var track in mix.SourceSubtitles)
        {
            if (!track.CanMux(mix.Container))
                throw new ArgumentException("所选原字幕轨与目标封装格式不兼容。");
            maps.AddRange(["-map", FormattableString.Invariant($"0:{track.Index}")]);
        }
        int input = mix.AudioSource is null ? 1 : 2;
        foreach (string file in mix.SubtitleFiles)
        {
            string ext = Path.GetExtension(file).ToLowerInvariant();
            if (ext != ".srt" && (ext != ".ass" || mix.Container == MediaContainer.Mp4))
                throw new ArgumentException("MP4 混流支持 SRT 字幕文件，MKV 支持 ASS 和 SRT 字幕文件。");
            args.AddRange(["-i", file]);
            maps.AddRange(["-map", FormattableString.Invariant($"{input++}:s:0")]);
        }
        args.AddRange(maps);
        args.AddRange(["-c", "copy"]);
        if (mix.Container == MediaContainer.Mp4 && (mix.SourceSubtitles.Count + mix.SubtitleFiles.Count > 0))
            args.AddRange(["-c:s", "mov_text"]);
        if (mix.Container == MediaContainer.Mkv)
            for (int index = 0; index < mix.SourceSubtitles.Count; index++)
                if (!mix.SourceSubtitles[index].CopiesToMkv)
                    args.AddRange([FormattableString.Invariant($"-c:s:{index}"), "srt"]);
    }

    public static string ToolLabel(ToolAction action) => action switch
    {
        ToolAction.Audio => "提取音频", ToolAction.Video => "提取视频", ToolAction.Delogo => "淡化水印",
        ToolAction.Mux => "混流", ToolAction.Subtitle => "提取字幕",
        _ => throw new ArgumentOutOfRangeException(nameof(action))
    };
}
