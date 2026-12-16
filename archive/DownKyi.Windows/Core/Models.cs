using System.Globalization;
using System.Net;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace DownKyi.Windows.Core;

public enum ThemePreference { System, Light, Dark }
public enum MediaKind { Video, Bangumi, Cheese }
public enum MediaContent { Both, Video, Audio, Attachments }
public enum MediaContainer { Mkv, Mp4 }
public enum TextExportFormat { None, Ass, Srt }
public enum ParseScope { Selected, Section, All }
public enum ClipboardLinkAction { None, Fill, Parse }
public enum HistorySort { Recent, PartNumber, Name }
public enum LibrarySection { Favorites, Follows, Later, History, Space }

public sealed record MediaPart(long Id, string Title, int Number, int? Duration, long? Aid,
    string? Bvid, long Cid, MediaKind Kind, int Section = 0, Uri? Cover = null, DateTimeOffset? Published = null);

public sealed record MediaItem(string Title, Uri? Cover, IReadOnlyList<MediaPart> Parts, long InitialPart,
    DateTimeOffset? Published = null, string? Uploader = null, long? UploaderId = null,
    Uri? Avatar = null, string? Category = null, string? Summary = null,
    IReadOnlyDictionary<string, long>? Statistics = null);

public sealed record StreamChoice(int Quality = 120, int Codec = 7, int Audio = 30280);
public sealed record PlaybackSelection(int Quality, int? Codec, int? Audio, bool Progressive = false);
public sealed record MediaTrack(int Quality, int? Codec, long Bandwidth, IReadOnlyList<Uri> Sources);
public sealed record Playback(
    IReadOnlyList<MediaTrack> Video, IReadOnlyList<MediaTrack> Audio,
    IReadOnlyList<IReadOnlyList<Uri>> Segments, int ProgressiveQuality)
{
    public bool IsProgressive => Segments.Count > 0;

    public PlaybackSelection Default(StreamChoice choice)
    {
        if (IsProgressive)
            return new(ProgressiveQuality, null, null, true);

        var available = Video.Select(track => track.Quality).Distinct().OrderDescending().ToArray();
        int quality = available.FirstOrDefault(value => value <= choice.Quality, available.LastOrDefault());
        var codecs = Codecs(quality);
        int? codec = PreferredCodec(codecs, choice.Codec);
        int? audio = Audio.Count == 0 ? null : Prefer(Audio.Select(track => track.Quality), choice.Audio, MediaLabels.AudioOrder);
        return new(quality, codec, audio);
    }

    public IReadOnlyList<int?> Codecs(int quality) => Video.Where(track => track.Quality == quality)
        .Select(track => track.Codec).Distinct().ToArray();

    public static int? PreferredCodec(IReadOnlyList<int?> available, int? requested) =>
        available.Contains(requested) ? requested :
        available.Where(codec => codec < requested).Max() ?? available.FirstOrDefault();

    public (MediaTrack Video, MediaTrack? Audio) Tracks(PlaybackSelection selection)
    {
        if (selection.Progressive || IsProgressive)
            throw new InvalidOperationException("所选播放流已变化，请重新解析分集。");
        var video = Video.FirstOrDefault(track => track.Quality == selection.Quality && track.Codec == selection.Codec);
        var audio = Audio.FirstOrDefault(track => track.Quality == selection.Audio);
        if (video is null || (selection.Audio is not null && audio is null))
            throw new InvalidOperationException("B 站已不再提供所选画质、编码或音质，请重新解析分集。");
        return (video, audio);
    }

    private static int Prefer(IEnumerable<int> values, int requested, IReadOnlyList<int> order)
    {
        var available = values.ToHashSet();
        if (available.Contains(requested))
            return requested;

        int position = Array.IndexOf(order.ToArray(), requested);
        foreach (int candidate in order.Skip(Math.Max(0, position + 1)))
            if (available.Contains(candidate))
                return candidate;
        foreach (int candidate in order)
            if (available.Contains(candidate))
                return candidate;
        return available.DefaultIfEmpty(requested).Max();
    }
}

public static class MediaLabels
{
    public static readonly int[] QualityOrder = [127, 126, 125, 120, 116, 112, 80, 74, 64, 32, 16];
    public static readonly int[] AudioOrder = [30251, 30250, 30280, 30232, 30216];
    public static string Quality(int value) => value switch
    {
        127 => "超高清 8K", 126 => "杜比视界", 125 => "HDR 真彩", 120 => "4K 超清",
        116 => "1080P 60帧", 112 => "1080P 高码率", 80 => "1080P 高清",
        74 => "720P 60帧", 64 => "720P 高清", 32 => "480P 清晰", 16 => "360P 流畅",
        _ => $"画质 {value}"
    };
    public static string Audio(int value) => value switch
    {
        30216 => "低质量", 30232 => "中质量", 30280 => "高质量",
        30250 => "Dolby Atmos", 30251 => "Hi-Res 无损", _ => $"音质 {value}"
    };
    public static string Codec(int? value) => value switch
    {
        7 => "H.264/AVC", 12 => "H.265/HEVC", 13 => "AV1",
        null => "源编码", _ => $"编码 {value}"
    };
}

public sealed record NetworkSettings(string UserAgent = "", bool UseProxy = false, string ProxyHost = "", int ProxyPort = 8080)
{
    public string ResolvedUserAgent => string.IsNullOrWhiteSpace(UserAgent) || UserAgent.Any(char.IsControl)
        ? BilibiliClient.DefaultUserAgent : UserAgent.Trim();

    public WebProxy? CreateProxy()
    {
        if (!UseProxy)
            return null;
        string host = ProxyHost.Trim();
        if (Uri.CheckHostName(host) == UriHostNameType.Unknown || ProxyPort is < 1 or > 65535)
            throw new InvalidOperationException("请在「设置 → 网络」填写有效的 HTTP 代理地址和端口。");
        return new WebProxy(new UriBuilder("http", host, ProxyPort).Uri);
    }
}

public sealed record AriaSettings(bool Enabled = false, string Address = "http://127.0.0.1:6800/jsonrpc",
    string SharedDirectory = "", int Split = 5, int SpeedKiB = 0, string Allocation = "none", string Proxy = "");

public sealed record DanmakuSettings(bool Top = true, bool Bottom = true, bool Scrolling = true,
    bool CustomResolution = false, int Width = 1920, int Height = 1080, string Font = "Microsoft YaHei",
    int FontSize = 50, int Rows = 0, bool AvoidOverlap = true);

// Constructor defaults are also used when old JSON omits a setting.
public sealed record Preferences(
    ThemePreference Theme = ThemePreference.System,
    bool ListenClipboard = false,
    bool AutoParseClipboard = false,
    bool AutoParseStreams = false,
    bool AutoDownload = false,
    bool QuitWhenDone = false,
    ParseScope ParseScope = default,
    HistorySort HistorySort = default,
    int Concurrency = 3,
    StreamChoice Choice = null!,
    MediaContent Content = default,
    string Directory = "",
    bool KeepDirectory = true,
    bool ConvertFlv = true,
    string NamePattern = Preferences.DefaultNamePattern,
    bool PadPartNumber = false,
    string DateFormat = "yyyy-MM-dd",
    bool Cover = false,
    bool Subtitle = false,
    bool Danmaku = false,
    NetworkSettings Network = null!,
    AriaSettings Aria = null!,
    DanmakuSettings Comments = null!,
    string FfmpegPath = "",
    MediaContainer? Container = null,
    TextExportFormat? SubtitleFormat = null,
    TextExportFormat? DanmakuFormat = null,
    bool EmbedSubtitles = false,
    bool EmbedDanmaku = false,
    string TransferDirectory = "")
{
    public const string DefaultNamePattern = "[{id}] {title}{partSuffix}";
    public StreamChoice Choice { get; init; } = Choice ?? new();
    public NetworkSettings Network { get; init; } = Network ?? new();
    public AriaSettings Aria { get; init; } = Aria ?? new();
    public DanmakuSettings Comments { get; init; } = Comments ?? new();
    // Retain the existing JSON fields for profiles shared with older builds.
    [JsonIgnore]
    public ClipboardLinkAction ClipboardAction
    {
        get => AutoParseClipboard ? ClipboardLinkAction.Parse : ListenClipboard ? ClipboardLinkAction.Fill : ClipboardLinkAction.None;
        init
        {
            ListenClipboard = value == ClipboardLinkAction.Fill;
            AutoParseClipboard = value == ClipboardLinkAction.Parse;
        }
    }
    public MediaContainer NewJobContainer => Container ?? MediaContainer.Mkv;
    public TextExportFormat SubtitleExport => SubtitleFormat ?? (Subtitle ? TextExportFormat.Srt : TextExportFormat.None);
    public TextExportFormat DanmakuExport => DanmakuFormat ?? (Danmaku ? TextExportFormat.Ass : TextExportFormat.None);
    public bool HasAttachments => Cover || SubtitleExport != TextExportFormat.None || DanmakuExport != TextExportFormat.None;
    public bool MuxSubtitles => CanEmbedText && EmbedSubtitles && SubtitleExport != TextExportFormat.None;
    public bool MuxDanmaku => CanEmbedText && EmbedDanmaku && DanmakuExport != TextExportFormat.None;
    private bool CanEmbedText => Container == MediaContainer.Mkv && Content is MediaContent.Both or MediaContent.Video;

    public string FileName(MediaItem item, MediaPart part)
    {
        string index = PadPartNumber
            ? part.Number.ToString($"D{item.Parts.Max(row => row.Number).ToString(CultureInfo.InvariantCulture).Length}", CultureInfo.InvariantCulture)
            : part.Number.ToString(CultureInfo.InvariantCulture);
        string title = string.IsNullOrWhiteSpace(part.Title) ? $"第 {part.Number} 集" : part.Title;
        string date;
        try { date = (part.Published ?? item.Published)?.ToLocalTime().ToString(DateFormat, CultureInfo.InvariantCulture) ?? ""; }
        catch (FormatException) { date = (part.Published ?? item.Published)?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) ?? ""; }
        var values = new Dictionary<string, string>
        {
            ["id"] = part.Kind == MediaKind.Video ? part.Bvid ?? $"av{part.Aid}" : $"ep{part.Id}",
            ["title"] = item.Title, ["partSuffix"] = item.Parts.Count == 1 ? "" : $" - P{index} {title}",
            ["part"] = title, ["number"] = index, ["av"] = part.Aid?.ToString() ?? "",
            ["bv"] = part.Bvid ?? "", ["cid"] = part.Cid.ToString(), ["uploader"] = item.Uploader ?? "", ["date"] = date
        };
        string pattern = string.IsNullOrWhiteSpace(NamePattern) ? DefaultNamePattern : NamePattern;
        return Regex.Replace(pattern, @"\{([A-Za-z]+)\}", match => values.GetValueOrDefault(match.Groups[1].Value, match.Value));
    }
}

public sealed record LibraryEntry(string Title, string Input);
public sealed record LibraryFolder(long Id, string Title);
public sealed record LibraryToken(int Page = 1, long Max = 0, long ViewAt = 0, string Business = "");
public sealed record LibraryPage(IReadOnlyList<LibraryEntry> Entries, LibraryToken? Next);
public sealed record QrLogin(string Url, string Key);
public sealed record QrResult(int Code, string Message);
public sealed record Attachment(string Suffix, string Extension, byte[] Content, string? TrackId = null, string? Language = null);
