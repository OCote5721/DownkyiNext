using System.Globalization;
using System.Text.Json;

namespace DownKyi.Windows.Core;

public sealed partial class BilibiliClient
{
    public async Task<IReadOnlyList<LibraryFolder>> FavoriteFoldersAsync(CancellationToken ct)
    {
        long mid = await AccountIdAsync(ct);
        var folders = new Dictionary<long, LibraryFolder>();
        foreach (string kind in new[] { "created", "collected" })
        {
            for (int page = 1; ; page++)
            {
                var data = await ValueAsync($"/x/v3/fav/folder/{kind}/list",
                    new() { ["up_mid"] = Number(mid), ["pn"] = Number(page), ["ps"] = "20" }, ct);
                var list = data.Get("list").Items().ToArray();
                foreach (var folder in list)
                    if (folder.Long("id") is > 0 and { } id)
                        folders.TryAdd(id, new(id, folder.Text("title") ?? Number(id)));
                if (list.Length < 20 || data.Bool("has_more") == false)
                    break;
                if (page >= 1000)
                    throw new InvalidOperationException("收藏夹列表分页超过上限。");
            }
        }
        return folders.Values.ToArray();
    }

    public async Task<LibraryPage> LibraryAsync(LibrarySection section, long? id, int followType, LibraryToken? token, CancellationToken ct)
    {
        int page = token?.Page ?? 1;
        Dictionary<string, string> query = new() { ["pn"] = Number(page), ["ps"] = "20" };
        JsonElement data;
        IEnumerable<JsonElement> rows;
        LibraryToken? next;
        bool history = false;
        switch (section)
        {
            case LibrarySection.Favorites:
                query["media_id"] = Number(id ?? throw new InvalidOperationException("请选择收藏夹。"));
                query["platform"] = "web";
                data = await ValueAsync("/x/v3/fav/resource/list", query, ct);
                rows = data.Get("medias").Items();
                next = data.Bool("has_more") == true ? new(page + 1) : null;
                break;
            case LibrarySection.Follows:
                query["vmid"] = Number(await AccountIdAsync(ct));
                query["type"] = Number(followType);
                data = await ValueAsync("/x/space/bangumi/follow/list", query, ct);
                rows = data.Get("list").Items();
                next = page * 20L < data.Long("total") ? new(page + 1) : null;
                break;
            case LibrarySection.Later:
                data = await ValueAsync("/x/v2/history/toview", null, ct);
                rows = data.Get("list").Items();
                next = null;
                break;
            case LibrarySection.History:
                query.Remove("pn");
                if (token is not null)
                {
                    query["max"] = Number(token.Max);
                    query["view_at"] = Number(token.ViewAt);
                    query["business"] = token.Business;
                }
                data = await ValueAsync("/x/web-interface/history/cursor", query, ct);
                rows = data.Get("list").Items();
                var cursor = data.Get("cursor");
                next = cursor.Long("view_at") is { } time ? new(1, cursor.Long("max") ?? 0, time, cursor.Text("business") ?? "") : null;
                if (next == token || !rows.Any())
                    next = null;
                history = true;
                break;
            case LibrarySection.Space:
                query["mid"] = Number(id ?? throw new InvalidOperationException("请输入 UP 主 UID。"));
                query["order"] = "pubdate";
                data = await ValueAsync("/x/space/wbi/arc/search", query, ct, signed: true);
                rows = data.Get("list").Get("vlist").Items();
                next = page * 20L < data.Get("page").Long("count") ? new(page + 1) : null;
                break;
            default:
                throw new ArgumentOutOfRangeException(nameof(section));
        }

        return new(rows.Select(row => ReadLibraryEntry(row, history)).OfType<LibraryEntry>().ToArray(), next);
    }

    private async Task<long> AccountIdAsync(CancellationToken ct)
    {
        var profile = await ValueAsync("/x/web-interface/nav", null, ct);
        if (profile.Bool("isLogin") == false || profile.Long("mid") is not (> 0 and { } mid))
            throw new InvalidOperationException("登录已失效，请重新扫码。");
        return mid;
    }

    private static LibraryEntry? ReadLibraryEntry(JsonElement row, bool history)
    {
        string title = row.Text("title") ?? "未命名";
        if (history)
        {
            var playback = row.Get("history");
            string? input = ValidInput(row.Text("uri"))
                ?? (playback.Long("epid") is > 0 and { } episode ? $"ep{episode}" : null)
                ?? ValidInput(playback.Text("bvid"))
                ?? (playback.Text("business") == "archive" && playback.Long("oid") is > 0 and { } oid ? $"av{oid}" : null);
            return input is null ? null : new(title, input);
        }
        if (row.Long("season_id", "seasonId") is > 0 and { } season)
            return new(title, $"ss{season}");
        string? link = ValidInput(row.Text("bvid", "bv_id", "bvId")) ?? ValidInput(row.Text("link"));
        if (link is not null)
            return new(title, link);
        long? aid = row.Long("aid") ?? (row.Int("type") == 2 ? row.Long("id") : null);
        return aid > 0 ? new(title, $"av{aid}") : null;
    }

    private static string? ValidInput(string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
            return null;
        try { BiliInput.Parse(value); return value; }
        catch (ArgumentException) { return null; }
    }

    private static string Number(long value) => value.ToString(CultureInfo.InvariantCulture);
}
