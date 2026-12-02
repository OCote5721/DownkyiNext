using System.Globalization;
using System.Text;
using System.Text.Json;

namespace DownKyi.Windows.Core;

public sealed partial class BilibiliClient
{
    public async Task<Attachment> CoverAsync(Uri cover, NetworkSettings network, CancellationToken ct)
    {
        var file = await FetchAsync(cover, ct, network);
        string extension = file.Type switch
        {
            "image/jpeg" => "jpg", "image/png" => "png", "image/webp" => "webp",
            "image/avif" => "avif", "image/gif" => "gif",
            _ => throw new InvalidOperationException("B 站未返回可识别的封面文件。")
        };
        if (file.Content.Length == 0)
            throw new InvalidOperationException("B 站返回了空封面。");
        return new("", extension, file.Content);
    }

    public async Task<IReadOnlyList<Attachment>> SubtitlesAsync(MediaPart part, NetworkSettings network, CancellationToken ct)
    {
        var batch = await SubtitleBatchAsync(part, TextExportFormat.Srt, network, ct);
        if (batch.Errors.Count > 0)
            throw new IOException(string.Join("\n", batch.Errors));
        return batch.Tracks;
    }

    internal sealed record SubtitleBatch(List<Attachment> Tracks, List<string> Errors);

    internal async Task<SubtitleBatch> SubtitleBatchAsync(MediaPart part, TextExportFormat format, NetworkSettings network,
        CancellationToken ct, IReadOnlySet<string>? saved = null, string? cache = null)
    {
        Dictionary<string, string> query = new() { ["cid"] = Number(part.Cid) };
        if (part.Aid is { } aid)
            query["avid"] = Number(aid);
        if (part.Bvid is not null)
            query["bvid"] = part.Bvid;
        var metadata = await ValueAsync("/x/player/wbi/v2", query, ct, signed: true, network: network);
        var result = new SubtitleBatch([], []);
        var occurrences = new Dictionary<string, int>();
        foreach (var track in metadata.Get("subtitle").Get("subtitles").Items())
        {
            ct.ThrowIfCancellationRequested();
            string language = track.Text("lan") ?? "字幕";
            int occurrence = occurrences[language] = occurrences.GetValueOrDefault(language) + 1;
            string? remoteId = track.Text("id_str", "idStr", "id") ?? track.Long("id")?.ToString(CultureInfo.InvariantCulture);
            string id = remoteId is null ? $"language:{language}:{occurrence}" : "id:" + remoteId;
            if (saved?.Contains(id) == true)
                continue;
            try
            {
                string extension = format.Extension();
                string? path = cache is null ? null : Path.Combine(cache, "subtitle-" + TrackFileId(id) + "." + extension);
                byte[] content;
                if (path is not null && File.Exists(path))
                    content = await File.ReadAllBytesAsync(path, ct);
                else
                {
                    var url = SecureUrl(track.Text("subtitle_url", "subtitleUrl")) ?? throw new IOException("字幕链接无效。");
                    var data = await FetchAsync(url, ct, network);
                    using var document = JsonDocument.Parse(data.Content);
                    if (document.RootElement.Get("body").ValueKind != JsonValueKind.Array)
                        throw new IOException("B 站未返回可识别的字幕。");
                    string caption = format == TextExportFormat.Ass
                        ? AttachmentFormats.Ass(document.RootElement) : AttachmentFormats.Srt(document.RootElement);
                    content = Encoding.UTF8.GetBytes(caption);
                    if (path is not null)
                        LocalFiles.WriteBytes(path, content);
                }
                if (content.Length > 0)
                    result.Tracks.Add(new("." + language, extension, content, id, language));
            }
            catch (Exception error) when (!ct.IsCancellationRequested) { result.Errors.Add(language + " · " + error.Message); }
        }
        return result;
    }

    internal static string TrackFileId(string id) =>
        Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(id)));

    public async Task<IReadOnlyList<Attachment>> DanmakuAsync(MediaPart part, DanmakuSettings settings, NetworkSettings network,
        CancellationToken ct, TextExportFormat format = TextExportFormat.Ass)
    {
        int count = (Math.Clamp(part.Duration ?? 1, 1, 86400) + 359) / 360;
        var comments = new List<DanmakuComment>();
        for (int index = 1; index <= count; index++)
        {
            string query = QueryString(new() { ["type"] = "1", ["oid"] = Number(part.Cid),
                ["pid"] = Number(part.Aid ?? 0), ["segment_index"] = Number(index) });
            var data = await FetchAsync(new Uri("https://api.bilibili.com/x/v2/dm/web/seg.so?" + query), ct, network);
            comments.AddRange(AttachmentFormats.DecodeDanmaku(data.Content));
        }
        if (comments.Count == 0)
            return [];
        string text = format == TextExportFormat.Srt ? AttachmentFormats.Srt(comments, settings) : AttachmentFormats.Ass(comments, settings);
        return text.Length == 0 ? [] : [new(".弹幕", format.Extension(), Encoding.UTF8.GetBytes(text))];
    }
}

public sealed record DanmakuComment(int Time, int Mode, int Color, string Text);

public static class AttachmentFormats
{
    internal static string Extension(this TextExportFormat format) => format switch
    {
        TextExportFormat.Ass => "ass", TextExportFormat.Srt => "srt",
        _ => throw new ArgumentOutOfRangeException(nameof(format))
    };

    private static IEnumerable<(double Start, double End, string Text)> Captions(JsonElement document)
    {
        foreach (var row in document.Get("body").Items())
        {
            if (row.Get("from") is not { ValueKind: JsonValueKind.Number } from || !from.TryGetDouble(out double start) ||
                row.Get("to") is not { ValueKind: JsonValueKind.Number } to || !to.TryGetDouble(out double end) ||
                !double.IsFinite(start) || !double.IsFinite(end) || start < 0 || end <= start || end >= 1_000_000_000)
                continue;
            yield return (start, end, row.Text("content") ?? "");
        }
    }

    public static string Srt(JsonElement document) => Srt(Captions(document));

    public static string Srt(IEnumerable<DanmakuComment> comments, DanmakuSettings settings) =>
        Srt(comments.Where(comment => IsVisible(comment, settings)).OrderBy(comment => comment.Time)
            .Select(comment => (comment.Time / 1000d, comment.Time / 1000d + 4, comment.Text)));

    private static string Srt(IEnumerable<(double Start, double End, string Text)> lines)
    {
        var output = new StringBuilder();
        int index = 0;
        foreach (var (start, end, text) in lines)
            output.Append(CultureInfo.InvariantCulture, $"{++index}\n{SrtTime(start)} --> {SrtTime(end)}\n{text}\n\n");
        return output.ToString();
    }

    public static string Ass(JsonElement document)
    {
        var lines = Captions(document).ToArray();
        if (lines.Length == 0)
            return "";
        int size = document.Get("font_size").AsDouble() is >= 10 and <= 120 and { } fontSize ? (int)fontSize : 48;
        double backgroundOpacity = Math.Clamp(document.Get("background_alpha").AsDouble() ?? 0, 0, 1);
        string foreground = AssColor(document.Text("font_color"), 0xffffff, 1);
        string background = AssColor(document.Text("background_color"), 0, backgroundOpacity);
        string border = backgroundOpacity > 0 ? background : "&H00000000";
        int borderStyle = backgroundOpacity > 0 ? 3 : 1;
        var output = new StringBuilder(AssHeader(1920, 1080, FormattableString.Invariant(
            $"Style: Default,Microsoft YaHei,{size},{foreground},{foreground},{border},{background},0,0,0,0,100,100,0,0,{borderStyle},2,0,2,30,30,36,1")));
        foreach (var (start, end, value) in lines)
        {
            long first = (long)Math.Round(start * 1000, MidpointRounding.AwayFromZero);
            long last = Math.Max(first + 10, (long)Math.Round(end * 1000, MidpointRounding.AwayFromZero));
            string text = EscapeAss(value).ReplaceLineEndings(@"\N");
            output.Append(CultureInfo.InvariantCulture, $"Dialogue: 0,{AssTime(first)},{AssTime(last)},Default,,0,0,0,,{text}\n");
        }
        return output.ToString();
    }

    private static string SrtTime(double seconds)
    {
        long ms = (long)Math.Round(seconds * 1000, MidpointRounding.AwayFromZero);
        return FormattableString.Invariant($"{ms / 3600000:00}:{ms / 60000 % 60:00}:{ms / 1000 % 60:00},{ms % 1000:000}");
    }

    public static IReadOnlyList<DanmakuComment> DecodeDanmaku(ReadOnlySpan<byte> data)
    {
        var result = new List<DanmakuComment>();
        var packet = new ProtoReader(data);
        while (packet.Next(out int field, out _, out var body))
        {
            if (field != 1 || body.IsEmpty)
                continue;
            var node = new ProtoReader(body);
            int time = 0, mode = 1, color = 0xffffff;
            string text = "";
            while (node.Next(out field, out ulong number, out var value))
            {
                switch (field)
                {
                    case 2: time = number <= int.MaxValue ? (int)number : int.MaxValue; break;
                    case 3: mode = (int)number; break;
                    case 5: color = (int)number; break;
                    case 7: text = Encoding.UTF8.GetString(value); break;
                }
            }
            if (time <= 86_400_000 && text.Length != 0)
                result.Add(new(time, mode, color, text));
        }
        return result;
    }

    public static string Ass(IEnumerable<DanmakuComment> comments, DanmakuSettings settings)
    {
        int width = settings.CustomResolution ? Math.Clamp(settings.Width, 320, 8192) : 1920;
        int height = settings.CustomResolution ? Math.Clamp(settings.Height, 180, 4320) : 1080;
        int size = Math.Clamp(settings.FontSize, 10, 120);
        string font = new string(settings.Font.Where(character => !char.IsControl(character) && character != ',').ToArray()).Trim();
        if (font.Length == 0)
            font = "Microsoft YaHei";
        int lineHeight = size + 4;
        int fullRows = Math.Max(1, height / lineHeight);
        int rows = settings.Rows > 0 ? Math.Min(settings.Rows, fullRows) : fullRows;
        var until = new int[rows];
        int cycle = 0;
        var output = new StringBuilder(AssHeader(width, height, FormattableString.Invariant(
            $"Style: Default,{font},{size},&H00FFFFFF,&H00FFFFFF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,7,0,0,0,1")));
        foreach (var comment in comments.OrderBy(comment => comment.Time))
        {
            bool scroll = IsScrolling(comment);
            bool bottom = comment.Mode == 4;
            if (!IsVisible(comment, settings))
                continue;
            int end = comment.Time + (scroll ? 7000 : 4000);
            int row;
            if (settings.AvoidOverlap)
            {
                row = bottom ? Array.FindLastIndex(until, time => time <= comment.Time)
                    : Array.FindIndex(until, time => time <= comment.Time);
                if (row < 0)
                    continue;
                until[row] = end;
            }
            else
            {
                row = cycle++ % rows;
                if (bottom)
                    row = rows - 1 - row;
            }
            int y = row * lineHeight;
            string text = EscapeAss(string.Concat(comment.Text.EnumerateRunes().Take(300)));
            text = new string(text.Select(character => char.IsControl(character) ? ' ' : character).ToArray());
            int near = -text.Length * size;
            int far = width + size;
            string position = scroll
                ? FormattableString.Invariant($@"\an7\move({(comment.Mode == 6 ? near : far)},{y},{(comment.Mode == 6 ? far : near)},{y})")
                : FormattableString.Invariant($@"\an8\pos({width / 2},{y})");
            int bgr = (comment.Color & 0xff) << 16 | comment.Color & 0xff00 | (comment.Color >> 16 & 0xff);
            output.Append(CultureInfo.InvariantCulture,
                $@"Dialogue: 0,{AssTime(comment.Time)},{AssTime(end)},Default,,0,0,0,,{{{position}\c&H{bgr:X6}&}}{text}");
            output.Append('\n');
        }
        return output.ToString();
    }

    private static bool IsScrolling(DanmakuComment comment) => comment.Mode is 1 or 2 or 3 or 6;
    private static bool IsVisible(DanmakuComment comment, DanmakuSettings settings) =>
        IsScrolling(comment) && settings.Scrolling || comment.Mode == 4 && settings.Bottom || comment.Mode == 5 && settings.Top;
    private static double? AsDouble(this JsonElement value) =>
        value.ValueKind == JsonValueKind.Number && value.TryGetDouble(out double number) && double.IsFinite(number) ? number : null;
    private static string AssColor(string? value, int fallback, double opacity)
    {
        int rgb = int.TryParse(value?.Trim('#'), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out int color) ? color : fallback;
        int bgr = (rgb & 0xff) << 16 | rgb & 0xff00 | (rgb >> 16 & 0xff);
        int alpha = (int)Math.Round((1 - opacity) * 255, MidpointRounding.AwayFromZero);
        return FormattableString.Invariant($"&H{alpha:X2}{bgr:X6}");
    }
    private static string EscapeAss(string value) => value.Replace('\\', '＼').Replace('{', '｛').Replace('}', '｝');
    private static string AssTime(long ms) => FormattableString.Invariant($"{ms / 3600000}:{ms / 60000 % 60:00}:{ms / 1000 % 60:00}.{ms / 10 % 100:00}");

    private static string AssHeader(int width, int height, string style) => FormattableString.Invariant($"""
        [Script Info]
        ScriptType: v4.00+
        ScaledBorderAndShadow: yes
        WrapStyle: 2
        PlayResX: {width}
        PlayResY: {height}

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        {style}

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

        """);

    private ref struct ProtoReader(ReadOnlySpan<byte> bytes)
    {
        private ReadOnlySpan<byte> remaining = bytes;

        public bool Next(out int field, out ulong number, out ReadOnlySpan<byte> value)
        {
            field = 0; number = 0; value = default;
            if (remaining.IsEmpty)
                return false;
            ulong tag = Varint();
            if (tag is < 8 or > uint.MaxValue)
                throw Invalid();
            field = (int)(tag >> 3);
            switch (tag & 7)
            {
                case 0: number = Varint(); break;
                case 1: Take(8); break;
                case 2:
                    ulong length = Varint();
                    if (length > int.MaxValue)
                        throw Invalid();
                    value = Take((int)length);
                    break;
                case 5: Take(4); break;
                default: throw Invalid();
            }
            return true;
        }

        private ulong Varint()
        {
            ulong result = 0;
            for (int shift = 0; shift <= 63; shift += 7)
            {
                byte current = Take(1)[0];
                if (shift == 63 && current > 1)
                    throw Invalid();
                result |= (ulong)(current & 127) << shift;
                if (current < 128)
                    return result;
            }
            throw Invalid();
        }

        private ReadOnlySpan<byte> Take(int length)
        {
            if (length > remaining.Length)
                throw Invalid();
            var data = remaining[..length];
            remaining = remaining[length..];
            return data;
        }
        private static InvalidDataException Invalid() => new("无法读取 B 站弹幕数据。");
    }
}
