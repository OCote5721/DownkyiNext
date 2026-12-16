using System.Collections.Concurrent;
using System.Diagnostics.CodeAnalysis;
using System.Globalization;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace DownKyi.Windows.Core;

public sealed record BiliInput(MediaKind Kind, string Key, string Value, int? Page = null, Uri? ShortLink = null)
{
    public static BiliInput Parse(string text) => TryParse(text, out var input) ? input
        : throw new ArgumentException("请输入 B 站视频、番剧或课程链接，也可以输入 BV、av、ss、ep 或 md 号。");

    public static bool TryParse(string text, [NotNullWhen(true)] out BiliInput? input)
    {
        input = null;
        string id = text.Trim();
        if (id.Length == 0)
            return false;
        var kind = MediaKind.Bangumi;
        int? page = null;
        var link = Regex.Match(id, """https?://[^\s<>"，。！]+""", RegexOptions.IgnoreCase);
        if (link.Success)
        {
            if (!Uri.TryCreate(link.Value, UriKind.Absolute, out var url) || url.UserInfo.Length != 0)
                return false;
            if (url.Host == "b23.tv")
            {
                input = new(MediaKind.Video, "", "", ShortLink: BilibiliClient.SecureUrl(url.AbsoluteUri));
                return true;
            }
            if (!BilibiliClient.IsBiliHost(url.Host))
                return false;

            var path = url.AbsolutePath.Split('/', StringSplitOptions.RemoveEmptyEntries);
            id = path.LastOrDefault() ?? "";
            if (path.Contains("cheese"))
                kind = MediaKind.Cheese;
            if (BilibiliClient.QueryValues(url).TryGetValue("p", out string? number) && int.TryParse(number, out int p) && p > 0)
                page = p;
        }

        if (Regex.IsMatch(id, @"^BV[A-Za-z0-9]{10}$"))
        {
            input = new(MediaKind.Video, "bvid", id, page);
            return true;
        }
        if (id.Length < 3 || !id[2..].All(char.IsAsciiDigit) || !long.TryParse(id[2..], out long value) || value < 1)
            return false;
        string numberText = value.ToString(CultureInfo.InvariantCulture);
        input = id[..2].ToLowerInvariant() switch
        {
            "av" => new(MediaKind.Video, "aid", numberText, page),
            "ss" => new(kind, "season_id", numberText),
            "ep" => new(kind, "ep_id", numberText),
            "md" when kind == MediaKind.Bangumi => new(kind, "media_id", numberText),
            _ => null
        };
        return input is not null;
    }
}

public sealed record LoginCookie(string Name, string Value, DateTime? Expires);

public sealed partial class BilibiliClient : IDisposable
{
    public const string Referer = "https://www.bilibili.com/";
    public const string DefaultUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/108.0.0.0 Safari/537.36";
    private static readonly HashSet<string> CookieNames = ["SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "sid"];
    private readonly CookieContainer cookies = new();
    private readonly ConcurrentDictionary<(bool, string, int), Lazy<HttpClient>> clients = new();
    private readonly HttpClient? fixtureClient;
    public NetworkSettings Network { get; set; } = new();
    public bool IsLoggedIn => Session().Any(cookie => cookie.Name == "SESSDATA");

    public BilibiliClient(HttpMessageHandler? fixture = null)
    {
        if (fixture is not null)
            fixtureClient = new(fixture, disposeHandler: false);
    }

    public LoginCookie[] Session() => cookies.GetAllCookies().Cast<Cookie>()
        .Where(cookie => IsBiliHost(cookie.Domain.TrimStart('.')) && CookieNames.Contains(cookie.Name) && !cookie.Expired)
        .GroupBy(cookie => cookie.Name).Select(values => values.First())
        .Select(cookie => new LoginCookie(cookie.Name, cookie.Value, cookie.Expires == DateTime.MinValue ? null : cookie.Expires))
        .ToArray();

    public void RestoreSession(IEnumerable<LoginCookie> saved)
    {
        foreach (var item in saved)
        {
            if (!CookieNames.Contains(item.Name) || string.IsNullOrEmpty(item.Value) ||
                item.Value.Any(character => char.IsControl(character) || character == ';'))
                continue;
            cookies.Add(new Cookie(item.Name, item.Value.Replace(",", "%2C"), "/", ".bilibili.com")
            {
                Secure = true, Expires = item.Expires ?? DateTime.MinValue
            });
        }
    }

    public void Logout()
    {
        foreach (Cookie cookie in cookies.GetAllCookies())
            cookie.Expired = true;
    }

    public async Task<QrLogin> GetQrAsync(CancellationToken ct)
    {
        var data = await ValueAsync("/x/passport-login/web/qrcode/generate", null, ct, host: "passport.bilibili.com");
        string url = data.Text("url") ?? "";
        string key = data.Text("qrcode_key") ?? "";
        if (key.Length == 0 || SecureUrl(url) is not { } address || !IsBiliHost(address.Host))
            throw new InvalidOperationException("B 站未返回有效的登录二维码。");
        return new(url, key);
    }

    public async Task<QrResult> PollQrAsync(string key, CancellationToken ct)
    {
        var data = await ValueAsync("/x/passport-login/web/qrcode/poll", new() { ["qrcode_key"] = key },
            ct, host: "passport.bilibili.com");
        int code = data.Int("code") ?? -1;
        if (code == 0 && !IsLoggedIn && Uri.TryCreate(data.Text("url"), UriKind.Absolute, out var url) &&
            url.Scheme == "https" && url.UserInfo.Length == 0 && IsBiliHost(url.Host))
        {
            var query = QueryValues(url);
            DateTime? expiry = null;
            if (long.TryParse(query.GetValueOrDefault("Expires"), out long seconds) && seconds is > 0 and < 253402300799)
                expiry = (seconds > 1_000_000_000
                    ? DateTimeOffset.FromUnixTimeSeconds(seconds) : DateTimeOffset.UtcNow.AddSeconds(seconds)).LocalDateTime;
            RestoreSession(query.Select(pair => new LoginCookie(pair.Key, pair.Value, expiry)));
        }

        if (code == 0 && !IsLoggedIn)
            throw new InvalidOperationException("扫码成功，但 B 站未返回登录会话。请重新扫码。");
        return new(code, data.Text("message") ?? "");
    }

    public async Task<MediaItem> SearchAsync(string text, CancellationToken ct)
    {
        var input = BiliInput.Parse(text);
        if (input.ShortLink is { } link)
        {
            for (int redirects = 0; redirects < 8; redirects++)
            {
                if (IsBiliHost(link.Host))
                    break;
                using var response = await SendAsync(link, ct);
                if ((int)response.StatusCode is < 300 or >= 400 || response.Headers.Location is not { } location)
                    throw new InvalidOperationException("无法解析这条短链，请粘贴浏览器打开后的完整链接。");
                link = new Uri(link, location);
                if (link.Scheme != "https" || link.UserInfo.Length != 0 ||
                    (link.Host != "b23.tv" && !IsBiliHost(link.Host)))
                    throw new InvalidOperationException("B 站短链未跳转到站内视频页面。");
            }
            if (!IsBiliHost(link.Host))
                throw new InvalidOperationException("B 站短链跳转次数过多。");
            input = BiliInput.Parse(link.AbsoluteUri);
        }

        Dictionary<string, string> query = new() { [input.Key] = input.Value };
        if (input.Kind == MediaKind.Video)
        {
            var detail = await ValueAsync("/x/web-interface/wbi/view", query, ct, signed: true);
            var parts = detail.Get("pages").Items().Where(part => part.Long("cid") > 0).Select((part, index) =>
                new MediaPart(part.Long("cid")!.Value, part.Text("part") ?? "", part.Int("page") ?? index + 1,
                    part.Int("duration"), detail.Long("aid"), detail.Text("bvid"), part.Long("cid")!.Value, MediaKind.Video)).ToArray();
            var chosen = parts.FirstOrDefault(part => part.Number == input.Page) ?? parts.FirstOrDefault();
            var owner = detail.Get("owner");
            var stat = detail.Get("stat");
            var labels = new Dictionary<string, string>
            {
                ["view"] = "播放", ["danmaku"] = "弹幕", ["like"] = "点赞", ["coin"] = "投币",
                ["favorite"] = "收藏", ["share"] = "分享", ["reply"] = "评论"
            };
            var stats = labels.Where(pair => stat.Long(pair.Key).HasValue)
                .ToDictionary(pair => pair.Value, pair => stat.Long(pair.Key)!.Value);
            return new(detail.Text("title") ?? "未命名视频", SecureUrl(detail.Text("pic")), parts, RequirePart(chosen).Id,
                Date(detail.Long("pubdate")), owner.Text("name"), owner.Long("mid"), SecureUrl(owner.Text("face")),
                detail.Text("tname"), detail.Text("desc"), stats);
        }

        if (input.Key == "media_id")
        {
            var review = await ValueAsync("/pgc/review/user", query, ct);
            query = new() { ["season_id"] = (review.Get("media").Long("season_id")
                ?? throw new InvalidOperationException("B 站未返回番剧编号。")).ToString(CultureInfo.InvariantCulture) };
        }
        var season = await ValueAsync(input.Kind == MediaKind.Cheese ? "/pugv/view/web/season" : "/pgc/view/web/season", query, ct);
        var sections = new[] { season.Get("episodes") }.Concat(season.Get("section").Items().Select(section => section.Get("episodes")));
        var episodes = sections.SelectMany((section, index) => section.Items().Select(episode => (Episode: episode, Section: index)))
            .Where(row => row.Episode.Long("id") > 0 && row.Episode.Long("cid") > 0)
            .DistinctBy(row => row.Episode.Long("id"))
            .Select((row, index) =>
            {
                var episode = row.Episode;
                string title = string.Join(" · ", new[] { episode.Text("title"), episode.Text("long_title") }.Where(value => !string.IsNullOrEmpty(value)));
                int? duration = episode.Int("duration");
                return new MediaPart(episode.Long("id")!.Value, title, index + 1,
                    input.Kind == MediaKind.Bangumi ? duration / 1000 : duration, episode.Long("aid"), episode.Text("bvid"),
                    episode.Long("cid")!.Value, input.Kind, row.Section, SecureUrl(episode.Text("cover")), Date(episode.Long("pub_time")));
            }).ToArray();
        var initial = episodes.FirstOrDefault(part => input.Key == "ep_id" && part.Id.ToString(CultureInfo.InvariantCulture) == input.Value)
            ?? episodes.FirstOrDefault();
        return new(season.Text("title") ?? "未命名剧集", SecureUrl(season.Text("cover")), episodes,
            RequirePart(initial).Id, Summary: season.Text("evaluate") ?? season.Text("subtitle"));
    }

    public async Task<Playback> PlaybackAsync(MediaPart part, int maximum, CancellationToken ct, NetworkSettings? network = null)
    {
        var nav = await EnvelopeAsync("/x/web-interface/nav", null, ct, network: network);
        var profile = nav.Get("data");
        bool member = profile.Bool("isLogin") ?? (nav.Int("code") == 0 && IsLoggedIn);
        bool vip = member && profile.Int("vipStatus") == 1;
        int cap = vip ? 127 : member ? 80 : 64;
        Dictionary<string, string> query = new()
        {
            ["cid"] = part.Cid.ToString(CultureInfo.InvariantCulture), ["qn"] = Math.Min(maximum, cap).ToString(CultureInfo.InvariantCulture),
            ["fourk"] = "1", ["fnver"] = "0", ["fnval"] = "4048"
        };
        if (!string.IsNullOrEmpty(part.Bvid))
            query["bvid"] = part.Bvid;
        else if (part.Aid is { } aid)
            query["aid"] = aid.ToString(CultureInfo.InvariantCulture);
        string path;
        if (part.Kind == MediaKind.Video)
        {
            path = "/x/player/wbi/playurl";
            query["from_client"] = "BROWSER";
            query = SignForNav(query, profile);
        }
        else
        {
            path = part.Kind == MediaKind.Cheese ? "/pugv/player/web/playurl" : "/pgc/player/web/playurl";
            query["ep_id"] = part.Id.ToString(CultureInfo.InvariantCulture);
        }
        var data = await ValueAsync(path, query, ct, network: network);
        if (data.Get("video_info").ValueKind == JsonValueKind.Object)
            data = data.Get("video_info");
        return ReadPlayback(data, cap, vip);
    }

    public static Playback ReadPlayback(JsonElement data, int cap, bool vip)
    {
        var dash = data.Get("dash");
        var video = dash.Get("video").Items().Select(track => ReadTrack(track))
            .Where(track => track.Quality > 0 && track.Quality <= cap && (vip || track.Quality != 74) && track.Sources.Count > 0).ToArray();
        var audio = dash.Get("audio").Items().Select(track => ReadTrack(track))
            .Concat(dash.Get("dolby").Get("audio").Items().Select(track => ReadTrack(track, 30250)))
            .Append(ReadTrack(dash.Get("flac").Get("audio"), 30251))
            .Where(track => MediaLabels.AudioOrder.Contains(track.Quality) && track.Sources.Count > 0).ToArray();
        var segments = data.Get("durl").Items().Select((row, index) => (Row: row, Order: row.Int("order") ?? index + 1))
            .OrderBy(row => row.Order).Select(row => Sources(row.Row, "url")).ToArray();
        if (video.Length > 0 || segments.Any(segment => segment.Count == 0))
            segments = [];
        if (video.Length == 0 && segments.Length == 0)
            throw new InvalidOperationException("B 站未返回可下载的音视频流。请检查登录状态及该内容的播放权限。");
        return new(video, audio, segments, data.Int("quality") ?? 0);
    }

    private static MediaTrack ReadTrack(JsonElement track, int? label = null) => new(label ?? track.Int("id") ?? 0,
        track.Int("codecid"), track.Long("bandwidth") ?? 0, Sources(track, "baseUrl", "base_url"));

    private static IReadOnlyList<Uri> Sources(JsonElement item, params string[] keys) =>
        keys.Select(key => item.Text(key)).Concat(item.Get("backupUrl", "backup_url").Items().Select(row => row.String()))
            .Select(SecureUrl).OfType<Uri>().Distinct().ToArray();

    private static MediaPart RequirePart(MediaPart? part) => part ?? throw new InvalidOperationException("该链接没有可选分集。");
    private static DateTimeOffset? Date(long? seconds) => seconds is > 0 and <= 253402300799L
        ? DateTimeOffset.FromUnixTimeSeconds(seconds.Value) : null;

    public async Task<(byte[] Content, string? Type)> FetchAsync(Uri uri, CancellationToken ct, NetworkSettings? network = null)
    {
        for (int redirects = 0; redirects < 5; redirects++)
        {
            using var response = await SendAsync(uri, ct, network);
            if ((int)response.StatusCode is >= 300 and < 400 && response.Headers.Location is { } next)
            {
                uri = SecureUrl(new Uri(uri, next).AbsoluteUri) ?? throw new InvalidOperationException("附加文件跳转地址无效。");
                continue;
            }
            response.EnsureSuccessStatusCode();
            return (await response.Content.ReadAsByteArrayAsync(ct), response.Content.Headers.ContentType?.MediaType);
        }
        throw new InvalidOperationException("附加文件跳转次数过多。");
    }

    private async Task<JsonElement> ValueAsync(string path, Dictionary<string, string>? query, CancellationToken ct,
        bool signed = false, string host = "api.bilibili.com", NetworkSettings? network = null)
    {
        if (signed)
            query = SignForNav(query ?? new(), (await EnvelopeAsync("/x/web-interface/nav", null, ct, network: network)).Get("data"));
        var document = await EnvelopeAsync(path, query, ct, host, network);
        if (document.Int("code") != 0)
            throw new InvalidOperationException($"B 站返回 {document.Int("code")?.ToString() ?? "未知状态"} · {document.Text("message") ?? "请求失败"}");
        var value = document.Get("data", "result");
        if (value.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined)
            throw new InvalidOperationException("B 站响应中没有所需数据。");
        return value;
    }

    private async Task<JsonElement> EnvelopeAsync(string path, Dictionary<string, string>? query, CancellationToken ct,
        string host = "api.bilibili.com", NetworkSettings? network = null)
    {
        var uri = new UriBuilder("https", host) { Path = path, Query = QueryString(query ?? new()) }.Uri;
        using var response = await SendAsync(uri, ct, network);
        response.EnsureSuccessStatusCode();
        using var result = await JsonDocument.ParseAsync(await response.Content.ReadAsStreamAsync(ct), cancellationToken: ct);
        return result.RootElement.Clone();
    }

    private async Task<HttpResponseMessage> SendAsync(Uri url, CancellationToken ct, NetworkSettings? network = null)
    {
        network ??= Network;
        var client = fixtureClient ?? clients.GetOrAdd((network.UseProxy, network.ProxyHost.Trim(), network.ProxyPort), _ =>
            new Lazy<HttpClient>(() => new HttpClient(new HttpClientHandler
            {
                AllowAutoRedirect = false, AutomaticDecompression = DecompressionMethods.All, CookieContainer = cookies,
                Proxy = network.CreateProxy(), UseProxy = network.UseProxy
            }) { Timeout = TimeSpan.FromSeconds(30) })).Value;
        using var request = new HttpRequestMessage(HttpMethod.Get, url);
        request.Headers.TryAddWithoutValidation("User-Agent", network.ResolvedUserAgent);
        request.Headers.Referrer = new Uri(Referer);
        return await client.SendAsync(request, ct);
    }

    internal static Uri? SecureUrl(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
            return null;
        if (raw.StartsWith("//", StringComparison.Ordinal))
            raw = "https:" + raw;
        if (!Uri.TryCreate(raw, UriKind.Absolute, out var uri) || uri.Scheme is not ("http" or "https") || uri.UserInfo.Length != 0)
            return null;
        return uri.Scheme == "https" ? uri : new UriBuilder(uri) { Scheme = "https", Port = uri.IsDefaultPort ? -1 : uri.Port }.Uri;
    }

    internal static bool IsBiliHost(string host) => host == "bilibili.com" || host.EndsWith(".bilibili.com", StringComparison.OrdinalIgnoreCase);

    internal static Dictionary<string, string> QueryValues(Uri uri)
    {
        var values = new Dictionary<string, string>();
        foreach (string field in uri.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var pair = field.Split('=', 2);
            values.TryAdd(Uri.UnescapeDataString(pair[0]), pair.Length == 2 ? Uri.UnescapeDataString(pair[1]) : "");
        }
        return values;
    }

    private static string QueryString(Dictionary<string, string> values) => string.Join("&", values
        .OrderBy(pair => pair.Key, StringComparer.Ordinal).Select(pair => $"{Uri.EscapeDataString(pair.Key)}={Uri.EscapeDataString(pair.Value)}"));

    private static Dictionary<string, string> SignForNav(Dictionary<string, string> query, JsonElement nav)
    {
        var image = nav.Get("wbi_img", "wbiImg");
        return WbiParameters(query, image.Text("img_url", "imgUrl"), image.Text("sub_url", "subUrl"),
            DateTimeOffset.UtcNow.ToUnixTimeSeconds());
    }

    public static Dictionary<string, string> WbiParameters(Dictionary<string, string> values, string? image, string? sub, long seconds)
    {
        int[] order = [46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
            27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13];
        string[] keys = [Path.GetFileNameWithoutExtension(SecureUrl(image)?.AbsolutePath) ?? "",
            Path.GetFileNameWithoutExtension(SecureUrl(sub)?.AbsolutePath) ?? ""];
        if (keys.Any(key => key.Length != 32 || !key.All(char.IsAsciiLetterOrDigit)))
            throw new InvalidOperationException("无法获取 B 站 WBI 签名参数。");
        string source = string.Concat(keys);
        string mixed = new(order.Select(index => source[index]).ToArray());
        var result = values.ToDictionary(pair => pair.Key, pair => new string(pair.Value.Where(character => !"!'()*".Contains(character)).ToArray()));
        result["wts"] = seconds.ToString(CultureInfo.InvariantCulture);
        result["w_rid"] = Convert.ToHexStringLower(MD5.HashData(Encoding.UTF8.GetBytes(QueryString(result) + mixed)));
        return result;
    }

    public void Dispose()
    {
        fixtureClient?.Dispose();
        foreach (var client in clients.Values)
            if (client.IsValueCreated)
                client.Value.Dispose();
    }
}

internal static class JsonFields
{
    public static JsonElement Get(this JsonElement element, params string[] keys)
    {
        if (element.ValueKind == JsonValueKind.Object)
            foreach (string key in keys)
                if (element.TryGetProperty(key, out var value) && value.ValueKind != JsonValueKind.Null)
                    return value;
        return default;
    }

    public static IEnumerable<JsonElement> Items(this JsonElement element) =>
        element.ValueKind == JsonValueKind.Array ? element.EnumerateArray().ToArray() : [];
    public static string? String(this JsonElement value) => value.ValueKind == JsonValueKind.String ? value.GetString() : null;
    public static string? Text(this JsonElement element, params string[] keys) => element.Get(keys).String();
    public static long? Long(this JsonElement element, params string[] keys)
    {
        var value = element.Get(keys);
        if (value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out long number))
            return number;
        return value.ValueKind == JsonValueKind.String && long.TryParse(value.GetString(), out number) ? number : null;
    }
    public static int? Int(this JsonElement element, params string[] keys) =>
        element.Long(keys) is >= int.MinValue and <= int.MaxValue and { } number ? (int)number : null;
    public static bool? Bool(this JsonElement element, params string[] keys) => element.Get(keys).ValueKind switch
    {
        JsonValueKind.True => true, JsonValueKind.False => false, _ => null
    };
}
