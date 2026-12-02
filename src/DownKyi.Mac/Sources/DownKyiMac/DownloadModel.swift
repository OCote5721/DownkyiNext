import AppKit
import Foundation
import SwiftUI

struct SavedDownload: Identifiable, Codable {
    let path: String
    let date: Date
    var partNumber: Int?
    var completedKey: DownloadKey?
    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
}

@MainActor
final class DownloadModel: ObservableObject {
    struct FFmpegDownloadWarning {
        let message: String
        let proceed: () -> Void
    }

    @Published var input = "" {
        didSet { inputIsValid = BiliInput.recognize(input) != nil }
    }
    @Published var preferences: DownloadPreferences {
        didSet {
            preferences.save(to: defaults)
            if preferences.network != oldValue.network { client.configure(preferences.network) }
            if preferences.historySort != oldValue.historySort { updateSortedHistory() }
        }
    }
    @Published var selected = Set<Int64>()
    @Published private(set) var item: MediaItem?
    @Published var downloadFolderPath: String {
        didSet { defaults.set(downloadFolderPath.isEmpty ? nil : downloadFolderPath, forKey: "downloadFolder") }
    }
    @Published private(set) var history: [SavedDownload] = [] {
        didSet { updateSortedHistory() }
    }
    private(set) var sortedHistory: [SavedDownload] = []
    @Published private(set) var isSearching = false
    @Published private(set) var isParsingStreams = false
    @Published private(set) var playback = [Int64: PlaybackOptions]()
    @Published private(set) var playbackErrors = [Int64: String]()
    @Published private(set) var isDownloading = false
    @Published private(set) var isLoggedIn = false
    @Published private(set) var status = ""
    @Published private(set) var queue = [QueuedDownload]()
    @Published private(set) var queuePersistenceError: String?
    @Published var searchError: String?
    @Published var ffmpegWarning: FFmpegDownloadWarning?
    let client: BilibiliClient
    private let defaults: UserDefaults
    let defaultStagingDirectory: URL
    private let queueFile: URL?
    private var inputIsValid = false
    private var jobs = [UUID: DownloadJob]()
    private var quitting = false
    private var pending = [DownloadJob]()
    private var running = [UUID: Task<Void, Never>]()
    private var activeKeys = Set<DownloadKey>()
    private var receivingMedia = Set<UUID>()
    private var drainSucceeded = true
    private var quitWhenDrained = false

    init(client: BilibiliClient = BilibiliClient(accountStore: LoginStore()), defaults: UserDefaults = .standard,
         tempDirectory: URL = Workspace.temp, queueFile: URL? = nil) {
        self.client = client
        self.defaults = defaults
        self.defaultStagingDirectory = tempDirectory
        self.queueFile = queueFile
        let options = DownloadPreferences.load(from: defaults)
        preferences = options
        client.configure(options.network)
        isLoggedIn = client.isLoggedIn
        downloadFolderPath = defaults.string(forKey: "downloadFolder") ?? ""
        if let data = defaults.data(forKey: "downloadHistory"),
           let saved = try? JSONDecoder().decode([SavedDownload].self, from: data) {
            history = saved
        }
        updateSortedHistory()
        restoreQueue()
    }

    private func updateSortedHistory() {
        switch preferences.historySort {
        case .recent: sortedHistory = history
        case .partNumber:
            sortedHistory = history.sorted { ($0.partNumber ?? Int.max, -$0.date.timeIntervalSince1970)
                < ($1.partNumber ?? Int.max, -$1.date.timeIntervalSince1970) }
        case .name:
            sortedHistory = history.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent)
                == .orderedAscending }
        }
    }

    var canSearch: Bool { inputIsValid && !isSearching && !isParsingStreams }

    var canDownload: Bool {
        !selected.isEmpty && (preferences.content != .attachmentsOnly || preferences.hasAttachments)
    }

    func watchClipboard() async {
        let clipboard = NSPasteboard.general
        var version = clipboard.changeCount
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(750)) }
            catch { return }
            guard clipboard.changeCount != version else { continue }
            version = clipboard.changeCount
            guard !isSearching, !isParsingStreams, let text = clipboard.string(forType: .string),
                  text.utf8.count < 8192, text != input, BiliInput.recognize(text) != nil else { continue }
            input = text
            if preferences.autoParseClipboard { search() }
        }
    }

    func search(downloadAll: Bool = false) {
        guard canSearch else { return }
        isSearching = true
        let text = input
        let options = preferences
        item = nil
        selected = []
        playback = [:]
        playbackErrors = [:]
        searchError = nil
        status = ""
        Task {
            do {
                let result = try await client.search(text)
                item = result
                selected = downloadAll ? Set(result.parts.map(\.id)) : options.parseScope.selection(in: result)
                isSearching = false
                if options.autoParseStreams && options.content != .attachmentsOnly {
                    await parse(result.parts.filter { selected.contains($0.id) }, defaults: options.qualityChoice)
                }
                if downloadAll || options.autoDownload { startDownload() }
            } catch {
                searchError = error.localizedDescription
                isSearching = false
            }
        }
    }

    func parseSelectedStreams() {
        guard !isSearching, !isParsingStreams, let item else { return }
        let parts = item.parts.filter { selected.contains($0.id) }
        let defaults = preferences.qualityChoice
        Task { await parse(parts, defaults: defaults) }
    }

    private func parse(_ parts: [MediaPart], defaults: QualityChoice) async {
        guard !parts.isEmpty, !isParsingStreams else { return }
        isParsingStreams = true
        defer { isParsingStreams = false }
        var parsed = 0
        for (index, part) in parts.enumerated() {
            status = "正在解析播放流（\(index + 1)/\(parts.count)）"
            playbackErrors[part.id] = nil
            do {
                playback[part.id] = try await client.playbackOptions(for: part, defaults: defaults)
                parsed += 1
            } catch {
                playback[part.id] = nil
                playbackErrors[part.id] = error.localizedDescription
            }
        }
        status = "已解析 \(parsed)/\(parts.count) 个分集的播放流。"
    }

    func selectQuality(_ quality: Int, for id: Int64) { playback[id]?.selectQuality(quality) }
    func selectAudio(_ audio: AudioQuality?, for id: Int64) { playback[id]?.audio = audio }
    func selectCodec(_ codec: Int?, for id: Int64) { playback[id]?.codec = codec }

    func removeHistory(_ entry: SavedDownload) {
        history.removeAll { $0.id == entry.id }
        saveHistory()
    }

    func clearHistory() {
        history.removeAll()
        saveHistory()
    }

    func chooseFolder() {
        showDownloadFolderPicker { _ in }
    }

    var stagingDirectory: URL { preferences.stagingDirectory ?? defaultStagingDirectory }

    let defaultDownloadFolder = URL.downloadsDirectory
    var folder: URL { resolvedDownloadFolder ?? defaultDownloadFolder }

    var resolvedDownloadFolder: URL? {
        let value = downloadFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return defaultDownloadFolder }
        let path = (value as NSString).expandingTildeInPath
        return path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
    }

    func chooseStagingDirectory() {
        showFolderPicker(title: "选择本机中转目录", current: stagingDirectory) { [weak self] url in
            self?.preferences.stagingDirectory = url
        }
    }

    private func showDownloadFolderPicker(completion: @escaping (URL) -> Void) {
        showFolderPicker(title: "选择下载目录", current: folder) { [weak self] url in
            self?.downloadFolderPath = url.path
            completion(url)
        }
    }

    private func showFolderPicker(title: String, current: URL, completion: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.directoryURL = current
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            completion(url)
        }
    }

    func syncLogin() {
        let loggedIn = client.isLoggedIn
        if loggedIn != isLoggedIn {
            playback = [:]
            playbackErrors = [:]
        }
        isLoggedIn = loggedIn
    }

    func logout() {
        do {
            try client.clearSavedLogin()
            client.logout()
            syncLogin()
        } catch {
            status = "无法清除本地登录文件，退出账号失败。"
        }
    }

    func startDownload() {
        guard ffmpegWarning == nil, !isSearching, !isParsingStreams, canDownload else { return }
        if preferences.keepDownloadFolder {
            guard let folder = resolvedDownloadFolder else {
                status = "请在「设置 → 常规」填写有效的下载目录。"
                return
            }
            download(to: folder)
        } else {
            showDownloadFolderPicker { [weak self] in self?.download(to: $0) }
        }
    }

    private func download(to folder: URL) {
        guard ffmpegWarning == nil, !isSearching, !isParsingStreams, let item, canDownload else { return }
        let parts = item.parts.filter { selected.contains($0.id) }
        let options = preferences
        let playback = playback
        if options.network.usesProxy && options.network.proxy == nil {
            status = "请先在「设置」中填写有效的代理地址和端口。"
            return
        }
        if options.content != .attachmentsOnly && options.aria2.enabled && options.aria2.endpoint == nil {
            status = "请在设置里填写有效的 Aria2 RPC 地址。"
            return
        }
        if options.content != .attachmentsOnly && Workspace.ffmpeg(path: options.ffmpegPath) == nil {
            let message = Workspace.ffmpegUnavailableMessage(for: options.ffmpegPath)
            ffmpegWarning = FFmpegDownloadWarning(message: message) { [weak self] in
                self?.enqueue(item, parts: parts, options: options, playback: playback, to: folder)
            }
            return
        }
        enqueue(item, parts: parts, options: options, playback: playback, to: folder)
    }

    private func enqueue(_ item: MediaItem, parts: [MediaPart], options: DownloadPreferences,
                         playback: [Int64: PlaybackOptions], to folder: URL) {
        var options = options
        options.prepareForEnqueue()
        let choice = options.qualityChoice
        let keyedContainer: VideoContainer? = options.includesVideo && options.videoContainer == .mkv
            && !options.embedsTextTracks ? .mkv : nil
        let partialEmbedding = options.subtitleFormat != .none && options.danmakuFormat != .none
            && options.embedsMKVSubtitles != options.embedsMKVDanmaku
        if !isDownloading {
            drainSucceeded = true
            quitWhenDrained = true
        }
        var added = 0
        var duplicates = 0
        for part in parts {
            let selection = playback[part.id]
            let key = DownloadKey(
                kind: part.kind.rawValue, cid: part.cid, folder: folder.resolvingSymlinksInPath().path,
                quality: selection == nil ? choice.quality.rawValue : selection?.quality,
                codec: selection == nil ? choice.codec.rawValue : selection?.codec,
                audio: selection == nil ? choice.audio.rawValue : selection?.audio?.rawValue,
                content: options.content, cover: options.saveCover, subtitle: options.subtitleFormat != .none,
                danmaku: options.danmakuFormat != .none, convertFLV: true,
                embeddedText: options.embedsTextTracks ? true : nil,
                videoContainer: keyedContainer,
                subtitleFormat: options.subtitleFormat == .ass ? .ass : nil,
                danmakuFormat: options.danmakuFormat == .srt ? .srt : nil,
                embedsOnlySubtitles: partialEmbedding ? options.embedsMKVSubtitles : nil
            )
            if activeKeys.contains(key) || history.contains(where: {
                $0.completedKey == key && FileManager.default.fileExists(atPath: $0.path)
            }) {
                duplicates += 1
                continue
            }
            let id = UUID()
            let title = item.parts.count == 1 ? item.title : "\(item.title) · P\(part.number) \(part.title)"
            activeKeys.insert(key)
            let job = DownloadJob(id: id, key: key, item: item, part: part, options: options,
                                  selection: selection?.selection, folder: folder)
            queue.append(QueuedDownload(id: id, title: title, mediaDetails: job.mediaDetails))
            jobs[id] = job
            pending.append(job)
            added += 1
        }
        if added > 0 {
            quitWhenDrained = quitWhenDrained && options.afterDownload == .quit
        }
        status = duplicates == 0 ? "已加入 \(added) 项下载任务。" : "已加入 \(added) 项，跳过 \(duplicates) 个重复任务。"
        persistQueue()
        pumpQueue()
    }

    private func pumpQueue() {
        while !quitting && running.count < preferences.concurrentDownloads && !pending.isEmpty {
            let job = pending.removeFirst()
            update(job.id) {
                $0.state = .running
                $0.status = job.retryAttachments == true ? "正在重试附件" : "正在解析播放流"
            }
            running[job.id] = Task { await run(job) }
        }
        isDownloading = !running.isEmpty || !pending.isEmpty
    }

    func pause(_ id: UUID) {
        guard let job = jobs[id], let row = queue.first(where: { $0.id == id }) else { return }
        switch row.state {
        case .waiting:
            pending.removeAll { $0.id == id }
            update(id) { $0.state = .paused; $0.status = "已暂停" }
            pumpQueue()
        case .running:
            job.interruption.setPaused(true)
            update(id) { $0.state = .pausing; $0.status = "正在暂停…"; $0.metrics = nil; $0.fraction = nil }
            running[id]?.cancel()
        default:
            return
        }
        persistQueue()
    }

    func resume(_ id: UUID) {
        guard let job = jobs[id], queue.first(where: { $0.id == id })?.state == .paused else { return }
        job.interruption.setPaused(false)
        update(id) { $0.state = .waiting; $0.status = "等待继续下载"; $0.errors = [] }
        pending.append(job)
        pumpQueue()
    }

    func pauseAll() {
        for id in queue.filter({ $0.state == .waiting || $0.state == .running }).map(\.id) { pause(id) }
    }

    func resumeAll() {
        for id in queue.filter({ $0.state == .paused }).map(\.id) { resume(id) }
    }

    func prepareToQuit() async {
        quitting = true
        pauseAll()
        while !running.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        persistQueue()
    }

    func cancel(_ id: UUID) {
        guard let job = jobs[id], let row = queue.first(where: { $0.id == id }),
              row.state.isActive || row.canRetryTransfer else { return }
        job.interruption.setPaused(false)
        drainSucceeded = false
        update(id) {
            $0.state = .cancelling; $0.status = "正在取消…"; $0.metrics = nil; $0.fraction = nil
            $0.canRetryTransfer = false
        }
        if let task = running[id] {
            task.cancel()
        } else {
            pending.removeAll { $0.id == id }
            jobs[id] = nil
            for url in job.outputs { record(url, part: job.part, key: nil) }
            persistQueue()
            let work = workDirectory(for: job)
            Task {
                let aria = try? ariaClient(for: job)
                await aria?.discardWork(in: work)
                MediaPublication.cleanUp(in: work, to: job.folder)
                activeKeys.remove(job.key)
                update(id) { $0.state = .cancelled; $0.status = "已取消" }
            }
            pumpQueue()
        }
    }

    func cancelAll() {
        for id in queue.filter({ $0.state.isActive }).map(\.id) { cancel(id) }
    }

    private func workDirectory(for job: DownloadJob) -> URL {
        Workspace.downloadDirectory(for: job.id, in: job.options.stagingDirectory ?? defaultStagingDirectory)
    }

    private func ariaClient(for job: DownloadJob) throws -> Aria2Client? {
        var options = job.options.aria2
        guard options.enabled, job.options.content != .attachmentsOnly else { return nil }
        if options.secret.isEmpty && options.endpoint == preferences.aria2.endpoint {
            options.secret = preferences.aria2.secret
        }
        return try Aria2Client(options)
    }

    private func restoreQueue() {
        guard let queueFile, FileManager.default.fileExists(atPath: queueFile.path) else { return }
        do {
            let saved = try JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: queueFile))
            var recoveredWork: [(URL, URL)] = []
            for var job in saved where jobs[job.id] == nil && activeKeys.insert(job.key).inserted {
                let title = job.item.parts.count == 1 ? job.item.title : "\(job.item.title) · P\(job.part.number) \(job.part.title)"
                let directory = workDirectory(for: job)
                let recovered = MediaPublication.recover(in: directory, to: job.folder)
                if let recovered {
                    if !job.outputs.contains(recovered) { job.outputs.insert(recovered, at: 0) }
                    job.mediaOutput = recovered
                    if job.options.embedsMP4Subtitle {
                        job.embeddedSubtitleLanguage = MuxPlan.load(in: directory)?.textTracks?.first?.language
                            ?? job.embeddedSubtitleLanguage
                    }
                    job.retryTransfer = nil
                    recoveredWork.append((directory, job.folder))
                    if job.retryAttachments != true { job.retryError = nil }
                }
                if let media = job.mediaOutput, !job.hasOutstandingAttachments,
                   FileManager.default.fileExists(atPath: media.path) {
                    for url in job.outputs where FileManager.default.fileExists(atPath: url.path) {
                        record(url, part: job.part, key: url == media ? job.key : nil)
                    }
                    if recovered == nil { recoveredWork.append((directory, job.folder)) }
                    activeKeys.remove(job.key)
                    queue.append(QueuedDownload(id: job.id, title: title, state: .completed,
                                                status: "已恢复保存结果", mediaDetails: job.mediaDetails))
                    continue
                }
                jobs[job.id] = job
                if let error = job.retryError, job.retryTransfer == true {
                    queue.append(QueuedDownload(id: job.id, title: title, state: .failed, status: "下载中断 · 可继续",
                                                errors: [error], canRetryTransfer: true, mediaDetails: job.mediaDetails))
                } else if let error = job.retryError, job.retryAttachments == true {
                    queue.append(QueuedDownload(id: job.id, title: title, state: .failed, status: "附件失败 · 可重试",
                                                errors: [error], canRetryAttachments: true, mediaDetails: job.mediaDetails))
                } else if let error = job.retryError, let plan = MuxPlan.load(in: directory) {
                    let status = plan.outputReady ? "保存失败 · 可重试" : "混流失败 · 可重试"
                    queue.append(QueuedDownload(id: job.id, title: title, state: .failed, status: status,
                                                errors: [error], retryDirectory: directory, mediaDetails: job.mediaDetails))
                } else {
                    let status = recovered == nil ? "已恢复 · 等待继续" : "成品已恢复 · 待保存附件"
                    queue.append(QueuedDownload(id: job.id, title: title, state: .paused, status: status,
                                                mediaDetails: job.mediaDetails))
                }
            }
            if !recoveredWork.isEmpty && persistQueue() {
                for (work, folder) in recoveredWork { MediaPublication.cleanUp(in: work, to: folder) }
            }
        } catch {
            queuePersistenceError = "无法读取上次的下载队列。"
        }
    }

    @discardableResult
    private func persistQueue() -> Bool {
        guard let queueFile else { return true }
        do {
            let checkpoints = queue.compactMap { jobs[$0.id] }.map { job in
                var saved = job
                saved.options.aria2.secret = ""
                return saved
            }
            try FileManager.default.createDirectory(at: queueFile.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(checkpoints).write(to: queueFile, options: .atomic)
            queuePersistenceError = nil
            return true
        } catch {
            queuePersistenceError = "无法保存下载队列，重启后可能无法恢复当前任务。"
            return false
        }
    }

    func clearFinishedJobs() {
        queue.removeAll { !$0.state.isActive && $0.retryDirectory == nil && !$0.canRetryAttachments && !$0.canRetryTransfer }
    }

    func retryTransfer(_ id: UUID) {
        guard let job = jobs[id], job.retryTransfer == true,
              queue.first(where: { $0.id == id })?.state == .failed else { return }
        update(id) { $0.state = .waiting; $0.status = "等待继续下载"; $0.errors = [] }
        pending.append(job)
        pumpQueue()
    }

    func retryAttachments(_ id: UUID) {
        guard let job = jobs[id], job.retryAttachments == true,
              queue.first(where: { $0.id == id })?.state == .failed else { return }
        update(id) { $0.state = .waiting; $0.status = "等待重试附件"; $0.errors = [] }
        pending.append(job)
        pumpQueue()
    }

    func retryMix(_ id: UUID) {
        guard let job = jobs[id], queue.first(where: { $0.id == id })?.state == .failed else { return }
        let directory = workDirectory(for: job)
        guard MuxPlan.load(in: directory) != nil else {
            activeKeys.remove(job.key)
            jobs[id] = nil
            update(id) { $0.retryDirectory = nil; $0.errors.append("找不到保留的混流任务。") }
            persistQueue()
            return
        }
        update(id) { $0.state = .waiting; $0.status = "等待重试混流"; $0.errors = [] }
        pending.append(job)
        pumpQueue()
    }

    private func update(_ id: UUID, _ change: (inout QueuedDownload) -> Void) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        change(&queue[index])
    }

    private func run(_ request: DownloadJob) async {
        var job = request
        let options = job.options
        let part = job.part
        let choice = options.qualityChoice
        let fileName = options.fileName(for: job.item, part: part)
        job.outputs = job.outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        if let output = job.mediaOutput, !job.outputs.contains(output) { job.mediaOutput = nil }
        var attachmentName = job.mediaOutput?.deletingPathExtension().lastPathComponent ?? fileName
        var errors: [String] = []
        let work = workDirectory(for: job)
        let attachmentsOnlyRetry = job.retryAttachments == true
        let remixOnly = job.retryError != nil && !attachmentsOnlyRetry && job.retryTransfer != true
        var fetchedSubtitles: [Attachment]?
        var embeddedSubtitleLanguage = job.embeddedSubtitleLanguage
        let fetchTextTracks: (() async throws -> [Attachment])? = options.embedsTextTracks ? {
            self.update(request.id) {
                $0.status = options.embedsMP4Subtitle ? "正在下载字幕" : "正在下载字幕和弹幕"
                $0.fraction = nil
                $0.metrics = nil
            }
            defer { self.update(request.id) { $0.status = "正在混流" } }
            let subtitles = try await self.client.subtitles(for: part,
                format: options.embedsMKVSubtitles || options.embedsMP4Subtitle ? options.subtitleFormat : .none,
                cachedIn: work)
            if options.embedsMP4Subtitle {
                fetchedSubtitles = subtitles
                embeddedSubtitleLanguage = subtitles.first?.language
                return Array(subtitles.prefix(1))
            }
            let danmaku = try await self.client.danmaku(for: part, settings: options.danmaku,
                format: options.embedsMKVDanmaku ? options.danmakuFormat : .none)
            return subtitles + danmaku
        } : nil
        if !attachmentsOnlyRetry && job.mediaOutput == nil && options.content != .attachmentsOnly && !Task.isCancelled {
            receivingMedia.insert(job.id)
            do {
                let ffmpegPath = preferences.ffmpegPath
                let executable = Workspace.ffmpeg(path: ffmpegPath)
                let missingFFmpegMessage = Workspace.ffmpegUnavailableMessage(for: ffmpegPath)
                let url: URL
                if let plan = MuxPlan.load(in: work) {
                    if options.embedsMP4Subtitle { embeddedSubtitleLanguage = plan.textTracks?.first?.language }
                    update(job.id) { $0.status = "正在重试混流"; $0.fraction = nil; $0.metrics = nil }
                    url = try await MediaDownloader.finishMix(plan, ffmpeg: executable,
                        in: work, name: fileName, folder: job.folder, missingFFmpegMessage: missingFFmpegMessage,
                        retainPublication: true, fetchTextTracks: fetchTextTracks)
                } else {
                    guard !remixOnly else { throw DownKyiError.message("找不到保留的混流任务。") }
                    let downloader = MediaDownloader(ffmpeg: executable, tempDirectory: work.deletingLastPathComponent(),
                        transferConfiguration: options.network.configuration(), userAgent: options.network.resolvedUserAgent,
                        aria2: try ariaClient(for: job))
                    let refresh = try await client.playbackOptions(
                        for: part, defaults: choice, requestedQuality: job.selection?.quality ?? choice.quality.rawValue
                    )
                    let selection = job.selection ?? refresh.selection
                    let streams = try refresh.streams(matching: selection)
                    job.selection = selection
                    update(job.id) { $0.mediaDetails = job.mediaDetails }
                    jobs[job.id] = job
                    persistQueue()
                    url = try await downloader.save(
                        streams, as: fileName, to: job.folder, content: options.content,
                        videoContainer: options.jobVideoContainer, keepLegacyFLV: options.keepsLegacyFLV,
                        jobID: job.id, interruption: job.interruption, missingFFmpegMessage: missingFFmpegMessage,
                        retainPublication: true, fetchTextTracks: fetchTextTracks
                    ) { [weak self, id = job.id] progress in
                        Task { @MainActor in self?.updateProgress(progress, id: id) }
                    }
                }
                attachmentName = url.deletingPathExtension().lastPathComponent
                job.outputs.append(url)
                job.mediaOutput = url
                job.embeddedSubtitleLanguage = embeddedSubtitleLanguage
                job.retryError = nil
                job.retryTransfer = nil
                jobs[job.id] = job
                if persistQueue() { MediaPublication.cleanUp(in: work, to: job.folder) }
            } catch {
                if !Task.isCancelled { errors.append(error.localizedDescription) }
            }
            receivingMedia.remove(job.id)
        }

        let cover = part.cover ?? job.item.cover
        let subtitleKeyPrefix = "字幕轨:"
        let savedSubtitleIDs = Set((job.savedAttachments ?? [:]).compactMap { key, url -> String? in
            guard key.hasPrefix(subtitleKeyPrefix), FileManager.default.fileExists(atPath: url.path) else { return nil }
            return String(key.dropFirst(subtitleKeyPrefix.count))
        })
        var subtitleErrors: [String] = []
        let attachments: [(label: String, enabled: Bool, fetch: () async throws -> [Attachment])] = [
            ("封面", options.saveCover && cover != nil, {
                guard let cover else { return [] }
                return [try await self.client.coverAttachment(cover)]
            }),
            ("字幕", options.subtitleFormat != .none && !options.embedsMKVSubtitles, {
                var tracks: [Attachment]
                if let fetchedSubtitles { tracks = fetchedSubtitles }
                else {
                    let batch = try await self.client.subtitleBatch(for: part, format: options.subtitleFormat,
                                                                   skipping: savedSubtitleIDs)
                    tracks = batch.attachments
                    subtitleErrors = batch.errors
                }
                if options.embedsMP4Subtitle, let embeddedSubtitleLanguage,
                   let index = tracks.firstIndex(where: { $0.language == embeddedSubtitleLanguage }) {
                    tracks.remove(at: index)
                }
                return tracks
            }),
            ("弹幕", options.danmakuFormat != .none && !options.embedsMKVDanmaku, {
                try await self.client.danmaku(for: part, settings: options.danmaku, format: options.danmakuFormat)
            })
        ]
        var attachmentFailed = false
        for attachment in attachments where attachment.enabled && !job.completedAttachments.contains(attachment.label) {
            if Task.isCancelled { break }
            update(job.id) {
                $0.status = "正在下载\(attachment.label)"
                $0.metrics = nil
                $0.fraction = nil
            }
            do {
                for (index, file) in try await attachment.fetch().enumerated() {
                    try Task.checkCancellation()
                    let legacyKey = "\(attachment.label):\(file.suffix):\(file.extensionName):\(index)"
                    let key = file.subtitleID.map { subtitleKeyPrefix + $0 } ?? legacyKey
                    if let saved = job.savedAttachments?[key] ?? job.savedAttachments?[legacyKey],
                       FileManager.default.fileExists(atPath: saved.path) {
                        if !job.outputs.contains(saved) { job.outputs.append(saved) }
                        job.savedAttachments?[key] = saved
                        continue
                    }
                    let saved = try file.save(as: attachmentName, to: job.folder, staging: work.deletingLastPathComponent())
                    job.outputs.append(saved)
                    if job.savedAttachments == nil { job.savedAttachments = [:] }
                    job.savedAttachments?[key] = saved
                    jobs[job.id] = job
                    persistQueue()
                }
                if attachment.label == "字幕", !subtitleErrors.isEmpty {
                    throw DownKyiError.message(subtitleErrors.joined(separator: "\n"))
                }
                job.completedAttachments.insert(attachment.label)
                jobs[job.id] = job
                persistQueue()
            } catch {
                if !Task.isCancelled {
                    attachmentFailed = true
                    errors.append("\(attachment.label) · \(error.localizedDescription)")
                }
            }
        }

        let cancelled = Task.isCancelled
        if cancelled && job.interruption.shouldPause {
            jobs[job.id] = job
            update(job.id) { $0.state = .paused; $0.status = "已暂停"; $0.metrics = nil; $0.fraction = nil }
            running[job.id] = nil
            persistQueue()
            pumpQueue()
            return
        }
        if cancelled {
            let aria = try? ariaClient(for: job)
            if let aria { await Task.detached { await aria.discardWork(in: work) }.value }
            MediaPublication.cleanUp(in: work, to: job.folder)
        }
        let output = job.outputs
        if !cancelled && output.isEmpty && errors.isEmpty { errors.append("没有可保存的所选文件。") }
        let successful = !cancelled && errors.isEmpty
        let retryPlan = !cancelled && !successful ? MuxPlan.load(in: work) : nil
        let canRetryTransfer = !cancelled && !successful && retryPlan == nil && job.mediaOutput == nil
            && !attachmentsOnlyRetry && options.content != .attachmentsOnly && MediaDownloader.hasTransferProgress(in: work)
        let canRetryAttachments = !cancelled && attachmentFailed && retryPlan == nil
            && (job.mediaOutput != nil || options.content == .attachmentsOnly || attachmentsOnlyRetry)
        let failure = retryPlan.map { $0.outputReady ? "保存失败" : "混流失败" }
            ?? (canRetryAttachments ? "附件失败" : (canRetryTransfer ? "下载中断 · 可继续" : "下载失败"))
        for (index, url) in output.enumerated() {
            record(url, part: part, key: successful && index == 0 ? job.key : nil)
        }
        update(job.id) {
            $0.state = cancelled ? .cancelled : (successful ? .completed : .failed)
            $0.status = cancelled ? "已取消 · 已保存 \(output.count) 个文件"
                : (successful ? "已保存 \(output.count) 个文件" : "\(failure) · 已保存 \(output.count) 个文件")
            $0.errors = errors
            $0.retryDirectory = retryPlan != nil ? work : nil
            $0.canRetryAttachments = canRetryAttachments
            $0.canRetryTransfer = canRetryTransfer
            $0.metrics = nil
            $0.fraction = nil
        }
        drainSucceeded = drainSucceeded && successful
        running[job.id] = nil
        if retryPlan != nil || canRetryAttachments || canRetryTransfer {
            job.retryError = errors.joined(separator: "\n")
            job.retryAttachments = canRetryAttachments ? true : nil
            job.retryTransfer = canRetryTransfer ? true : nil
            jobs[job.id] = job
        } else {
            activeKeys.remove(job.key)
            jobs[job.id] = nil
        }
        persistQueue()
        pumpQueue()
        if !isDownloading && jobs.isEmpty && ffmpegWarning == nil && drainSucceeded && quitWhenDrained {
            NSApplication.shared.terminate(nil)
        }
    }

    private func updateProgress(_ progress: TransferProgress, id: UUID) {
        guard receivingMedia.contains(id) else { return }
        update(id) {
            guard $0.state == .running else { return }
            switch progress {
            case .receiving(let current, let total, let metrics):
                $0.status = "正在下载音视频（\(current)/\(total)）"
                $0.fraction = metrics.fraction.map { (Double(current - 1) + $0) / Double(total) }
                $0.metrics = metrics
            case .muxing:
                $0.status = "正在混流"
                $0.fraction = nil
                $0.metrics = nil
            }
        }
    }

    private func record(_ url: URL, part: MediaPart, key: DownloadKey?) {
        var entries = history
        entries.removeAll { $0.path == url.path }
        entries.insert(SavedDownload(path: url.path, date: Date(), partNumber: part.number, completedKey: key), at: 0)
        if entries.count > 200 { entries.removeLast(entries.count - 200) }
        history = entries
        saveHistory()
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: "downloadHistory")
        }
    }
}
