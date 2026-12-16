using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;

namespace DownKyi.Windows.Core;

public sealed record TransferProgress(long Received, long? Total, double BytesPerSecond)
{
    public double? Fraction => Total is > 0 ? Math.Clamp(Received / (double)Total.Value, 0, 1) : null;
}

public sealed class HttpTransfer : IDisposable
{
    internal sealed record Checkpoint(string? ETag, DateTimeOffset? Date, long? Total, bool Complete = false);
    private readonly HttpClient client;
    private readonly NetworkSettings settings;
    public HttpTransfer(NetworkSettings settings, HttpMessageHandler? fixture = null)
    {
        this.settings = settings;
        client = new(fixture ?? new HttpClientHandler
        {
            UseCookies = false, Proxy = settings.CreateProxy(), UseProxy = settings.UseProxy,
            AutomaticDecompression = DecompressionMethods.None
        }, disposeHandler: fixture is null) { Timeout = TimeSpan.FromSeconds(30) };
    }

    public async Task DownloadAsync(IReadOnlyList<Uri> urls, string file, Action<TransferProgress> progress, CancellationToken ct)
    {
        if (urls.Count == 0)
            throw new InvalidOperationException("B 站未提供有效的下载地址。");
        string marker = file + ".http.json";
        var checkpoint = ReadCheckpoint(marker);
        var existing = new FileInfo(file);
        if (checkpoint?.Complete == true && existing.Exists && checkpoint.Total == existing.Length && existing.Length > 0)
            return;
        Exception? last = null;
        foreach (var url in urls)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                await DownloadOneAsync(url, file, marker, progress, ct);
                return;
            }
            catch (Exception error) when (error is HttpRequestException or IOException or OperationCanceledException && !ct.IsCancellationRequested)
            {
                last = error;
            }
        }
        throw new IOException(last is null ? "媒体下载失败，可继续任务重试。" : "媒体下载失败 · " + last.Message, last);
    }

    private async Task DownloadOneAsync(Uri url, string file, string marker, Action<TransferProgress> progress, CancellationToken ct)
    {
        var checkpoint = ReadCheckpoint(marker);
        var fileInfo = new FileInfo(file);
        long size = fileInfo.Exists ? fileInfo.Length : 0;
        var tag = checkpoint?.ETag is { } raw && EntityTagHeaderValue.TryParse(raw, out var etag) && !etag.IsWeak ? etag : null;
        bool resume = size > 0 && checkpoint?.Complete == false && (tag is not null || checkpoint.Date.HasValue) &&
            (checkpoint.Total is null || size < checkpoint.Total);

        for (int attempt = 0; attempt < 2; attempt++)
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, url);
            request.Headers.Referrer = new Uri(BilibiliClient.Referer);
            request.Headers.TryAddWithoutValidation("User-Agent", settings.ResolvedUserAgent);
            if (resume)
            {
                request.Headers.Range = new RangeHeaderValue(size, null);
                request.Headers.IfRange = tag is not null ? new RangeConditionHeaderValue(tag) : new RangeConditionHeaderValue(checkpoint!.Date!.Value);
            }
            using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, ct);
            var range = response.Content.Headers.ContentRange;
            if (resume && (response.StatusCode == HttpStatusCode.RequestedRangeNotSatisfiable ||
                response.StatusCode == HttpStatusCode.PartialContent &&
                (range?.Unit != "bytes" || range.From != size || range.To is not { } end ||
                 range.Length is not { } length || end != length - 1 || checkpoint!.Total is { } original && original != length ||
                 tag is not null && response.Headers.ETag is { } nextTag && !tag.Equals(nextTag) ||
                 tag is null && response.Content.Headers.LastModified is { } changed && changed != checkpoint!.Date)))
            {
                resume = false;
                continue;
            }

            response.EnsureSuccessStatusCode();
            bool append = resume && response.StatusCode == HttpStatusCode.PartialContent;
            if (!append && response.StatusCode != HttpStatusCode.OK)
                throw new IOException("媒体服务器返回了无效的下载响应。");
            if (response.Content.Headers.ContentType?.MediaType is "text/html" or "application/json")
                throw new IOException("媒体服务器没有返回音视频文件。");

            long? total = append ? range!.Length : response.Content.Headers.ContentLength;
            long received = append ? size : 0;
            string? validator = response.Headers.ETag is { IsWeak: false } currentTag ? currentTag.ToString() : append ? tag?.ToString() : null;
            var current = new Checkpoint(validator, response.Content.Headers.LastModified ?? (append ? checkpoint!.Date : null), total);
            if (!append)
            {
                File.Delete(marker);
                using var empty = File.Create(file);
            }
            LocalFiles.Write(marker, current);
            var time = Stopwatch.StartNew();
            long previousMark = received;
            await using (var output = new FileStream(file, FileMode.Append, FileAccess.Write, FileShare.Read, 65536, useAsync: true))
            await using (var input = await response.Content.ReadAsStreamAsync(ct))
            {
                byte[] buffer = new byte[128 * 1024];
                while (true)
                {
                    using var idle = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    idle.CancelAfter(TimeSpan.FromSeconds(30));
                    int count = await input.ReadAsync(buffer, idle.Token);
                    if (count == 0)
                        break;
                    await output.WriteAsync(buffer.AsMemory(0, count), ct);
                    received += count;
                    if (time.ElapsedMilliseconds >= 250)
                    {
                        progress(new(received, total, (received - previousMark) / time.Elapsed.TotalSeconds));
                        previousMark = received;
                        time.Restart();
                    }
                }
                output.Flush(flushToDisk: true);
            }
            if (received == 0 || (total is not null && total != received))
                throw new IOException("媒体文件下载不完整。");
            LocalFiles.Write(marker, current with { Complete = true, Total = received });
            progress(new(received, received, 0));
            return;
        }

        throw new IOException("媒体服务器返回的续传范围无效。");
    }

    private static Checkpoint? ReadCheckpoint(string path)
    {
        try { return LocalFiles.Read<Checkpoint>(path); }
        catch (System.Text.Json.JsonException) { return null; }
    }

    public void Dispose() => client.Dispose();
}
