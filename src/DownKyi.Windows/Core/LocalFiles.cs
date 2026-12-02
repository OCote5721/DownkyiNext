using System.Text.Json;
using System.Text.RegularExpressions;

namespace DownKyi.Windows.Core;

public static class LocalFiles
{
    public static T? Read<T>(string path)
    {
        if (!File.Exists(path))
            return default;
        using var file = File.OpenRead(path);
        return JsonSerializer.Deserialize(file, PersistenceJson.For<T>());
    }

    public static void Write<T>(string path, T data) =>
        WriteBytes(path, JsonSerializer.SerializeToUtf8Bytes(data, PersistenceJson.For<T>()));

    public static long? FileLength(string path)
    {
        try { return new FileInfo(path).Length; }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            return null;
        }
    }

    public static void WriteBytes(string path, byte[] data)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        string temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write))
            {
                file.Write(data);
                file.Flush(flushToDisk: true);
            }
            File.Move(temporary, path, overwrite: true);
        }
        finally { File.Delete(temporary); }
    }

    public static string SafeName(string value)
    {
        value = new string(value.Select(character => char.IsControl(character) ||
            "<>:\"/\\|?*".Contains(character) ? '_' : character).ToArray()).Trim().TrimEnd('.', ' ');
        if (value.Length == 0)
            value = "视频";
        if (Regex.IsMatch(value, @"^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)", RegexOptions.IgnoreCase))
            value = "_" + value;
        if (value.Length > 180)
            value = value[..(char.IsHighSurrogate(value[179]) ? 179 : 180)].TrimEnd('.', ' ');
        return value;
    }

    internal sealed record PublishCheckpoint(string Source, string Temporary, string Target,
        PublishedFileIdentity? Identity = null);

    private static bool InDirectory(string path, string directory) =>
        string.Equals(Path.GetDirectoryName(path), directory, StringComparison.OrdinalIgnoreCase);

    private static bool Matches(string path, PublishedFileIdentity? identity) =>
        identity is not null && File.Exists(path) && PublishedFileIdentity.Read(path) == identity;

    internal static string? RecoverPublication(string directory, string name, string checkpoint, CancellationToken ct,
        string? source = null)
    {
        var saved = Read<PublishCheckpoint>(checkpoint);
        if (saved?.Identity is null || source is not null && source != saved.Source ||
            !InDirectory(saved.Target, directory) || !InDirectory(saved.Temporary, directory))
            return null;
        if (Matches(saved.Target, saved.Identity))
            return saved.Target;
        if (!Matches(saved.Temporary, saved.Identity))
            return null;
        return MovePrepared(directory, name, checkpoint, saved, ct);
    }

    internal static PublishedFileIdentity? PublicationIdentity(string path, string checkpoint) =>
        Read<PublishCheckpoint>(checkpoint) is { Identity: { } identity } saved &&
            string.Equals(saved.Target, path, StringComparison.OrdinalIgnoreCase) && Matches(path, identity) ? identity : null;

    internal static bool IsSavedPublication(string path, string checkpoint, PublishedFileIdentity? identity = null) =>
        identity is null ? PublicationIdentity(path, checkpoint) is not null : Matches(path, identity);

    internal static void CleanPublication(string directory, string checkpoint)
    {
        var saved = Read<PublishCheckpoint>(checkpoint);
        if (saved is not null && InDirectory(saved.Temporary, directory) &&
            Path.GetFileName(saved.Temporary).StartsWith(".downkyi-", StringComparison.Ordinal) &&
            Matches(saved.Temporary, saved.Identity))
            File.Delete(saved.Temporary);
    }

    public static async Task<string> PublishAsync(string source, string directory, string name, string checkpoint, CancellationToken ct)
    {
        directory = Path.GetFullPath(directory);
        Directory.CreateDirectory(directory);
        if (RecoverPublication(directory, name, checkpoint, ct, source) is { } recovered)
            return recovered;

        string temporary = Path.Combine(directory, ".downkyi-" + Guid.NewGuid().ToString("N") + ".part");
        bool prepared = false;
        try
        {
            await using (var input = File.OpenRead(source))
            await using (var output = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 64 * 1024, useAsync: true))
            {
                await input.CopyToAsync(output, ct);
                output.Flush(flushToDisk: true);
            }
            var identity = PublishedFileIdentity.Read(temporary) ?? throw new IOException("找不到准备好的成品。");
            string target = Path.Combine(directory, SafeName(name) + Path.GetExtension(source));
            var saved = new PublishCheckpoint(source, temporary, target, Identity: identity);
            Write(checkpoint, saved);
            prepared = true;
            return MovePrepared(directory, name, checkpoint, saved, ct);
        }
        finally { if (!prepared) File.Delete(temporary); }
    }

    private static string MovePrepared(string directory, string name, string checkpoint, PublishCheckpoint saved, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        if (!File.Exists(saved.Target) && !Directory.Exists(saved.Target))
        {
            try { File.Move(saved.Temporary, saved.Target); return saved.Target; }
            catch (IOException) when (File.Exists(saved.Target) || Directory.Exists(saved.Target)) { }
        }

        string stem = SafeName(name);
        string extension = Path.GetExtension(saved.Source);
        for (int index = 1; ; index++)
        {
            ct.ThrowIfCancellationRequested();
            string target = Path.Combine(directory, stem + (index == 1 ? "" : $" ({index})") + extension);
            if (File.Exists(target) || Directory.Exists(target))
                continue;
            Write(checkpoint, saved with { Target = target });
            try { File.Move(saved.Temporary, target); return target; }
            catch (IOException) when (File.Exists(target) || Directory.Exists(target)) { }
        }
    }

    public static void RemoveWork(string path)
    {
        try
        {
            if (Directory.Exists(path))
                Directory.Delete(path, recursive: true);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}
