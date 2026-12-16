using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Text.Json;

namespace DownKyi.Windows.Core;

public sealed class AriaClient : IDisposable
{
    private readonly AriaSettings settings;
    private readonly string secret;
    private readonly Uri endpoint;
    private readonly HttpClient client;

    public AriaClient(AriaSettings settings, string secret, HttpMessageHandler? fixture = null)
    {
        this.settings = settings;
        this.secret = secret;
        if (!Uri.TryCreate(settings.Address.Trim(), UriKind.Absolute, out var uri) ||
            uri.Scheme is not ("http" or "https") || uri.UserInfo.Length > 0 || uri.Fragment.Length > 0)
            throw new InvalidOperationException("请输入有效的 Aria2 RPC 地址。");
        endpoint = uri;
        client = new(fixture ?? new HttpClientHandler { AllowAutoRedirect = false, UseProxy = false },
            disposeHandler: fixture is null) { Timeout = TimeSpan.FromSeconds(10) };
    }

    public async Task<string> VersionAsync(CancellationToken ct)
    {
        var reply = await CallAsync("getVersion", [], ct);
        return reply.Text("version") ?? throw new IOException("Aria2 未返回版本号。");
    }

    public async Task DownloadAsync(IReadOnlyList<Uri> urls, string path, string workRoot, string userAgent,
        Action<TransferProgress> progress, CancellationToken ct, HttpTransfer? verifier = null)
    {
        string marker = path + ".aria2-gid";
        string complete = path + ".aria2.json";
        if (CompletedLength(path) is { } size)
        {
            progress(new(size, size, 0));
            return;
        }
        string? gid = ReadGid(marker);
        string[] remoteUrls = urls.Select(url => url.AbsoluteUri).ToArray();
        bool attachedToExisting = false;
        if (gid is not null)
        {
            try
            {
                var result = await CallAsync("tellStatus", [gid, new[] { "status" }], ct);
                string? status = result.Text("status");
                if (status is "active" or "waiting" or "paused")
                {
                    // Rewriting URLs on an existing download can crash aria2's write cache on resume.
                    if (status == "paused")
                        await ResumeAsync(gid, ct);
                    attachedToExisting = true;
                }
                else if (status != "complete")
                {
                    await CallAsync("removeDownloadResult", [gid], ct);
                    gid = null;
                }
            }
            catch (AriaException error) when (error.Missing)
            {
                if (await RecoverMissingAsync())
                    return;
                gid = null;
            }
        }

        gid ??= await SubmitAsync(remoteUrls, path, workRoot, userAgent, marker, ct);
        try
        {
            await WaitForFileAsync(gid, path, complete, progress, ct);
        }
        catch (AriaDownloadException error) when (attachedToExisting && error.CanRefreshSource)
        {
            try { await CallAsync("removeDownloadResult", [gid], ct); }
            catch (AriaException missing) when (missing.Missing) { }
            gid = await SubmitAsync(remoteUrls, path, workRoot, userAgent, marker, ct);
            try { await WaitForFileAsync(gid, path, complete, progress, ct); }
            catch (AriaException missing) when (missing.Missing)
            {
                if (await RecoverMissingAsync())
                    return;
                throw new IOException("Aria2 任务已丢失，保留断点供重试。", missing);
            }
        }
        catch (AriaException error) when (error.Missing)
        {
            if (await RecoverMissingAsync())
                return;
            throw new IOException("Aria2 任务已丢失，保留断点供重试。", error);
        }
        await StopAsync(marker, "removeDownloadResult");

        async Task<bool> RecoverMissingAsync()
        {
            if (!File.Exists(path) || File.Exists(path + ".aria2"))
                return false;
            using var fallback = verifier is null ? new HttpTransfer(new NetworkSettings(UserAgent: userAgent)) : null;
            if (!await (verifier ?? fallback!).VerifyCompletedAsync(urls, path, ct))
                throw new IOException("Aria2 任务已丢失，无法核验中转文件的完整性。已保留文件供检查。");
            long length = new FileInfo(path).Length;
            LocalFiles.Write<long?>(complete, length);
            File.Delete(marker);
            progress(new(length, length, 0));
            return true;
        }
    }

    internal static long? CompletedLength(string path) =>
        LocalFiles.Read<long?>(path + ".aria2.json") is > 0 and var size &&
        new FileInfo(path) is { Exists: true } file && file.Length == size ? size : null;

    private async Task ResumeAsync(string gid, CancellationToken ct)
    {
        try
        {
            await CallAsync("unpause", [gid], ct);
        }
        catch (AriaException error) when (!error.Missing)
        {
            var updated = await CallAsync("tellStatus", [gid, new[] { "status" }], ct);
            if (updated.Text("status") is not ("active" or "waiting" or "complete"))
                throw;
        }
    }

    private async Task<string> SubmitAsync(string[] remoteUrls, string path, string workRoot, string userAgent,
        string marker, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        string gid = Guid.NewGuid().ToString("N")[..16];
        int split = Math.Clamp(settings.Split, 1, 16);
        var options = new Dictionary<string, string>
        {
            ["gid"] = gid, ["dir"] = ServerDirectory(path, workRoot), ["out"] = Path.GetFileName(path),
            ["referer"] = BilibiliClient.Referer, ["user-agent"] = userAgent, ["auto-file-renaming"] = "false",
            ["allow-overwrite"] = "false", ["continue"] = "true", ["check-certificate"] = "true",
            ["split"] = split.ToString(CultureInfo.InvariantCulture), ["max-connection-per-server"] = split.ToString(CultureInfo.InvariantCulture),
            ["file-allocation"] = settings.Allocation is "none" or "prealloc" or "trunc" or "falloc" ? settings.Allocation : "none"
        };
        if (settings.SpeedKiB > 0)
            options["max-download-limit"] = FormattableString.Invariant($"{settings.SpeedKiB}K");
        if (!string.IsNullOrWhiteSpace(settings.Proxy))
        {
            if (!Uri.TryCreate(settings.Proxy.Trim(), UriKind.Absolute, out var proxy) || proxy.Scheme != "http" || proxy.UserInfo.Length > 0)
                throw new InvalidOperationException("Aria2 代理无效，请填写 http://主机:端口。");
            options["all-proxy"] = proxy.AbsoluteUri;
        }
        LocalFiles.Write(marker, gid);
        var result = await CallAsync("addUri", [remoteUrls, options], ct);
        if (!string.Equals(result.String(), gid, StringComparison.OrdinalIgnoreCase))
            throw new IOException("Aria2 返回了不匹配的任务 ID。");
        return gid;
    }

    private async Task WaitForFileAsync(string gid, string path, string complete,
        Action<TransferProgress> progress, CancellationToken ct)
    {
        while (true)
        {
            var status = await CallAsync("tellStatus",
                [gid, new[] { "status", "totalLength", "completedLength", "downloadSpeed", "errorCode", "errorMessage" }], ct);
            long total = status.Long("totalLength") ?? 0;
            long downloaded = status.Long("completedLength") ?? 0;
            string? current = status.Text("status");
            progress(new(downloaded, total > 0 ? total : null, Math.Max(0, status.Long("downloadSpeed") ?? 0),
                ExternalPaused: current == "paused", ExternalWaiting: current == "waiting"));
            switch (current)
            {
                case "complete":
                    if (total <= 0 || downloaded != total)
                        throw new IOException("Aria2 报告文件为空或不完整。");
                    for (int attempt = 0; attempt < 8; attempt++)
                    {
                        if (new FileInfo(path) is { Exists: true } local && local.Length == total)
                        {
                            LocalFiles.Write<long?>(complete, total);
                            return;
                        }
                        await Task.Delay(250, ct);
                    }
                    throw new IOException("本机中转目录中找不到 Aria2 下载的完整文件，请检查共享目录映射。");
                case "active":
                case "waiting":
                case "paused":
                    await Task.Delay(500, ct);
                    break;
                default:
                    string? code = status.Text("errorCode");
                    throw new AriaDownloadException($"Aria2 下载失败（{status.Text("status")} · {code}）" +
                        (status.Text("errorMessage") is { Length: > 0 } detail ? " · " + detail : "。"),
                        status.Text("status") == "error" && code is ("3" or "22" or "24"));
            }
        }
    }

    public async Task SuspendWorkAsync(string directory, bool discard)
    {
        if (!Directory.Exists(directory))
            return;
        foreach (string marker in Directory.EnumerateFiles(directory, "*.aria2-gid"))
        {
            if (discard)
            {
                await ConfirmStoppedAsync(marker);
            }
            else
                await StopAsync(marker, "forcePause");
        }
    }

    internal async Task ResumeWorkAsync(string directory, CancellationToken ct)
    {
        if (!Directory.Exists(directory))
            return;
        foreach (string marker in Directory.EnumerateFiles(directory, "*.aria2-gid"))
        {
            if (ReadGid(marker) is not { } gid)
                continue;
            try
            {
                var status = await CallAsync("tellStatus", [gid, new[] { "status" }], ct);
                if (status.Text("status") == "paused")
                    await ResumeAsync(gid, ct);
            }
            catch (AriaException error) when (error.Missing) { }
        }
    }

    private async Task ConfirmStoppedAsync(string marker)
    {
        if (ReadGid(marker) is not { } gid)
            throw new IOException("Aria2 任务标记无效，无法确认取消。");
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(12));
        var ct = timeout.Token;
        try
        {
            string? state = await StateAsync();
            if (state is "active" or "waiting" or "paused")
            {
                try { await CallAsync("forceRemove", [gid], ct); }
                catch (AriaException error) when (error.Missing) { }
                for (int attempt = 0; attempt < 4; attempt++)
                {
                    state = await StateAsync();
                    if (state is not ("active" or "waiting" or "paused"))
                        break;
                    await Task.Delay(250, ct);
                }
            }
            if (state is not (null or "removed" or "complete" or "error"))
                throw new IOException("Aria2 尚未确认任务已停止。");
            if (state is not null)
            {
                try { await CallAsync("removeDownloadResult", [gid], ct); }
                catch (AriaException) { /* The terminal state already proves the engine stopped writing. */ }
            }
            File.Delete(marker);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw new IOException("等待 Aria2 确认取消超时。");
        }

        async Task<string?> StateAsync()
        {
            try
            {
                var reply = await CallAsync("tellStatus", [gid, new[] { "status" }], ct);
                return reply.Text("status") ?? throw new IOException("Aria2 未返回任务状态。");
            }
            catch (AriaException error) when (error.Missing) { return null; }
        }
    }

    private async Task StopAsync(string marker, string operation)
    {
        if (ReadGid(marker) is not { } gid)
            return;
        try { await CallAsync(operation, [gid], CancellationToken.None); }
        catch (AriaException error) when (error.Missing) { }
        catch (Exception error) when (operation == "removeDownloadResult" &&
            error is IOException or HttpRequestException or OperationCanceledException or JsonException) { }
        if (operation == "removeDownloadResult") File.Delete(marker);
    }

    private string ServerDirectory(string path, string workRoot)
    {
        string local = Path.GetDirectoryName(path)!;
        if (string.IsNullOrWhiteSpace(settings.SharedDirectory))
        {
            if (!endpoint.IsLoopback)
                throw new InvalidOperationException("远程 Aria2 需要填写服务器共享目录。");
            return local;
        }
        string remote = settings.SharedDirectory.Trim();
        bool windows = remote.StartsWith(@"\\") || (remote.Length >= 3 && remote[1] == ':' && remote[2] is '\\' or '/');
        if (!windows && !remote.StartsWith('/'))
            throw new InvalidOperationException("服务器共享目录须为绝对路径。");
        string relative = Path.GetRelativePath(workRoot, local);
        if (Path.IsPathRooted(relative) || relative == ".." || relative.StartsWith(".." + Path.DirectorySeparatorChar, StringComparison.Ordinal))
            throw new InvalidOperationException("任务中间目录不在共享根目录下。");
        char separator = windows ? '\\' : '/';
        return remote.TrimEnd('\\', '/') + separator + relative.Replace(Path.DirectorySeparatorChar, separator);
    }

    private static string? ReadGid(string path)
    {
        string? value = LocalFiles.Read<string>(path);
        return value?.Length == 16 && ulong.TryParse(value, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out _) ? value : null;
    }

    private async Task<JsonElement> CallAsync(string method, object[] parameters, CancellationToken ct)
    {
        string id = Guid.NewGuid().ToString("N");
        object[] arguments = secret.Length == 0 ? parameters : ["token:" + secret, .. parameters];
        var request = new AriaRequest("2.0", id, "aria2." + method, arguments);
        using var response = await SendAsync(request, ct);
        if (response.StatusCode is HttpStatusCode.Unauthorized or HttpStatusCode.Forbidden)
            throw new AriaException("RPC 鉴权失败，请检查密钥。");
        using var json = await ReadResponseAsync(response, ct);
        var root = json.RootElement;
        var error = root.Get("error");
        string? replyId = root.Text("id");
        if (replyId != id && (replyId is not null || error.ValueKind != JsonValueKind.Object))
            throw new AriaException("Aria2 响应 ID 不匹配。");
        if (error.ValueKind == JsonValueKind.Object)
        {
            string message = error.Text("message") ?? "RPC 调用失败";
            if (string.Equals(message, "Unauthorized", StringComparison.OrdinalIgnoreCase))
                throw new AriaException("RPC 鉴权失败，请检查密钥。");
            throw new AriaException("Aria2 · " + message,
                message.Contains("GID", StringComparison.OrdinalIgnoreCase) &&
                message.Contains("not found", StringComparison.OrdinalIgnoreCase));
        }
        response.EnsureSuccessStatusCode();
        return root.Get("result").Clone();
    }

    private async Task<HttpResponseMessage> SendAsync(AriaRequest request, CancellationToken ct)
    {
        // Some engines, including Motrix's aria2 1.36, require Content-Length for JSON-RPC POSTs.
        using var content = new ByteArrayContent(JsonSerializer.SerializeToUtf8Bytes(request, PersistenceJson.Default.AriaRequest));
        content.Headers.ContentType = new MediaTypeHeaderValue("application/json");
        try { return await client.PostAsync(endpoint, content, ct); }
        catch (HttpRequestException error)
        {
            throw new IOException($"无法连接 {endpoint.Authority} · {error.GetBaseException().Message}", error);
        }
        catch (OperationCanceledException error) when (!ct.IsCancellationRequested)
        {
            throw new IOException($"等待 {endpoint.Authority} 响应超时。", error);
        }
    }

    private static async Task<JsonDocument> ReadResponseAsync(HttpResponseMessage response, CancellationToken ct)
    {
        try { return JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(ct)); }
        catch (JsonException error)
        {
            throw new IOException($"RPC 返回无效响应（HTTP {(int)response.StatusCode}），请检查地址和 /jsonrpc 路径。", error);
        }
    }

    public void Dispose() => client.Dispose();
    private sealed class AriaDownloadException(string message, bool canRefreshSource) : IOException(message)
    {
        public bool CanRefreshSource { get; } = canRefreshSource;
    }

    private sealed class AriaException(string message, bool missing = false) : IOException(message)
    {
        public bool Missing { get; } = missing;
    }
}
