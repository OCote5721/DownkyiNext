using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace DownKyi.Windows.Core;

internal sealed record PublishedFileIdentity(ulong Volume, Guid FileId, long Created)
{
    internal static bool MixesInWorkDirectory(string work, string destination)
    {
        // Opening the directory follows mounted volumes and junctions.
        using var source = OpenDirectory(work);
        using var target = OpenDirectory(destination);
        if (source.IsInvalid || target.IsInvalid)
            return true;
        return GetFileInformationByHandleEx(source, FileIdInfoClass, out var sourceInfo, FileIdInfoSize) &&
            GetFileInformationByHandleEx(target, FileIdInfoClass, out var targetInfo, FileIdInfoSize) &&
            sourceInfo.Volume == targetInfo.Volume &&
            GetVolumeInformationByHandleW(target, IntPtr.Zero, 0, IntPtr.Zero, IntPtr.Zero,
                out uint flags, IntPtr.Zero, 0) && (flags & SupportsHardLinks) != 0;
    }

    internal static bool TryCreateHardLink(string target, string source) =>
        CreateHardLinkW(target, source, IntPtr.Zero);

    public static PublishedFileIdentity? Read(string path)
    {
        try
        {
            using var handle = File.OpenHandle(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            if (!GetFileInformationByHandleEx(handle, FileIdInfoClass, out var info, FileIdInfoSize))
                throw new IOException("无法读取成品的文件身份。", new Win32Exception(Marshal.GetLastWin32Error()));
            return new(info.Volume, info.Id, File.GetCreationTimeUtc(handle).Ticks);
        }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
    }

    private const int FileIdInfoClass = 18;
    private const uint SupportsHardLinks = 0x00400000;
    private const uint OpenExisting = 3;
    private const uint BackupSemantics = 0x02000000;
    private static readonly uint FileIdInfoSize = (uint)Marshal.SizeOf<FileIdInfo>();

    private static SafeFileHandle OpenDirectory(string path) =>
        CreateFileW(Path.GetFullPath(path), 0, FileShare.ReadWrite | FileShare.Delete, IntPtr.Zero,
            OpenExisting, BackupSemantics, IntPtr.Zero);

    [StructLayout(LayoutKind.Sequential)]
    private struct FileIdInfo
    {
        public ulong Volume;
        public Guid Id;
    }

    [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int informationClass, out FileIdInfo info, uint size);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern SafeFileHandle CreateFileW(string path, uint access, FileShare shareMode, IntPtr security,
        uint creationDisposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetVolumeInformationByHandleW(SafeFileHandle file, IntPtr volumeName,
        uint volumeNameSize, IntPtr serialNumber, IntPtr maximumComponentLength, out uint flags,
        IntPtr fileSystemName, uint fileSystemNameSize);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateHardLinkW(string newFile, string existingFile, IntPtr security);
}
