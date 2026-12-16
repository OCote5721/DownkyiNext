import AppKit
import Foundation
import SwiftUI

struct SavedDownload: Identifiable, Codable {
    struct Playback: Codable {
        let content: MediaContent
        let selection: PlaybackSelection
    }

    let path: String
    let date: Date
    var partNumber: Int?
    var completedKey: DownloadKey?
    var playback: Playback?
    var jobID: UUID?
    var submittedAt: Date?
    var jobCompleted: Bool?
    var progressFraction: Double?
    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var mediaDetails: String? { playback.flatMap { $0.selection.details(for: $0.content) } }

    func isCompletedOutsideQueue(_ queuedIDs: Set<UUID>) -> Bool {
        jobCompleted != false && jobID.map { !queuedIDs.contains($0) } != false
    }
}

@MainActor
final class DownloadModel: ObservableObject {
    struct FFmpegDownloadWarning {
        let message: String
        let proceed: () -> Void
    }

    struct RedownloadRequest {
        let queuedJobs: [DownloadJob]
        let savedJobs: [DownloadJob]
        let sameNameJobs: [DownloadJob]
        let added: Int
        let pendingNewJobs: [DownloadJob]
        let missingFFmpeg: String?

        var jobs: [DownloadJob] { queuedJobs + savedJobs + sameNameJobs }
    }

    @Published var input = "" {
        didSet { inputIsValid = BiliInput.recognize(input) != nil }
    }
    @Published var preferences: DownloadPreferences {
        didSet {
            preferences.save(to: defaults)
            if preferences.network != oldValue.network { client.configure(preferences.network) }
        }
    }
    @Published var selected = Set<Int64>()
    @Published private(set) var item: MediaItem?
    @Published var downloadFolderPath: String {
        didSet { defaults.set(downloadFolderPath.isEmpty ? nil : downloadFolderPath, forKey: "downloadFolder") }
    }
    @Published private(set) var history: [SavedDownload] = []
    @Published private(set) var isSearching = false
    @Published private(set) var isParsingStreams = false
    @Published private(set) var playback = [Int64: PlaybackOptions]()
    @Published private(set) var playbackErrors = [Int64: String]()
    @Published private(set) var isDownloading = false
    @Published private(set) var isCheckingDownload = false
    @Published private var quitting = false
    @Published private(set) var isLoggedIn = false
    @Published private(set) var status = ""
    @Published private(set) var queue = [QueuedDownload]()
    @Published private(set) var queuePersistenceError: String?
    @Published private(set) var historyPersistenceError: String?
    @Published var searchError: String?
    @Published var ffmpegWarning: FFmpegDownloadWarning?
    @Published private(set) var redownloadRequest: RedownloadRequest?
    let client: BilibiliClient
    private let defaults: UserDefaults
    let defaultStagingDirectory: URL
    private let queueFile: URL?
    private let historyFile: URL?
    private let transferConfiguration: (NetworkPreferences) -> URLSessionConfiguration
    private let ariaConfiguration: () -> URLSessionConfiguration
    private var historyReadFailed = false
    private var queueReadFailed = false
    private var inputIsValid = false
    private var lookupTask: Task<Void, Never>?
    private var lookupRevision = UUID()
    private var jobs = [UUID: DownloadJob]()
    private var pending = [DownloadJob]()
    private var running = [UUID: Task<Void, Never>]()
    private var receivingMedia = Set<UUID>()
    private var drainSucceeded = true
    private var quitWhenDrained = false
    private var nextProgressSave = ContinuousClock.now

    init(client: BilibiliClient? = nil, defaults: UserDefaults = .standard,
         tempDirectory: URL = Workspace.temp, queueFile: URL? = nil, historyFile: URL? = nil,
         transferConfiguration: @escaping (NetworkPreferences) -> URLSessionConfiguration = { $0.configuration() },
         ariaConfiguration: @escaping () -> URLSessionConfiguration = { .ephemeral }) {
        let client = client ?? BilibiliClient(accountStore: LoginStore())
        self.client = client
        self.defaults = defaults
        self.defaultStagingDirectory = tempDirectory
        self.queueFile = queueFile
        self.historyFile = historyFile
        self.transferConfiguration = transferConfiguration
        self.ariaConfiguration = ariaConfiguration
        let options = DownloadPreferences.load(from: defaults)
        preferences = options
        client.configure(options.network)
        isLoggedIn = client.isLoggedIn
        downloadFolderPath = defaults.string(forKey: "downloadFolder") ?? ""
        loadHistory()
        restoreQueue()
    }

    var canSearch: Bool { inputIsValid && !isSearching && !isParsingStreams && !isCheckingDownload }

    var canChangeLogin: Bool { !isDownloading && !isParsingStreams }

    var canClearLookup: Bool { !input.isEmpty || item != nil || searchError != nil || isSearching || isParsingStreams }

    var hasUnsavedJobs: Bool { queue.contains { $0.state == .waitingForSave } }

    var canDownload: Bool {
        !quitting && !isCheckingDownload && !hasUnsavedJobs && !selected.isEmpty
            && (preferences.content != .attachmentsOnly || preferences.hasAttachments)
    }

    var transferringCount: Int {
        queue.lazy.filter { $0.state == .running && $0.isTransferring }.count
    }

    func watchClipboard() async {
        let clipboard = NSPasteboard.general
        var version = clipboard.changeCount
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(750)) }
            catch { return }
            guard clipboard.changeCount != version else { continue }
            version = clipboard.changeCount
            guard let text = clipboard.string(forType: .string) else { continue }
            processCopiedLink(text)
        }
    }

    func processCopiedLink(_ text: String) {
        let action = preferences.clipboardAction
        guard action != .none, !isSearching, !isParsingStreams, text.utf8.count < 8192 else { return }
        let link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard BiliInput.recognize(link) != nil else { return }
        if input != link { input = link }
        if action == .parse { search() }
    }

    func search(downloadAll: Bool = false) {
        guard canSearch else { return }
        isSearching = true
        let text = input
        let options = preferences
        clearLookupResults()
        lookupTask = Task {
            defer { if !Task.isCancelled { lookupTask = nil } }
            do {
                try Task.checkCancellation()
                let result = try await client.search(text)
                try Task.checkCancellation()
                item = result
                selected = downloadAll ? Set(result.parts.map(\.id)) : options.parseScope.selection(in: result)
                let parts = options.autoParseStreams && options.content != .attachmentsOnly
                    ? result.parts.filter { selected.contains($0.id) } : []
                isParsingStreams = !parts.isEmpty
                isSearching = false
                if !parts.isEmpty { await parse(parts, defaults: options.qualityChoice) }
                try Task.checkCancellation()
                if downloadAll || options.autoDownload { await startDownload(allowRedownload: downloadAll) }
            } catch {
                guard !Task.isCancelled else { return }
                searchError = error.localizedDescription
                isSearching = false
            }
        }
    }

    func clearLookup() {
        lookupTask?.cancel()
        lookupTask = nil
        isSearching = false
        isParsingStreams = false
        input = ""
        clearLookupResults()
    }

    private func clearLookupResults() {
        lookupRevision = UUID()
        item = nil
        selected = []
        playback = [:]
        playbackErrors = [:]
        searchError = nil
        status = ""
    }

    func parseSelectedStreams() {
        guard !isSearching, !isParsingStreams, let item else { return }
        let parts = item.parts.filter { selected.contains($0.id) }
        guard !parts.isEmpty else { return }
        let defaults = preferences.qualityChoice
        isParsingStreams = true
        lookupTask = Task {
            await parse(parts, defaults: defaults)
            if !Task.isCancelled { lookupTask = nil }
        }
    }

    private func parse(_ parts: [MediaPart], defaults: QualityChoice) async {
        guard !Task.isCancelled else { return }
        defer { if !Task.isCancelled { isParsingStreams = false } }
        var parsed = 0
        for (index, part) in parts.enumerated() {
            status = "正在解析播放流（\(index + 1)/\(parts.count)）"
            playbackErrors[part.id] = nil
            do {
                let options = try await client.playbackOptions(for: part, defaults: defaults)
                try Task.checkCancellation()
                playback[part.id] = options
                parsed += 1
            } catch {
                guard !Task.isCancelled else { return }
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
        saveHistory(history.filter { $0.id != entry.id && (entry.jobID == nil || $0.jobID != entry.jobID) })
    }

    func clearHistory() {
        saveHistory([])
    }

    var hasCompletedDownloads: Bool {
        let queuedIDs = Set(queue.map(\.id))
        return history.contains { $0.isCompletedOutsideQueue(queuedIDs) }
    }

    func clearCompletedDownloads() {
        let queuedIDs = Set(queue.map(\.id))
        let completed = history.filter { $0.isCompletedOutsideQueue(queuedIDs) }
        let completedIDs = Set(completed.compactMap(\.jobID))
        let completedPaths = Set(completed.map(\.path))
        saveHistory(history.filter {
            !completedPaths.contains($0.path) && $0.jobID.map { !completedIDs.contains($0) } != false
        })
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
        guard canChangeLogin else { return }
        do {
            try client.clearSavedLogin()
            client.logout()
            syncLogin()
        } catch {
            status = "无法清除本地登录文件，退出账号失败。"
        }
    }

    func startDownload(allowRedownload: Bool = true) async {
        guard ffmpegWarning == nil, redownloadRequest == nil, !isSearching, !isParsingStreams, canDownload else { return }
        if queueReadFailed {
            status = queuePersistenceError ?? "请检查队列文件后重新打开应用。"
            return
        }
        if preferences.keepDownloadFolder {
            guard let folder = resolvedDownloadFolder else {
                status = "请在「设置 → 常规」填写有效的下载目录。"
                return
            }
            await download(to: folder, allowRedownload: allowRedownload)
        } else {
            showDownloadFolderPicker { [weak self] folder in
                Task { await self?.download(to: folder, allowRedownload: allowRedownload) }
            }
        }
    }

    private func download(to folder: URL, allowRedownload: Bool) async {
        guard ffmpegWarning == nil, redownloadRequest == nil, !isSearching, !isParsingStreams, let item, canDownload else {
            return
        }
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
        isCheckingDownload = true
        status = "正在检查下载目录…"
        let lookupRevision = lookupRevision
        let earlierKeys = allowRedownload ? activeDownloadKeys : recoverableKeys
        let cids = Set(parts.map(\.cid))
        let savedPaths = history.compactMap { entry in
            entry.completedKey.map { cids.contains($0.cid) } == true ? entry.path : nil
        }
        let includesMedia = options.content != .attachmentsOnly
        let ffmpegPath = options.ffmpegPath
        let files = await Task.detached(priority: .utility) {
            SubmissionFiles(
                folderKey: folder.resolvingSymlinksInPath().path,
                savedPaths: Set(savedPaths.filter(Self.fileExists)),
                mediaNames: allowRedownload && includesMedia ? Self.existingMediaNames(in: folder) : [],
                missingFFmpeg: includesMedia && Workspace.ffmpeg(path: ffmpegPath) == nil
                    ? Workspace.ffmpegUnavailableMessage(for: ffmpegPath) : nil
            )
        }.value
        isCheckingDownload = false
        guard !quitting, !Task.isCancelled, lookupRevision == self.lookupRevision else { return }
        enqueue(item, parts: parts, options: options, playback: playback, to: folder,
                allowRedownload: allowRedownload, earlierKeys: earlierKeys, files: files)
        quitIfDrained()
    }

    private struct SubmissionFiles {
        let folderKey: String
        let savedPaths: Set<String>
        let mediaNames: Set<String>
        let missingFFmpeg: String?
    }

    private var activeDownloadKeys: [DownloadKey] {
        queue.compactMap { row in
            row.state.isActive && row.state != .cancelling ? jobs[row.id]?.key : nil
        }
    }

    private var recoverableKeys: [DownloadKey] {
        jobs.values.filter { $0.terminalFailure != true }.map(\.key)
    }

    private func enqueue(_ item: MediaItem, parts: [MediaPart], options: DownloadPreferences,
                         playback: [Int64: PlaybackOptions], to folder: URL, allowRedownload: Bool,
                         earlierKeys: [DownloadKey], files: SubmissionFiles) {
        var options = options
        options.prepareForEnqueue()
        let choice = options.qualityChoice
        let keyedContainer: VideoContainer? = options.includesVideo && options.videoContainer == .mkv
            && !options.embedsTextTracks ? .mkv : nil
        let partialEmbedding = options.subtitleFormat != .none && options.danmakuFormat != .none
            && options.embedsMKVSubtitles != options.embedsMKVDanmaku
        var newJobs: [DownloadJob] = []
        var savedJobs: [DownloadJob] = []
        var queuedJobs: [DownloadJob] = []
        var sameNameJobs: [DownloadJob] = []
        var existing = 0
        let missingFFmpeg = files.missingFFmpeg
        let activeKeys = allowRedownload ? earlierKeys + activeDownloadKeys : []
        var knownKeys = Set(allowRedownload ? [] : earlierKeys + recoverableKeys)
        let submittedAt = Date()
        for part in parts {
            let selection = playback[part.id]
            let key = DownloadKey(
                kind: part.kind.rawValue, cid: part.cid, folder: files.folderKey,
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
            guard allowRedownload || knownKeys.insert(key).inserted else {
                existing += 1
                continue
            }
            let job = DownloadJob(id: UUID(), key: key, item: item, part: part, options: options,
                                  selection: selection?.selection, folder: folder, submittedAt: submittedAt)
            if allowRedownload && activeKeys.contains(where: { $0.isSamePart(as: key) }) {
                queuedJobs.append(job)
            } else if history.contains(where: { entry in
                guard let previous = entry.completedKey,
                      allowRedownload ? previous.isSamePart(as: key) : previous == key else { return false }
                return files.savedPaths.contains(entry.path)
            }) {
                savedJobs.append(job)
            } else if !files.mediaNames.isEmpty && Self.matchesDestinationName(for: job, in: files.mediaNames) {
                sameNameJobs.append(job)
            } else {
                newJobs.append(job)
            }
        }
        if allowRedownload && !(queuedJobs.isEmpty && savedJobs.isEmpty && sameNameJobs.isEmpty) {
            if missingFFmpeg == nil && !addJobs(newJobs) { return }
            redownloadRequest = RedownloadRequest(queuedJobs: queuedJobs, savedJobs: savedJobs,
                sameNameJobs: sameNameJobs, added: missingFFmpeg == nil ? newJobs.count : 0,
                pendingNewJobs: missingFFmpeg == nil ? [] : newJobs, missingFFmpeg: missingFFmpeg)
        } else if let missingFFmpeg, !newJobs.isEmpty {
            let accepted = newJobs
            let activeCount = existing
            let savedCount = savedJobs.count
            ffmpegWarning = FFmpegDownloadWarning(message: missingFFmpeg) { [weak self] in
                guard let self, self.addJobs(accepted) else { return }
                self.showSubmissionResult(added: accepted.count, existing: activeCount, saved: savedCount)
            }
            return
        } else {
            guard addJobs(newJobs) else { return }
        }
        showSubmissionResult(added: missingFFmpeg == nil ? newJobs.count : 0, existing: existing,
                             saved: allowRedownload ? 0 : savedJobs.count)
    }

    func resolveRedownload(confirm: Bool, acceptNew: Bool = false) {
        guard let request = redownloadRequest else { return }
        redownloadRequest = nil
        let accepted = (confirm || acceptNew ? request.pendingNewJobs : []) + (confirm ? request.jobs : [])
        guard addJobs(accepted) else { return }
        showSubmissionResult(added: request.added + accepted.count,
                             existing: confirm ? 0 : request.queuedJobs.count,
                             saved: confirm ? 0 : request.savedJobs.count,
                             sameName: confirm ? 0 : request.sameNameJobs.count)
        quitIfDrained()
    }

    nonisolated private static func fileExists(at path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    nonisolated private static func existingMediaNames(in folder: URL) -> Set<String> {
        let extensions: Set<String> = ["mkv", "mp4", "flv", "m4a", "aac", "mp3", "eac3", "flac"]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                 options: .skipsHiddenFiles)) ?? []
        var names = Set<String>()
        for url in urls where extensions.contains(url.pathExtension.lowercased()) && fileExists(at: url.path) {
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            names.insert(stem)
            names.insert(stem.replacingOccurrences(of: #" \([0-9]+\)$"#, with: "", options: .regularExpression))
        }
        return names
    }

    private static func matchesDestinationName(for job: DownloadJob, in names: Set<String>) -> Bool {
        let current = MediaDownloader.safeOutputName(job.options.fileName(for: job.item, part: job.part)).lowercased()
        if names.contains(current) { return true }
        var legacy = job.options
        legacy.namePattern = DownloadPreferences.defaultNamePattern
        let defaultName = MediaDownloader.safeOutputName(legacy.fileName(for: job.item, part: job.part)).lowercased()
        return names.contains(defaultName)
    }

    private func showSubmissionResult(added: Int, existing: Int, saved: Int, sameName: Int = 0) {
        var result = ["已加入 \(added) 项下载任务"]
        if existing > 0 { result.append("\(existing) 项已有下载任务") }
        if saved > 0 { result.append("跳过 \(saved) 项已有成品") }
        if sameName > 0 { result.append("跳过 \(sameName) 项同名文件") }
        status = result.joined(separator: "，") + "。"
    }

    private func addJobs(_ newJobs: [DownloadJob]) -> Bool {
        guard !quitting else { return false }
        guard !newJobs.isEmpty else { return true }
        for job in newJobs {
            queue.append(QueuedDownload(id: job.id, title: job.title, submittedAt: job.submittedAt ?? .distantPast,
                                        state: .waitingForSave, status: "等待保存", mediaDetails: job.mediaDetails))
            jobs[job.id] = job
        }
        return retrySavingNewJobs()
    }

    @discardableResult
    func retrySavingNewJobs() -> Bool {
        guard !quitting else { return false }
        let unsaved = queue.filter { $0.state == .waitingForSave }.compactMap { jobs[$0.id] }
        guard !unsaved.isEmpty else { return false }
        guard persistQueue(includingNewJobs: true) else {
            status = "无法保存新任务。请在下载队列中重试保存。"
            return false
        }
        if !isDownloading {
            drainSucceeded = true
            quitWhenDrained = true
        }
        for job in unsaved {
            update(job.id) { $0.state = .waiting; $0.status = "等待下载" }
            pending.append(job)
            quitWhenDrained = quitWhenDrained && job.options.afterDownload == .quit
        }
        showSubmissionResult(added: unsaved.count, existing: 0, saved: 0)
        pumpQueue()
        return true
    }

    private func pumpQueue() {
        while !quitting && running.count < preferences.concurrentDownloads && !pending.isEmpty {
            let job = pending.removeFirst()
            update(job.id) {
                $0.state = .running
                $0.isTransferring = false
                $0.isFinishingMedia = false
                $0.externalState = nil
                $0.status = job.retryAttachments == true ? "正在重试附件" : "正在解析播放流"
            }
            running[job.id] = Task { await run(job) }
        }
        isDownloading = !running.isEmpty || !pending.isEmpty || queue.contains { $0.state == .cancelling }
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
            update(id) { $0.state = .pausing; $0.status = "正在暂停…"; $0.isTransferring = false }
            running[id]?.cancel()
        default:
            return
        }
        persistQueue()
    }

    func resume(_ id: UUID) {
        guard !quitting, let job = jobs[id], let row = queue.first(where: { $0.id == id }), row.canResume else { return }
        if row.state == .running {
            update(id) { $0.isRequestingExternalResume = true; $0.errors = [] }
            Task {
                defer { update(id) { $0.isRequestingExternalResume = false } }
                do {
                    let client = try ariaClient(for: job)
                    try await client?.resumeWork(in: workDirectory(for: job))
                } catch {
                    update(id) {
                        if $0.state == .running && $0.externalState == .paused {
                            $0.errors = [error.localizedDescription]
                        }
                    }
                }
            }
            return
        }
        job.interruption.setPaused(false)
        update(id) { $0.state = .waiting; $0.status = "等待继续下载"; $0.errors = [] }
        pending.append(job)
        pumpQueue()
    }

    func pauseAll() {
        for id in queue.filter({ $0.state == .waiting || $0.state == .running }).map(\.id) { pause(id) }
    }

    func resumeAll() {
        for id in queue.filter(\.canResume).map(\.id) { resume(id) }
    }

    @discardableResult
    func prepareToQuit() async -> Bool {
        quitting = true
        pauseAll()
        while isDownloading { try? await Task.sleep(for: .milliseconds(100)) }
        return persistQueue(includingNewJobs: true)
    }

    func cancelQuit() { quitting = false }

    func cancel(_ id: UUID) {
        guard !quitting, var job = jobs[id], let row = queue.first(where: { $0.id == id }), row.canCancel else { return }
        if row.state == .waitingForSave {
            jobs[id] = nil
            queue.removeAll { $0.id == id }
            if !hasUnsavedJobs { status = "已放弃未保存的下载任务。" }
            return
        }
        job.interruption.setPaused(false)
        job.cancellationRequested = true
        job.retryError = nil
        job.progressFraction = row.fraction
        jobs[id] = job
        drainSucceeded = false
        update(id) {
            $0.state = .cancelling; $0.status = "正在取消…"; $0.isTransferring = false
            $0.canRetryTransfer = false
            $0.errors = []
        }
        persistQueue()
        if let task = running[id] {
            task.cancel()
        } else {
            pending.removeAll { $0.id == id }
            pumpQueue()
            Task { await finishCancellation(job) }
        }
    }

    func cancelAll() {
        for id in queue.filter(\.canCancelInBulk).map(\.id) { cancel(id) }
    }

    private func finishCancellation(_ request: DownloadJob) async {
        var job = request
        job.cancellationRequested = true
        job.retryError = nil
        jobs[job.id] = job
        defer {
            running[job.id] = nil
            pumpQueue()
        }

        let work = workDirectory(for: job)
        do {
            guard persistQueue() else {
                throw DownKyiError.message(queuePersistenceError ?? "无法保存取消状态。")
            }
            try await discardExternalWork(for: job, in: work)
            guard record(job, completed: false) else {
                throw DownKyiError.message(historyPersistenceError ?? "无法保存下载记录。")
            }
            MediaPublication.cleanUp(in: work, to: job.folder)
            guard persistQueue(excluding: job.id) else {
                throw DownKyiError.message(queuePersistenceError ?? "无法保存取消状态。")
            }
            jobs[job.id] = nil
            update(job.id) {
                $0.state = .cancelled
                $0.status = "已取消 · 已保存 \(job.outputs.count) 个文件"
            }
        } catch {
            job.retryError = error.localizedDescription
            jobs[job.id] = job
            update(job.id) {
                $0.state = .cancellationPending
                $0.status = "取消待确认"
                $0.errors = [error.localizedDescription]
            }
            persistQueue()
        }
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
        return try Aria2Client(options, configuration: ariaConfiguration())
    }

    private func discardExternalWork(for job: DownloadJob, in work: URL) async throws {
        guard job.options.aria2.enabled, job.options.content != .attachmentsOnly else { return }
        let ids = try Aria2Client.workIDs(in: work)
        if !ids.isEmpty { try await ariaClient(for: job)?.discardTransfers(ids) }
    }

    private func restoreQueue() {
        guard let queueFile else { return }
        do {
            let saved = try JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: queueFile))
            var completedJobs: [DownloadJob] = []
            for var job in saved where jobs[job.id] == nil {
                var row = QueuedDownload(id: job.id, title: job.title, submittedAt: job.submittedAt ?? .distantPast,
                                         fraction: job.progressFraction, metrics: job.transferSize?.metrics,
                                         transferSize: job.transferSize, mediaDetails: job.mediaDetails)
                if job.cancellationRequested == true {
                    jobs[job.id] = job
                    row.state = .cancellationPending
                    row.status = "取消待确认"
                    row.errors = job.retryError.map { [$0] } ?? []
                    queue.append(row)
                    continue
                }
                if job.terminalFailure == true {
                    jobs[job.id] = job
                    row.state = .failed
                    row.status = "下载失败"
                    row.errors = job.retryError.map { [$0] } ?? []
                    queue.append(row)
                    continue
                }
                let directory = workDirectory(for: job)
                let recovered = MediaPublication.recover(in: directory, to: job.folder)
                if let previous = job.mediaOutput, previous != recovered,
                   recovered != nil || MediaPublication.hasCheckpoint(in: directory) {
                    job.outputs.removeAll { $0 == previous }
                    job.mediaOutput = nil
                }
                if let recovered {
                    if !job.outputs.contains(recovered) { job.outputs.insert(recovered, at: 0) }
                    job.mediaOutput = recovered
                    if job.options.embedsMP4Subtitle {
                        job.embeddedSubtitleLanguage = MuxPlan.load(in: directory)?.textTracks?.first?.language
                            ?? job.embeddedSubtitleLanguage
                    }
                    job.retryTransfer = nil
                    if job.retryAttachments != true { job.retryError = nil }
                }
                AttachmentPublication.restore(&job, in: directory)
                let mediaIsSaved = job.mediaOutput.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                if (job.outputsAreComplete == true || mediaIsSaved || job.options.content == .attachmentsOnly)
                    && !job.hasOutstandingAttachments {
                    job.outputs = job.outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
                    if !job.outputs.isEmpty && (mediaIsSaved || job.options.content == .attachmentsOnly) {
                        jobs[job.id] = job
                        queue.append(row)
                        completedJobs.append(job)
                        continue
                    }
                }
                job.outputsAreComplete = nil
                jobs[job.id] = job
                row.state = .failed
                row.errors = job.retryError.map { [$0] } ?? []
                if job.retryError != nil, job.retryTransfer == true {
                    row.status = "下载中断 · 可继续"
                    row.canRetryTransfer = true
                } else if job.retryError != nil, job.retryAttachments == true {
                    row.status = "附件失败 · 可重试"
                    row.canRetryAttachments = true
                } else if job.retryError != nil, let plan = MuxPlan.load(in: directory) {
                    row.status = plan.outputReady ? "保存失败 · 可重试" : "混流失败 · 可重试"
                    row.retryDirectory = directory
                } else {
                    row.state = .paused
                    row.status = recovered == nil ? "已恢复 · 等待继续" : "成品已恢复 · 待保存附件"
                    row.errors = []
                }
                queue.append(row)
            }
            for job in completedJobs { finishCompletedJob(job) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return
        } catch {
            queueReadFailed = true
            queuePersistenceError = "无法读取上次的下载队列。请检查队列文件后重新打开应用。"
        }
    }

    @discardableResult
    private func persistQueue(excluding finishedID: UUID? = nil, includingNewJobs: Bool = false) -> Bool {
        guard !queueReadFailed else { return false }
        guard let queueFile else { return true }
        do {
            let checkpoints = queue.filter { $0.id != finishedID }.compactMap { row -> DownloadJob? in
                // A background checkpoint must not commit a submission waiting for user action.
                guard includingNewJobs || row.state != .waitingForSave else { return nil }
                guard var saved = jobs[row.id] else { return nil }
                saved.options.aria2.secret = ""
                saved.progressFraction = row.fraction
                saved.transferSize = row.transferSize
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
        for row in queue where row.canClear { jobs[row.id] = nil }
        queue.removeAll(where: \.canClear)
        persistQueue()
    }

    func removeTerminalJob(_ id: UUID) {
        guard !quitting, let row = queue.first(where: { $0.id == id }), row.canRemove else { return }
        if let job = jobs[id], job.options.aria2.enabled && job.options.content != .attachmentsOnly {
            update(id) { $0.state = .cancelling; $0.status = "正在移除…" }
            pumpQueue()
            Task {
                defer { pumpQueue() }
                do {
                    try await discardExternalWork(for: job, in: workDirectory(for: job))
                    update(id) { $0 = row }
                    removeTerminalRecord(id)
                } catch {
                    update(id) {
                        $0 = row
                        $0.errors.append("无法移除外部 Aria2 任务：\(error.localizedDescription)")
                    }
                }
            }
        } else {
            removeTerminalRecord(id)
        }
    }

    private func removeTerminalRecord(_ id: UUID) {
        let remainingHistory = history.filter { $0.jobID != id }
        if remainingHistory.count != history.count && !saveHistory(remainingHistory) { return }
        let job = jobs[id]
        if job != nil && !persistQueue(excluding: id) { return }
        jobs[id] = nil
        queue.removeAll { $0.id == id }
        guard let job else { return }
        MediaPublication.cleanUp(in: workDirectory(for: job), to: job.folder)
    }

    func retryHistory(_ id: UUID) {
        guard let job = jobs[id], queue.first(where: { $0.id == id })?.canRetryHistory == true else { return }
        finishCompletedJob(job)
        quitIfDrained()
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
        guard !quitting, let job = jobs[id], queue.first(where: { $0.id == id })?.state == .failed else { return }
        let directory = workDirectory(for: job)
        guard MuxPlan.load(in: directory) != nil else {
            var failed = job
            failed.terminalFailure = true
            failed.retryError = "找不到保留的混流任务。"
            jobs[id] = failed
            update(id) { $0.retryDirectory = nil; $0.errors.append("找不到保留的混流任务。") }
            persistQueue()
            return
        }
        update(id) { $0.state = .waiting; $0.status = "等待重试混流"; $0.errors = [] }
        pending.append(job)
        pumpQueue()
    }

    func canChooseRetryFolder(_ id: UUID) -> Bool {
        guard let job = jobs[id], job.mediaOutput == nil, let row = queue.first(where: { $0.id == id }) else { return false }
        return !quitting && row.state == .failed && row.retryDirectory != nil
    }

    func chooseRetryFolder(_ id: UUID) {
        guard canChooseRetryFolder(id), let job = jobs[id] else { return }
        showFolderPicker(title: "选择此任务的成品目录", current: job.folder) { [weak self] folder in
            Task { await self?.retryMix(id, to: folder) }
        }
    }

    func retryMix(_ id: UUID, to folder: URL) async {
        guard canChooseRetryFolder(id), var job = jobs[id], let row = queue.first(where: { $0.id == id }),
              let work = row.retryDirectory, let plan = MuxPlan.load(in: work) else { return }
        if folder.standardizedFileURL == job.folder.standardizedFileURL {
            retryMix(id)
            return
        }

        let original = job
        let originalFolder = job.folder
        update(id) { $0.state = .changingFolder; $0.status = "正在更换成品目录"; $0.errors = [] }
        do {
            let destinationKey = try await Task.detached(priority: .utility) {
                var retained = plan
                let output = retained.output(in: work)
                if !retained.outputReady || TransferCheckpoint.size(of: output) <= 0 {
                    retained.outputReady = try MediaPublication.preserveOutput(output, in: work, from: originalFolder)
                    try retained.save(in: work)
                }
                return folder.resolvingSymlinksInPath().path
            }.value
            update(id) { $0 = row }
            guard !quitting else { return }
            job.folder = folder
            job.key.folder = destinationKey
            jobs[id] = job
            guard persistQueue() else {
                jobs[id] = original
                update(id) { $0.errors.append(queuePersistenceError ?? "无法保存新的成品目录。") }
                return
            }
            MediaPublication.cleanStaging(in: work, to: originalFolder)
            retryMix(id)
        } catch {
            update(id) { $0 = row; $0.errors.append(error.localizedDescription) }
        }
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
        AttachmentPublication.restore(&job, in: work)
        let attachmentsOnlyRetry = job.retryAttachments == true && (job.mediaOutput != nil || options.content == .attachmentsOnly)
        let remixOnly = job.retryError != nil && job.retryAttachments != true && job.retryTransfer != true
        var fetchedSubtitles: [Attachment]?
        var embeddedSubtitleLanguage = job.embeddedSubtitleLanguage
        let fetchTextTracks: (() async throws -> [Attachment])? = options.embedsTextTracks ? {
            self.receivingMedia.remove(request.id)
            self.update(request.id) {
                $0.status = options.embedsMP4Subtitle ? "正在下载字幕" : "正在下载字幕和弹幕"
                $0.isTransferring = true
                $0.isFinishingMedia = false
                $0.metrics = nil
            }
            defer {
                self.update(request.id) {
                    $0.isTransferring = false
                }
            }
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
                    let id = job.id
                    url = try await MediaDownloader.finishMix(plan, ffmpeg: executable,
                        in: work, name: fileName, folder: job.folder, missingFFmpegMessage: missingFFmpegMessage,
                        retainPublication: true, fetchTextTracks: fetchTextTracks,
                        progress: { self.updateProgress($0, id: id) })
                } else {
                    guard !remixOnly else { throw DownKyiError.message("找不到保留的混流任务。") }
                    let downloader = MediaDownloader(ffmpeg: executable, tempDirectory: work.deletingLastPathComponent(),
                        transferConfiguration: transferConfiguration(options.network), userAgent: options.network.resolvedUserAgent,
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
                    let (samples, updates) = AsyncStream.makeStream(
                        of: TransferProgress.self, bufferingPolicy: .bufferingNewest(1)
                    )
                    let observer = Task { [weak self, id = job.id] in
                        for await progress in samples { self?.updateProgress(progress, id: id) }
                    }
                    defer {
                        updates.finish()
                        observer.cancel()
                    }
                    url = try await downloader.save(
                        streams, as: fileName, to: job.folder, content: options.content,
                        videoContainer: options.jobVideoContainer, keepLegacyFLV: options.keepsLegacyFLV,
                        jobID: job.id, interruption: job.interruption, missingFFmpegMessage: missingFFmpegMessage,
                        retainPublication: true, fetchTextTracks: fetchTextTracks
                    ) { progress in
                        updates.yield(progress)
                    }
                }
                attachmentName = url.deletingPathExtension().lastPathComponent
                job.outputs.append(url)
                job.mediaOutput = url
                job.embeddedSubtitleLanguage = embeddedSubtitleLanguage
                job.retryError = nil
                job.retryTransfer = nil
                jobs[job.id] = job
                persistQueue()
            } catch {
                if !Task.isCancelled { errors.append(error.localizedDescription) }
            }
            receivingMedia.remove(job.id)
            update(job.id) { $0.isTransferring = false; $0.isFinishingMedia = false }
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
                $0.isTransferring = true
                $0.metrics = nil
            }
            do {
                let files = try await attachment.fetch()
                update(job.id) { $0.isTransferring = false }
                for (index, file) in files.enumerated() {
                    try Task.checkCancellation()
                    let legacyKey = "\(attachment.label):\(file.suffix):\(file.extensionName):\(index)"
                    let key = file.subtitleID.map { subtitleKeyPrefix + $0 } ?? legacyKey
                    if let saved = job.savedAttachments?[key] ?? job.savedAttachments?[legacyKey],
                       FileManager.default.fileExists(atPath: saved.path) {
                        if !job.outputs.contains(saved) { job.outputs.append(saved) }
                        job.savedAttachments?[key] = saved
                        continue
                    }
                    let saved = try file.save(as: attachmentName, to: job.folder, in: work,
                                              label: attachment.label, key: key)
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
                update(job.id) { $0.isTransferring = false }
                if !Task.isCancelled {
                    attachmentFailed = true
                    errors.append("\(attachment.label) · \(error.localizedDescription)")
                }
            }
        }

        let cancelled = Task.isCancelled
        job.progressFraction = queue.first { $0.id == job.id }?.fraction
        if cancelled && job.interruption.shouldPause {
            let pauseError = job.interruption.pauseError
            if let pauseError {
                job.retryError = pauseError
                job.retryTransfer = true
                job.interruption.setPaused(false)
                drainSucceeded = false
            }
            jobs[job.id] = job
            update(job.id) {
                $0.state = pauseError == nil ? .paused : .failed
                $0.status = pauseError == nil ? "已暂停" : "无法确认外部 Aria2 已暂停"
                $0.errors = pauseError.map { [$0] } ?? []
                $0.canRetryTransfer = pauseError != nil
                $0.isTransferring = false
            }
            running[job.id] = nil
            persistQueue()
            pumpQueue()
            return
        }
        if cancelled {
            await finishCancellation(job)
            return
        }
        let output = job.outputs
        if output.isEmpty && errors.isEmpty { errors.append("没有可保存的所选文件。") }
        let successful = errors.isEmpty
        let retryPlan = successful ? nil : MuxPlan.load(in: work)
        let canRetryTransfer = !successful && retryPlan == nil && job.mediaOutput == nil
            && !attachmentsOnlyRetry && options.content != .attachmentsOnly && MediaDownloader.hasTransferProgress(in: work)
        let canRetryAttachments = attachmentFailed && retryPlan == nil
            && (job.mediaOutput != nil || options.content == .attachmentsOnly || attachmentsOnlyRetry)
        let failure = retryPlan.map { $0.outputReady ? "保存失败" : "混流失败" }
            ?? (canRetryAttachments ? "附件失败" : (canRetryTransfer ? "下载中断 · 可继续" : "下载失败"))
        drainSucceeded = drainSucceeded && successful
        running[job.id] = nil
        if successful {
            finishCompletedJob(job)
        } else {
            if !record(job, completed: false), let historyPersistenceError {
                errors.append(historyPersistenceError)
            }
            update(job.id) {
                $0.state = .failed
                $0.status = "\(failure) · 已保存 \(output.count) 个文件"
                $0.errors = errors
                $0.retryDirectory = retryPlan != nil ? work : nil
                $0.canRetryAttachments = canRetryAttachments
                $0.canRetryTransfer = canRetryTransfer
            }
            job.retryError = errors.joined(separator: "\n")
            job.retryAttachments = canRetryAttachments ? true : nil
            job.retryTransfer = canRetryTransfer ? true : nil
            job.terminalFailure = retryPlan == nil && !canRetryAttachments && !canRetryTransfer ? true : nil
            jobs[job.id] = job
            persistQueue()
        }
        pumpQueue()
        quitIfDrained()
    }

    private func quitIfDrained() {
        if !quitting && !isCheckingDownload && !isDownloading && queuePersistenceError == nil
            && jobs.values.allSatisfy({ $0.terminalFailure == true })
            && ffmpegWarning == nil && redownloadRequest == nil
            && drainSucceeded && quitWhenDrained {
            NSApplication.shared.terminate(nil)
        }
    }

    private func finishCompletedJob(_ request: DownloadJob) {
        var job = request
        job.outputsAreComplete = true
        jobs[job.id] = job
        if persistQueue() && record(job, completed: true) && persistQueue(excluding: job.id) {
            jobs[job.id] = nil
            queue.removeAll { $0.id == job.id }
            MediaPublication.cleanUp(in: workDirectory(for: job), to: job.folder)
        } else {
            update(job.id) {
                $0.state = .failed
                $0.status = "成品已保存 · 待保存下载记录"
                $0.errors = [queuePersistenceError ?? historyPersistenceError ?? "无法保存下载记录。"]
                $0.retryDirectory = nil
                $0.canRetryAttachments = false
                $0.canRetryTransfer = false
                $0.canRetryHistory = true
                $0.metrics = nil
                $0.fraction = 1
            }
        }
    }

    private func updateProgress(_ progress: TransferProgress, id: UUID) {
        var totalChanged = false
        update(id) {
            guard $0.state == .running else { return }
            switch progress {
            case .receiving(let current, let total, let sample, let fraction):
                guard receivingMedia.contains(id) else { return }
                $0.isFinishingMedia = false
                let knownSize = $0.transferSize
                let metrics = sample.preservingKnownSize(from: knownSize?.metrics)
                let newSize = TransferSize(metrics: metrics)
                totalChanged = newSize?.totalBytes != knownSize?.totalBytes
                    || newSize?.isEstimated != knownSize?.isEstimated
                $0.transferSize = newSize
                if $0.externalState == .paused && metrics.ariaState != .paused { $0.errors = [] }
                $0.externalState = metrics.ariaState
                switch metrics.ariaState {
                case .paused: $0.status = "已暂停 · 外部 Aria2"
                case .waiting: $0.status = "等待外部 Aria2 下载"
                default: $0.status = "正在下载音视频（\(current)/\(total)）"
                }
                $0.isTransferring = metrics.ariaState != .paused && metrics.ariaState != .waiting
                if let fraction = metrics.fraction ?? fraction { $0.fraction = fraction }
                $0.metrics = metrics
            case .muxing, .saving:
                if case .saving = progress { $0.status = "正在保存成品" }
                else { $0.status = "正在混流" }
                $0.isTransferring = false
                $0.isFinishingMedia = true
                $0.externalState = nil
                $0.fraction = 1
                $0.metrics = nil
            }
        }
        let now = ContinuousClock.now
        if totalChanged || now >= nextProgressSave {
            nextProgressSave = now.advanced(by: .seconds(5))
            persistQueue()
        }
    }

    @discardableResult
    private func record(_ job: DownloadJob, completed: Bool) -> Bool {
        guard !job.outputs.isEmpty else { return true }
        let primary = job.mediaOutput ?? job.outputs.first
        var entries = history
        let date = Date()
        for url in job.outputs.reversed() {
            let key = completed && url == primary ? job.key : nil
            let playback = url == job.mediaOutput ? job.selection.map {
                SavedDownload.Playback(content: job.options.content, selection: $0)
            } : nil
            entries.removeAll { $0.path == url.path }
            entries.insert(SavedDownload(path: url.path, date: date, partNumber: job.part.number,
                                         completedKey: key, playback: playback, jobID: job.id,
                                         submittedAt: job.submittedAt, jobCompleted: completed,
                                         progressFraction: job.progressFraction), at: 0)
        }
        if entries.count > 200 { entries.removeLast(entries.count - 200) }
        return saveHistory(entries)
    }

    private func loadHistory() {
        do {
            var data = defaults.data(forKey: "downloadHistory")
            if let historyFile {
                do { data = try Data(contentsOf: historyFile) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile {}
            }
            if let data { history = try JSONDecoder().decode([SavedDownload].self, from: data) }
        } catch {
            historyReadFailed = true
            historyPersistenceError = "无法读取下载记录。请检查文件后重新打开应用。\n\(error.localizedDescription)"
        }
    }

    @discardableResult
    private func saveHistory(_ entries: [SavedDownload]) -> Bool {
        guard !historyReadFailed else { return false }
        do {
            let data = try JSONEncoder().encode(entries)
            if let historyFile {
                try FileManager.default.createDirectory(at: historyFile.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try data.write(to: historyFile, options: .atomic)
            } else {
                defaults.set(data, forKey: "downloadHistory")
            }
            history = entries
            historyPersistenceError = nil
            return true
        } catch {
            historyPersistenceError = "无法保存下载记录。\n\(error.localizedDescription)"
            return false
        }
    }
}
