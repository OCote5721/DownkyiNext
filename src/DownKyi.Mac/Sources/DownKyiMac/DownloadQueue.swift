import Foundation

struct DownloadKey: Hashable, Codable {
    let kind: String
    let cid: Int64
    var folder: String
    let quality: Int?
    let codec: Int?
    let audio: Int?
    let content: MediaContent
    let cover: Bool
    let subtitle: Bool
    let danmaku: Bool
    let convertFLV: Bool
    var embeddedText: Bool?
    var videoContainer: VideoContainer?
    var subtitleFormat: TextExportFormat?
    var danmakuFormat: TextExportFormat?
    var embedsOnlySubtitles: Bool?

    func isSamePart(as other: DownloadKey) -> Bool { kind == other.kind && cid == other.cid }
}

enum QueueState: Equatable {
    case waitingForSave, waiting, running, pausing, paused, cancelling, cancellationPending, changingFolder, failed, cancelled

    var isActive: Bool {
        self == .waiting || self == .running || self == .pausing || self == .paused || self == .cancelling
    }
}

struct QueuedDownload: Identifiable {
    let id: UUID
    let title: String
    var submittedAt = Date.distantPast
    var state = QueueState.waiting
    var status = "等待下载"
    var fraction: Double?
    var metrics: TransferMetrics?
    var transferSize: TransferSize?
    var isTransferring = false
    var isFinishingMedia = false
    var externalState: AriaTransferState?
    var isRequestingExternalResume = false
    var errors: [String] = []
    var retryDirectory: URL?
    var canRetryAttachments = false
    var canRetryTransfer = false
    var canRetryHistory = false
    var mediaDetails: String?

    var canPause: Bool {
        state == .waiting || (state == .running && externalState != .paused)
    }

    var canResume: Bool {
        state == .paused || (state == .running && externalState == .paused && !isRequestingExternalResume)
    }

    var canCancelInBulk: Bool {
        state == .waitingForSave || (state.isActive && state != .cancelling) || state == .cancellationPending
    }

    var canCancel: Bool { canCancelInBulk || canRetryTransfer }

    var canClear: Bool {
        state == .cancelled || (state == .failed && retryDirectory == nil
            && !canRetryAttachments && !canRetryTransfer && !canRetryHistory)
    }

    var canRemove: Bool { state == .failed || state == .cancelled }
}

struct DownloadJob: Codable {
    let id: UUID
    var key: DownloadKey
    let item: MediaItem
    let part: MediaPart
    var options: DownloadPreferences
    var selection: PlaybackSelection?
    var folder: URL
    var outputs: [URL] = []
    var completedAttachments: Set<String> = []
    var mediaOutput: URL?
    var embeddedSubtitleLanguage: String?
    var retryError: String?
    var retryAttachments: Bool?
    var retryTransfer: Bool?
    var savedAttachments: [String: URL]?
    var outputsAreComplete: Bool?
    var submittedAt: Date?
    var progressFraction: Double?
    var transferSize: TransferSize?
    var terminalFailure: Bool?
    var cancellationRequested: Bool?
    var interruption = DownloadInterruption()

    var title: String { item.parts.count == 1 ? item.title : "\(item.title) · P\(part.number) \(part.title)" }
    var mediaDetails: String? { selection?.details(for: options.content) }

    var hasOutstandingAttachments: Bool {
        (options.saveCover && (part.cover != nil || item.cover != nil) && !completedAttachments.contains("封面"))
            || (options.subtitleFormat != .none && !options.embedsMKVSubtitles && !completedAttachments.contains("字幕"))
            || (options.danmakuFormat != .none && !options.embedsMKVDanmaku && !completedAttachments.contains("弹幕"))
    }

    private enum CodingKeys: String, CodingKey {
        case id, key, item, part, options, selection, folder, outputs, completedAttachments, mediaOutput, embeddedSubtitleLanguage, retryError
        case retryAttachments, retryTransfer, savedAttachments, outputsAreComplete
        case submittedAt, progressFraction, transferSize, terminalFailure, cancellationRequested
    }
}

final class DownloadInterruption: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false
    private var pauseFailure: String?

    var shouldPause: Bool {
        lock.lock()
        defer { lock.unlock() }
        return paused
    }

    func setPaused(_ value: Bool) {
        lock.lock()
        paused = value
        pauseFailure = nil
        lock.unlock()
    }

    var pauseError: String? {
        lock.lock()
        defer { lock.unlock() }
        return pauseFailure
    }

    func setPauseError(_ error: String?) {
        lock.lock()
        pauseFailure = error
        lock.unlock()
    }
}

struct PlaybackSelection: Codable {
    let quality: Int?
    let codec: Int?
    let audio: AudioQuality?
    let isProgressive: Bool

    func details(for content: MediaContent) -> String? {
        guard content != .attachmentsOnly else { return nil }
        var details: [String] = []
        if content != .audioOnly {
            details.append(quality.map(Quality.label(for:)) ?? "画质未知")
            details.append(codec.flatMap(VideoCodec.init(rawValue:))?.label ?? "源编码")
        }
        if content != .videoOnly {
            details.append(audio?.label ?? (isProgressive ? "源音轨" : "无独立音轨"))
        }
        return details.joined(separator: " · ")
    }
}
