import Darwin
import Foundation

struct MediaPublication: Codable {
    private struct FileIdentity: Codable {
        let device: Int32
        let volumeUUID: String?
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
            device = info.st_dev
            volumeUUID = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }

        func matches(_ previous: Self) -> Bool {
            guard inode == previous.inode, size == previous.size, seconds == previous.seconds,
                  nanoseconds == previous.nanoseconds else { return false }
            if let expectedVolume = previous.volumeUUID { return volumeUUID == expectedVolume }
            return device == previous.device
        }
    }

    private var filename: String
    private let identity: FileIdentity

    private static func record(in work: URL) -> URL { work.appendingPathComponent("media-publication.json") }

    private static func stagedFile(in work: URL, to folder: URL) -> URL {
        folder.appendingPathComponent(".downkyi-\(work.lastPathComponent).pending")
    }

    private static func load(in work: URL) -> Self? {
        guard let data = try? Data(contentsOf: record(in: work)),
              let entry = try? JSONDecoder().decode(Self.self, from: data),
              !entry.filename.isEmpty, entry.filename != ".", entry.filename != "..",
              !entry.filename.contains("/") else { return nil }
        return entry
    }

    private func save(in work: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.record(in: work), options: .atomic)
    }

    static func mixesInWorkDirectory(_ work: URL, to folder: URL) -> Bool {
        var source = stat()
        var target = stat()
        // Keep a completed local mix when the destination is currently unavailable.
        guard stat(work.path, &source) == 0, stat(folder.path, &target) == 0 else { return true }
        guard source.st_dev == target.st_dev else { return false }
        return (try? folder.resourceValues(forKeys: [.volumeSupportsHardLinksKey]).volumeSupportsHardLinks) != false
    }

    static func prepareDirectOutput(in work: URL, to folder: URL) throws -> URL {
        let staged = stagedFile(in: work, to: folder)
        if unlink(staged.path) != 0, errno != ENOENT { throw posixFailure() }
        return staged
    }

    static func recordDirectOutput(in work: URL, to folder: URL, name: String, fileExtension: String) throws {
        let staged = stagedFile(in: work, to: folder)
        try recordStaged(staged, in: work, filename: "\(MediaDownloader.safeOutputName(name)).\(fileExtension)")
    }

    static func stage(_ output: URL, in work: URL, to destination: URL) throws -> Self {
        let staged = try prepareDirectOutput(in: work, to: destination.deletingLastPathComponent())
        if link(output.path, staged.path) != 0 {
            try FileManager.default.copyItem(at: output, to: staged)
        }
        return try recordStaged(staged, in: work, filename: destination.lastPathComponent)
    }

    @discardableResult
    private static func recordStaged(_ staged: URL, in work: URL, filename: String) throws -> Self {
        let identity = try FileIdentity(staged).unwrap("待保存成品无法读取。")
        let entry = Self(filename: filename, identity: identity)
        try entry.save(in: work)
        return entry
    }

    static func recover(in work: URL, to folder: URL) -> URL? {
        guard let entry = load(in: work) else { return nil }
        let destination = folder.appendingPathComponent(entry.filename)
        if FileIdentity(destination)?.matches(entry.identity) == true { return destination }
        let staged = stagedFile(in: work, to: folder)
        guard FileIdentity(staged)?.matches(entry.identity) == true,
              (try? renameWithoutReplacing(staged, to: destination)) == true else { return nil }
        return destination
    }

    static func hasCheckpoint(in work: URL) -> Bool { load(in: work) != nil }

    static func hasStagedOutput(in work: URL, to folder: URL) -> Bool {
        guard let entry = load(in: work) else { return false }
        return FileIdentity(stagedFile(in: work, to: folder))?.matches(entry.identity) == true
    }

    static func preserveOutput(_ output: URL, in work: URL, from folder: URL) throws -> Bool {
        guard let entry = load(in: work) else { return false }
        let candidates = [folder.appendingPathComponent(entry.filename), stagedFile(in: work, to: folder)]
        guard let source = candidates.first(where: { FileIdentity($0)?.matches(entry.identity) == true }) else { return false }
        let temporary = work.appendingPathComponent("retained-\(UUID().uuidString).pending")
        defer { try? FileManager.default.removeItem(at: temporary) }
        if link(source.path, temporary.path) != 0 { try FileManager.default.copyItem(at: source, to: temporary) }
        guard FileIdentity(source)?.matches(entry.identity) == true else {
            throw DownKyiError.message("原目录中的混流文件已变化，请重新选择目录重试。")
        }
        if rename(temporary.path, output.path) != 0 { throw posixFailure() }
        return true
    }

    static func publish(_ output: URL, as name: String, in work: URL, to folder: URL) throws -> URL {
        if let recovered = recover(in: work, to: folder) { return recovered }
        let staged = stagedFile(in: work, to: folder)
        var entry = hasStagedOutput(in: work, to: folder) ? load(in: work) : nil
        let stem = MediaDownloader.safeOutputName(name)
        for index in 1...10_000 {
            let suffix = index == 1 ? "" : " (\(index))"
            let destination = folder.appendingPathComponent("\(stem)\(suffix).\(output.pathExtension)")
            if FileManager.default.fileExists(atPath: destination.path) { continue }
            if var previous = entry {
                previous.filename = destination.lastPathComponent
                try previous.save(in: work)
                entry = previous
            } else {
                entry = try stage(output, in: work, to: destination)
            }
            if try renameWithoutReplacing(staged, to: destination) { return destination }
        }
        throw DownKyiError.message("此下载目录中有太多同名文件。")
    }

    static func cleanUp(in work: URL, to folder: URL) {
        AttachmentPublication.cleanStaging(in: work, to: folder)
        cleanStaging(in: work, to: folder)
        try? FileManager.default.removeItem(at: work)
    }

    static func cleanStaging(in work: URL, to folder: URL) {
        _ = unlink(stagedFile(in: work, to: folder).path)
    }

    private static func renameWithoutReplacing(_ source: URL, to destination: URL) throws -> Bool {
        if renameatx_np(AT_FDCWD, source.path, AT_FDCWD, destination.path, UInt32(RENAME_EXCL)) == 0 { return true }
        if errno == EEXIST { return false }
        throw posixFailure()
    }

    private static func posixFailure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
