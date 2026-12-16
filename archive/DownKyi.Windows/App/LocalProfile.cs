using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;
using DownKyi.Windows.Core;

namespace DownKyi.Windows;

internal sealed class LocalProfile
{
    public string Root { get; } = ProfileRoot();
    private string SettingsPath => Path.Combine(Root, "settings.json");
    private string AccountPath => Path.Combine(Root, "account.dat");

    internal static string ProfileRoot()
    {
        string? testRoot = Environment.GetEnvironmentVariable("DOWNKYI_WINDOWS_PROFILE");
        return !string.IsNullOrWhiteSpace(testRoot) && Path.IsPathFullyQualified(testRoot) ? Path.GetFullPath(testRoot)
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DownKyi.Windows");
    }

    public Preferences Load() => LocalFiles.Read<Preferences>(SettingsPath) ?? new();
    public void Save(Preferences preferences) => LocalFiles.Write(SettingsPath, preferences);

    public LoginCookie[] ReadSession() => ReadSecret(AccountPath, ProfileJson.Default.LoginCookieArray) ?? [];
    public void WriteSession(LoginCookie[] cookies) => WriteSecret(AccountPath, cookies, ProfileJson.Default.LoginCookieArray);
    public void ClearSession() => File.Delete(AccountPath);

    private string AriaPath(AriaSettings settings)
    {
        string uri = Uri.TryCreate(settings.Address.Trim(), UriKind.Absolute, out var valid) ? valid.AbsoluteUri : settings.Address.Trim();
        string key = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(uri)));
        return Path.Combine(Root, "aria", key + ".dat");
    }

    public string AriaSecret(AriaSettings settings) => ReadSecret(AriaPath(settings), ProfileJson.Default.String) ?? "";
    public void SetAriaSecret(AriaSettings settings, string secret)
    {
        string path = AriaPath(settings);
        if (secret.Length == 0)
            File.Delete(path);
        else
            WriteSecret(path, secret, ProfileJson.Default.String);
    }

    private static T? ReadSecret<T>(string path, JsonTypeInfo<T> type)
    {
        if (!File.Exists(path))
            return default;
        byte[] data = TransformSecret(File.ReadAllBytes(path), protect: false);
        try { return JsonSerializer.Deserialize(data, type); }
        finally { CryptographicOperations.ZeroMemory(data); }
    }

    private static void WriteSecret<T>(string path, T value, JsonTypeInfo<T> type)
    {
        byte[] data = JsonSerializer.SerializeToUtf8Bytes(value, type);
        try { LocalFiles.WriteBytes(path, TransformSecret(data, protect: true)); }
        finally { CryptographicOperations.ZeroMemory(data); }
    }

    private static unsafe byte[] TransformSecret(byte[] data, bool protect)
    {
        const uint forbidUi = 1;
        fixed (byte* buffer = data)
        {
            var input = new DataBlob { Length = data.Length, Data = buffer };
            bool ok = protect
                ? CryptProtectData(in input, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, forbidUi, out var output)
                : CryptUnprotectData(in input, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, forbidUi, out output);
            try
            {
                if (!ok)
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                return new ReadOnlySpan<byte>(output.Data, output.Length).ToArray();
            }
            finally
            {
                if (output.Data != null)
                {
                    CryptographicOperations.ZeroMemory(new Span<byte>(output.Data, output.Length));
                    _ = LocalFree((IntPtr)output.Data);
                }
            }
        }
    }

    public static string Downloads()
    {
        var id = new Guid("374DE290-123F-4565-9164-39C4925E467B");
        if (SHGetKnownFolderPath(in id, 0, IntPtr.Zero, out var path) >= 0)
        {
            try { if (Marshal.PtrToStringUni(path) is { Length: > 0 } folder) return folder; }
            finally { Marshal.FreeCoTaskMem(path); }
        }
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
    }

    [DllImport("shell32.dll", ExactSpelling = true)]
    private static extern int SHGetKnownFolderPath(in Guid folder, uint flags, IntPtr token, out IntPtr path);

    [StructLayout(LayoutKind.Sequential)]
    private unsafe struct DataBlob
    {
        public int Length;
        public byte* Data;
    }

    [DllImport("crypt32.dll", ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CryptProtectData(in DataBlob input, IntPtr description, IntPtr entropy,
        IntPtr reserved, IntPtr prompt, uint flags, out DataBlob output);

    [DllImport("crypt32.dll", ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CryptUnprotectData(in DataBlob input, IntPtr description, IntPtr entropy,
        IntPtr reserved, IntPtr prompt, uint flags, out DataBlob output);

    [DllImport("kernel32.dll", ExactSpelling = true)]
    private static extern IntPtr LocalFree(IntPtr memory);
}

[JsonSerializable(typeof(LoginCookie[]))]
[JsonSerializable(typeof(string))]
internal sealed partial class ProfileJson : JsonSerializerContext;
