import Foundation

enum Workspace {
    static var temp: URL {
        stagingDirectory(for: Bundle.main.bundleURL, applicationSupport: .applicationSupportDirectory)
    }

    static func downloadDirectory(for id: UUID, in root: URL) -> URL {
        root.appendingPathComponent("download-\(id.uuidString)", isDirectory: true)
    }

    static func stagingDirectory(for bundle: URL, applicationSupport: URL) -> URL {
        let parent = bundle.deletingLastPathComponent()
        let root = parent.deletingLastPathComponent()
        let manifest = root.appendingPathComponent("src/DownKyi.Mac/Package.swift")
        if bundle.pathExtension == "app", ["tmp", "release"].contains(parent.lastPathComponent),
           FileManager.default.fileExists(atPath: manifest.path) {
            return root.appendingPathComponent("tmp", isDirectory: true)
        }
        return applicationSupport.appendingPathComponent("DownKyi/Transfers", isDirectory: true)
    }

    static func ffmpeg(path: String = "") -> URL? {
        if !path.isEmpty {
            let configuredPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
            let expandedPath = (configuredPath as NSString).expandingTildeInPath
            guard expandedPath.hasPrefix("/"), isExecutable(expandedPath) else { return nil }
            return URL(fileURLWithPath: expandedPath)
        }

        return executable(named: "ffmpeg")
    }

    static func ffprobe(for ffmpeg: URL) -> URL? {
        let candidates = [ffmpeg, ffmpeg.resolvingSymlinksInPath()].map {
            $0.deletingLastPathComponent().appendingPathComponent("ffprobe")
        }
        return candidates.first { isExecutable($0.path) } ?? executable(named: "ffprobe")
    }

    private static func executable(named name: String) -> URL? {
        let searchPath = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        let directories = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"] + searchPath
        let candidates = directories.filter { $0.hasPrefix("/") }.map {
            URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(name)
        }
        return candidates.first { isExecutable($0.path) }
    }

    static func ffmpegUnavailableMessage(for path: String = "") -> String {
        if !path.isEmpty {
            return "设置中的 FFmpeg 路径不可用。请重新选择可执行文件，或清空路径以自动检测。"
        }
        return "找不到 FFmpeg。请在「设置 → 视频」选择 FFmpeg 可执行文件，或将 FFmpeg 加入 PATH。"
    }

    private static func isExecutable(_ path: String) -> Bool {
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        return files.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue && files.isExecutableFile(atPath: path)
    }
}

struct TransferMetrics: Sendable {
    var receivedBytes: Int64 = 0
    var totalBytes: Int64?
    var bytesPerSecond: Double?
    private let sampledAt = Date()

    var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, Double(receivedBytes) / Double(totalBytes))
    }

    var sizeLabel: String {
        let total = totalBytes.map { megabytes(Double($0)) } ?? "未知"
        return "\(megabytes(Double(receivedBytes))) / \(total) MB"
    }

    func speedLabel(at date: Date) -> String {
        guard let bytesPerSecond else { return "— MB/s" }
        let speed = date.timeIntervalSince(sampledAt) > 1.5 ? 0 : bytesPerSecond
        return "\(megabytes(speed)) MB/s"
    }

    private func megabytes(_ bytes: Double) -> String {
        (bytes / 1_000_000).formatted(.number.precision(.fractionLength(2)))
    }
}

enum TransferProgress: Sendable {
    case receiving(current: Int, total: Int, metrics: TransferMetrics)
    case muxing
}

struct MediaDownloader {
    let ffmpeg: URL?
    let tempDirectory: URL
    var transferConfiguration: URLSessionConfiguration = .ephemeral
    var userAgent = BilibiliClient.userAgent
    var aria2: Aria2Client?

    @MainActor
    func save(
        _ streams: MediaStreams, as name: String, to folder: URL, content: MediaContent = .both,
        videoContainer: VideoContainer = .mp4, keepLegacyFLV: Bool = false,
        jobID: UUID? = nil, interruption: DownloadInterruption? = nil,
        missingFFmpegMessage: String = Workspace.ffmpegUnavailableMessage(),
        retainPublication: Bool = false,
        fetchTextTracks: (() async throws -> [Attachment])? = nil,
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> URL {
        guard content != .attachmentsOnly else { throw DownKyiError.message("未选中音视频。") }
        let manager = FileManager.default
        let work = workDirectory(for: jobID ?? UUID())
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        var keepWork = false
        defer {
            let paused = Task.isCancelled && interruption?.shouldPause == true
            let resumable = jobID != nil && !Task.isCancelled && Self.hasTransferProgress(in: work)
            if !keepWork && !paused && !resumable { try? manager.removeItem(at: work) }
        }

        let includeVideo = content != .audioOnly
        let includeAudio = content != .videoOnly
        var outputExtension = includeVideo ? videoContainer.rawValue : "m4a"
        let input: MuxPlan.Input
        switch streams {
        case .dash(let video, let audio, let codec):
            if !includeVideo && audio.isEmpty { throw DownKyiError.message("B 站未提供独立音频流。") }
            let hasAudio = includeAudio && !audio.isEmpty
            let count = includeVideo && hasAudio ? 2 : 1
            if includeVideo {
                try await fetch(video, to: work.appendingPathComponent("video.m4s"), index: 1, total: count,
                                interruption: interruption, progress: progress)
            }
            if hasAudio {
                try await fetch(audio, to: work.appendingPathComponent("audio.m4s"), index: count, total: count,
                                interruption: interruption, progress: progress)
            }
            input = .dash(video: includeVideo, audio: hasAudio, hevc: codec == VideoCodec.hevc.rawValue)
        case .segments(let sources):
            guard !sources.isEmpty else { throw DownKyiError.message("B 站未提供媒体分段。") }
            for (offset, urls) in sources.enumerated() {
                let name = "segment-\(offset).media"
                try await fetch(urls, to: work.appendingPathComponent(name), index: offset + 1, total: sources.count,
                                interruption: interruption, progress: progress)
            }
            if includeVideo && videoContainer == .mp4 && keepLegacyFLV {
                let file = try FileHandle(forReadingFrom: work.appendingPathComponent("segment-0.media"))
                defer { try? file.close() }
                if try file.read(upToCount: 3) == Data("FLV".utf8) { outputExtension = "flv" }
            }
            input = .segments(count: sources.count, video: includeVideo, audio: includeAudio)
        }

        let plan = MuxPlan(input: input, fileExtension: outputExtension, textTracks: fetchTextTracks == nil ? [] : nil)
        progress(.muxing)
        do {
            try plan.save(in: work)
            let saved = try await Self.finishMix(plan, ffmpeg: ffmpeg, in: work, name: name, folder: folder,
                missingFFmpegMessage: missingFFmpegMessage, retainPublication: retainPublication, fetchTextTracks: fetchTextTracks)
            keepWork = retainPublication
            return saved
        } catch {
            try Task.checkCancellation()
            keepWork = true
            throw DownKyiError.message("\(error.localizedDescription)\n中间文件已保留在 \(work.path)")
        }
    }

    @MainActor
    static func finishMix(_ checkpoint: MuxPlan, ffmpeg: URL?, in work: URL, name: String, folder: URL,
                          missingFFmpegMessage: String = Workspace.ffmpegUnavailableMessage(),
                          retainPublication: Bool = false,
                          fetchTextTracks: (() async throws -> [Attachment])? = nil) async throws -> URL {
        var plan = checkpoint
        let output = plan.output(in: work)
        try Task.checkCancellation()
        if let saved = MediaPublication.recover(in: work, to: folder) {
            if !retainPublication { MediaPublication.cleanUp(in: work, to: folder) }
            return saved
        }
        if !MediaPublication.hasStagedOutput(in: work, to: folder)
            && (!plan.outputReady || TransferCheckpoint.size(of: output) <= 0) {
            if plan.textTracks == nil && (plan.fileExtension == "mkv" || fetchTextTracks != nil) {
                let fetch = try fetchTextTracks.unwrap("找不到待封装的字幕和弹幕设置。")
                let tracks = try await fetch()
                try Task.checkCancellation()
                try plan.stageTextTracks(tracks, in: work)
            }
            let executable = try ffmpeg.unwrap(missingFFmpegMessage)
            try? FileManager.default.removeItem(at: output)
            let processor = MediaDownloader(ffmpeg: executable, tempDirectory: work)
            do {
                _ = try await processor.mux(plan.arguments(in: work), in: work, fileExtension: plan.fileExtension)
            } catch {
                try? FileManager.default.removeItem(at: output)
                throw error
            }
            plan.outputReady = true
            try plan.save(in: work)
        }
        try Task.checkCancellation()
        let saved: URL
        do { saved = try MediaPublication.publish(output, as: name, in: work, to: folder) }
        catch { throw DownKyiError.message("无法保存成品。\n\(error.localizedDescription)") }
        if !retainPublication { MediaPublication.cleanUp(in: work, to: folder) }
        return saved
    }

    @MainActor
    func mux(_ inputs: [String], in work: URL, fileExtension: String = "mp4") async throws -> URL {
        try Task.checkCancellation()
        let output = work.appendingPathComponent("output.\(fileExtension)")
        let log = work.appendingPathComponent("ffmpeg.log")
        try Data().write(to: log)
        let errors = try FileHandle(forWritingTo: log)
        defer { try? errors.close() }

        let process = Process()
        process.executableURL = try ffmpeg.unwrap(Workspace.ffmpegUnavailableMessage())
        process.currentDirectoryURL = work
        var environment = ProcessInfo.processInfo.environment
        environment["TMPDIR"] = work.path
        process.environment = environment
        let format: [String]
        switch fileExtension {
        case "flv": format = ["-f", "flv"]
        case "mkv": format = ["-default_mode", "passthrough", "-f", "matroska"]
        case "srt", "ass": format = ["-f", fileExtension]
        default: format = ["-strict", "-2", "-movflags", "+faststart", "-f", "mp4"]
        }
        process.arguments = ["-hide_banner", "-loglevel", "error", "-nostdin", "-n"]
            + inputs + format + [output.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors

        let status = try await MediaCommand.run(process)

        try Task.checkCancellation()
        guard process.terminationReason == .exit, status == 0 else {
            let reader = try FileHandle(forReadingFrom: log)
            defer { try? reader.close() }
            let message = String(decoding: try reader.read(upToCount: 1600) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw DownKyiError.message("FFmpeg 混流失败（\(status)）。\n\(message)")
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: output.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular,
              (attributes?[.size] as? NSNumber)?.int64Value ?? 0 > 0 else {
            throw DownKyiError.message("FFmpeg 没有生成有效的输出文件。")
        }
        return output
    }

    func workDirectory(for id: UUID) -> URL {
        Workspace.downloadDirectory(for: id, in: tempDirectory)
    }

    static func hasTransferProgress(in work: URL) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)) ?? []
        return files.contains { file in
            switch file.pathExtension {
            case "m4s", "media": return TransferCheckpoint.size(of: file) > 0
            case "aria2", "aria2-gid": return true
            default: return false
            }
        }
    }

    private func fetch(_ urls: [URL], to local: URL, index: Int, total: Int,
                       interruption: DownloadInterruption?,
                       progress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        try Task.checkCancellation()
        if let checkpoint = TransferCheckpoint.load(for: local), let bytes = checkpoint.completed, bytes > 0,
           urls.contains(where: { TransferCheckpoint.identity(of: $0) == checkpoint.identity }),
           TransferCheckpoint.size(of: local) == bytes {
            progress(.receiving(current: index, total: total, metrics: .init(receivedBytes: bytes, totalBytes: bytes)))
            return
        }
        if let aria2 {
            progress(.receiving(current: index, total: total, metrics: .init()))
            try await aria2.download(urls, to: local, tempRoot: tempDirectory, userAgent: userAgent, interruption: interruption) {
                progress(.receiving(current: index, total: total, metrics: $0))
            }
            if let url = urls.first {
                try TransferCheckpoint(identity: TransferCheckpoint.identity(of: url), validator: nil,
                                       completed: TransferCheckpoint.size(of: local)).save(for: local)
            }
            return
        }
        var lastError: Error?
        var candidates = urls
        if let checkpoint = TransferCheckpoint.load(for: local), checkpoint.validator != nil,
           let index = candidates.firstIndex(where: { TransferCheckpoint.identity(of: $0) == checkpoint.identity }), index > 0 {
            candidates.insert(candidates.remove(at: index), at: 0)
        }
        for url in candidates {
            try Task.checkCancellation()
            progress(.receiving(current: index, total: total, metrics: .init()))
            do {
                var request = URLRequest(url: url, timeoutInterval: 45)
                request.setValue(BilibiliClient.referer, forHTTPHeaderField: "Referer")
                request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                let report: @Sendable (TransferMetrics) -> Void = {
                    progress(.receiving(current: index, total: total, metrics: $0))
                }
                do {
                    try await FileTransfer.run(request, to: local, configuration: transferConfiguration, progress: report)
                } catch TransferResumeError.invalidRange {
                    try await FileTransfer.run(request, to: local, configuration: transferConfiguration,
                                               allowResume: false, progress: report)
                }
                return
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        throw lastError ?? DownKyiError.message("B 站未提供有效的媒体下载地址。")
    }

    static func safeOutputName(_ name: String) -> String {
        let disallowed = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let clean = name.components(separatedBy: disallowed).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let stem = clean.isEmpty ? "哔哩下载" : clean
        var bounded = ""
        var byteCount = 0
        for character in stem {
            byteCount += String(character).utf8.count
            if byteCount > 200 { break }
            bounded.append(character)
        }
        return bounded.isEmpty ? "哔哩下载" : bounded
    }

    static func moveResult(_ output: URL, name: String, into folder: URL) throws -> URL {
        let bounded = safeOutputName(name)
        let manager = FileManager.default
        for index in 1...10_000 {
            let suffix = index == 1 ? "" : " (\(index))"
            let destination = folder.appendingPathComponent("\(bounded)\(suffix).\(output.pathExtension)", isDirectory: false)
            do {
                try manager.moveItem(at: output, to: destination)
                return destination
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                continue
            }
        }
        throw DownKyiError.message("此下载目录中有太多同名文件。")
    }
}

final class FileTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let file: FileHandle
    private let target: URL
    private let identity: String
    private let requestedOffset: Int64
    private var validator: String?
    private let progress: @Sendable (TransferMetrics) -> Void
    private let continuation: CheckedContinuation<Void, Error>
    private var failure: Error?
    private var expected: Int64 = -1
    private var received: Int64 = 0
    private var lastUpdate = ProcessInfo.processInfo.systemUptime
    private var lastReceived: Int64 = 0
    private var speed: Double?

    private init(file: FileHandle, target: URL, identity: String, offset: Int64, validator: String?,
                 progress: @escaping @Sendable (TransferMetrics) -> Void,
                 continuation: CheckedContinuation<Void, Error>) {
        self.file = file
        self.target = target
        self.identity = identity
        requestedOffset = offset
        self.validator = validator
        self.progress = progress
        self.continuation = continuation
    }

    static func run(_ request: URLRequest, to destination: URL,
                    configuration: URLSessionConfiguration = .ephemeral,
                    allowResume: Bool = true,
                    progress: @escaping @Sendable (TransferMetrics) -> Void) async throws {
        try Task.checkCancellation()
        let url = try request.url.unwrap("媒体地址无效。")
        let identity = TransferCheckpoint.identity(of: url)
        let checkpoint = TransferCheckpoint.load(for: destination)
        let validator = allowResume && checkpoint?.identity == identity ? checkpoint?.validator : nil
        let offset = validator == nil ? 0 : TransferCheckpoint.size(of: destination)
        var request = request
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            request.setValue(validator, forHTTPHeaderField: "If-Range")
        }
        if !FileManager.default.fileExists(atPath: destination.path) { try Data().write(to: destination) }
        let file = try FileHandle(forWritingTo: destination)
        let cancellation = TransferCancellation()
        let configuration = configuration.copy() as? URLSessionConfiguration ?? .ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = FileTransfer(file: file, target: destination, identity: identity,
                                            offset: offset, validator: validator, progress: progress,
                                            continuation: continuation)
                let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
                let task = session.dataTask(with: request)
                cancellation.start(task)
            }
        } onCancel: {
            cancellation.cancel()
        }
        try Task.checkCancellation()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status == 416 && requestedOffset > 0 {
            failure = TransferResumeError.invalidRange
            completionHandler(.cancel)
            return
        }
        guard let http, (status == 200 || status == 206),
              response.mimeType != "text/html", response.mimeType != "application/json" else {
            failure = DownKyiError.message("媒体服务器未返回音视频文件（HTTP \(status)）。")
            completionHandler(.cancel)
            return
        }
        do {
            let responseValidator = TransferCheckpoint.validator(in: http)
            let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
            if status == 206 {
                guard requestedOffset > 0, encoding == "identity",
                      let length = TransferCheckpoint.rangeTotal(in: http, startingAt: requestedOffset),
                      responseValidator == nil || responseValidator == validator else {
                    throw TransferResumeError.invalidRange
                }
                try file.seek(toOffset: UInt64(requestedOffset))
                received = requestedOffset
                expected = length
            } else {
                try file.truncate(atOffset: 0)
                expected = encoding == "identity" ? response.expectedContentLength : -1
                validator = encoding == "identity" ? responseValidator : nil
            }
            lastReceived = received
            try TransferCheckpoint(identity: identity, validator: validator).save(for: target)
            lastUpdate = ProcessInfo.processInfo.systemUptime
            progress(.init(receivedBytes: received, totalBytes: expected > 0 ? expected : nil))
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do {
            try file.write(contentsOf: data)
            received += Int64(data.count)
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = now - lastUpdate
            if lastReceived == 0 || elapsed >= 0.25 {
                speed = Double(received - lastReceived) / max(0.05, elapsed)
                progress(.init(receivedBytes: received, totalBytes: expected > 0 ? expected : nil,
                               bytesPerSecond: speed))
                lastUpdate = now
                lastReceived = received
            }
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        do { try file.close() } catch { failure = failure ?? error }

        if let failure = failure ?? error {
            continuation.resume(throwing: failure)
        } else if received == 0 || (expected > 0 && received != expected) {
            continuation.resume(throwing: DownKyiError.message("媒体文件不完整。"))
        } else {
            do {
                try TransferCheckpoint(identity: identity, validator: validator, completed: received).save(for: target)
                progress(.init(receivedBytes: received, totalBytes: received, bytesPerSecond: speed))
                continuation.resume()
            } catch { continuation.resume(throwing: error) }
        }
    }
}

private final class TransferCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false

    func start(_ task: URLSessionDataTask) {
        lock.lock()
        defer { lock.unlock() }
        self.task = task
        if cancelled { task.cancel() }
        else { task.resume() }
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        task?.cancel()
    }
}
