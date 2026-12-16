import Foundation

enum AppearancePreference: String, CaseIterable, Codable, Identifiable {
    case system, light, dark

    var id: Self { self }

    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

enum AudioQuality: Int, CaseIterable, Codable, Identifiable {
    case standard = 30216, medium = 30232, high = 30280, dolby = 30250, lossless = 30251

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .standard: return "低质量"
        case .medium: return "中质量"
        case .high: return "高质量"
        case .dolby: return "Dolby Atmos"
        case .lossless: return "Hi-Res 无损"
        }
    }
}

enum MediaContent: String, CaseIterable, Codable, Identifiable {
    case both, videoOnly, audioOnly, attachmentsOnly

    var id: Self { self }
    var label: String {
        switch self {
        case .both: return "视频与音频"
        case .videoOnly: return "仅视频"
        case .audioOnly: return "仅音频"
        case .attachmentsOnly: return "仅附加文件"
        }
    }
}

private enum TextTrackDestination: String, Codable {
    case separate, mkv, mp4
}

enum VideoContainer: String, CaseIterable, Codable, Identifiable {
    case mkv, mp4
    var id: Self { self }
}

enum TextExportFormat: String, CaseIterable, Codable, Identifiable {
    case none, ass, srt
    var id: Self { self }
    var label: String { self == .none ? "不保存" : rawValue.uppercased() }
}

enum ParseScope: String, CaseIterable, Codable, Identifiable {
    case selected, currentSection, all

    var id: Self { self }
    var label: String {
        switch self {
        case .selected: return "所选分集"
        case .currentSection: return "当前分区"
        case .all: return "全部分集"
        }
    }

    func selection(in item: MediaItem) -> Set<Int64> {
        switch self {
        case .selected: return item.initialSelection
        case .all: return Set(item.parts.map(\.id))
        case .currentSection:
            let section = item.parts.first { item.initialSelection.contains($0.id) }?.section
            return Set(item.parts.filter { $0.section == section }.map(\.id))
        }
    }
}

enum AfterDownload: String, CaseIterable, Codable, Identifiable {
    case none, quit

    var id: Self { self }
    var label: String { self == .none ? "无操作" : "退出应用" }
}

enum ClipboardLinkAction: String, CaseIterable, Codable, Identifiable {
    case none, fill, parse

    var id: Self { self }
    var label: String {
        switch self {
        case .none: return "不处理"
        case .fill: return "填入搜索框"
        case .parse: return "自动解析"
        }
    }
}

struct NetworkPreferences: Codable, Equatable {
    var userAgent = ""
    var usesProxy = false
    var proxyHost = ""
    var proxyPort = 8080

    var proxy: Proxy? {
        let host = proxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard usesProxy, !host.isEmpty, !host.contains("://"), !host.contains("/"),
              (1...65535).contains(proxyPort) else { return nil }
        return Proxy(host: host, port: proxyPort)
    }

    var resolvedUserAgent: String {
        let value = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || value.rangeOfCharacter(from: .controlCharacters) != nil ? BilibiliClient.userAgent : value
    }

    func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        proxy?.apply(to: configuration)
        return configuration
    }

    struct Proxy: Equatable {
        let host: String
        let port: Int

        func apply(to configuration: URLSessionConfiguration) {
            configuration.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": host, "HTTPPort": port,
                "HTTPSEnable": 1, "HTTPSProxy": host, "HTTPSPort": port
            ]
        }
    }
}

struct DownloadPreferences: Codable, Equatable {
    static let storageKey = "downloadPreferences"
    static let defaultNamePattern = "[{id}] {title}{partSuffix}"

    var quality = Quality.ultraHD
    var codec = VideoCodec.avc
    var audioQuality = AudioQuality.high
    var content = MediaContent.both
    var saveCover = false
    private var saveSubtitle = false
    private var saveDanmaku = false
    var keepDownloadFolder = true
    private var convertFLV = true
    var namePattern = defaultNamePattern
    var padPartNumber = false
    var dateFormat = "yyyy-MM-dd"
    private var listenClipboard: Bool?
    private var autoParseClipboard: Bool?
    private var configuredClipboardAction: ClipboardLinkAction?
    var autoParseStreams = false
    var autoDownload = false
    var parseScope = ParseScope.selected
    var afterDownload = AfterDownload.none
    var network = NetworkPreferences()
    var danmaku = DanmakuPreferences()
    var stagingDirectory: URL?
    private var aria2Settings: Aria2Preferences?
    private var concurrentDownloadLimit: Int?
    private var configuredFFmpegPath: String?
    private var configuredTextTrackDestination: TextTrackDestination?
    private var configuredMP4Subtitle: Bool?
    private var configuredEmbedSubtitles: Bool?
    private var configuredEmbedDanmaku: Bool?
    private var configuredVideoContainer: VideoContainer?
    private var configuredSubtitleFormat: TextExportFormat?
    private var configuredDanmakuFormat: TextExportFormat?
    private var configuredAppearance: AppearancePreference?

    var appearance: AppearancePreference {
        get { configuredAppearance ?? .system }
        set { configuredAppearance = newValue == .system ? nil : newValue }
    }

    var videoContainer: VideoContainer {
        get { configuredVideoContainer ?? .mkv }
        set { configuredVideoContainer = newValue }
    }

    var clipboardAction: ClipboardLinkAction {
        get { configuredClipboardAction ?? (autoParseClipboard == true ? .parse : (listenClipboard == true ? .fill : .none)) }
        set {
            configuredClipboardAction = newValue
            listenClipboard = nil
            autoParseClipboard = nil
        }
    }

    var jobVideoContainer: VideoContainer {
        configuredVideoContainer ?? (configuredTextTrackDestination == .mkv ? .mkv : .mp4)
    }

    mutating func prepareForEnqueue() {
        configuredVideoContainer = videoContainer
        configuredMP4Subtitle = nil
    }

    var subtitleFormat: TextExportFormat {
        get { configuredSubtitleFormat ?? (saveSubtitle ? .srt : .none) }
        set {
            configuredSubtitleFormat = newValue
            saveSubtitle = newValue != .none
        }
    }

    var danmakuFormat: TextExportFormat {
        get { configuredDanmakuFormat ?? (saveDanmaku ? .ass : .none) }
        set {
            configuredDanmakuFormat = newValue
            saveDanmaku = newValue != .none
        }
    }

    var embedSubtitles: Bool {
        get { configuredEmbedSubtitles ?? (configuredTextTrackDestination == .mkv) }
        set { configuredEmbedSubtitles = newValue }
    }

    var embedDanmaku: Bool {
        get { configuredEmbedDanmaku ?? (configuredTextTrackDestination == .mkv) }
        set { configuredEmbedDanmaku = newValue }
    }

    var hasTextTracks: Bool { subtitleFormat != .none || danmakuFormat != .none }
    var includesVideo: Bool { content == .both || content == .videoOnly }
    var embedsMP4Subtitle: Bool {
        includesVideo && jobVideoContainer == .mp4 && subtitleFormat == .srt && configuredMP4Subtitle == true
    }
    var embedsMKVSubtitles: Bool { includesVideo && jobVideoContainer == .mkv && subtitleFormat != .none && embedSubtitles }
    var embedsMKVDanmaku: Bool { includesVideo && jobVideoContainer == .mkv && danmakuFormat != .none && embedDanmaku }
    var embedsTextTracks: Bool { embedsMP4Subtitle || embedsMKVSubtitles || embedsMKVDanmaku }
    var keepsLegacyFLV: Bool { configuredVideoContainer == nil && jobVideoContainer == .mp4 && !convertFLV }

    var ffmpegPath: String {
        get { configuredFFmpegPath ?? "" }
        set { configuredFFmpegPath = newValue.isEmpty ? nil : newValue }
    }

    var concurrentDownloads: Int {
        get { min(6, max(1, concurrentDownloadLimit ?? 3)) }
        set { concurrentDownloadLimit = newValue }
    }

    var aria2: Aria2Preferences {
        get { aria2Settings ?? Aria2Preferences() }
        set { aria2Settings = newValue }
    }

    var qualityChoice: QualityChoice { .init(quality: quality, codec: codec, audio: audioQuality) }
    var hasAttachments: Bool { saveCover || hasTextTracks }

    mutating func resetQuality() {
        quality = .ultraHD
        codec = .avc
        audioQuality = .high
    }

    static func load(from defaults: UserDefaults) -> Self {
        defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    func fileName(for item: MediaItem, part: MediaPart) -> String {
        let identifier = part.kind == .video ? (part.bvid ?? "av\(part.aid ?? 0)") : "ep\(part.id)"
        let partTitle = part.title.isEmpty ? "第 \(part.number) 集" : part.title
        let digits = String(item.parts.map(\.number).max() ?? part.number).count
        let index = padPartNumber ? String(format: "%0*d", digits, part.number) : String(part.number)
        let partSuffix = item.parts.count == 1 ? "" : " - P\(index) \(partTitle)"
        let date = (part.published ?? item.published).map { published in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = dateFormat
            return formatter.string(from: published)
        } ?? ""
        let fields = [
            "id": identifier, "title": item.title, "partSuffix": partSuffix, "part": partTitle,
            "number": index, "av": part.aid.map(String.init) ?? "", "bv": part.bvid ?? "",
            "cid": String(part.cid), "uploader": item.uploader ?? "", "date": date
        ]
        let pattern = namePattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultNamePattern : namePattern
        var result = ""
        var cursor = pattern.startIndex
        for range in pattern.rangesOfFileNameTokens() {
            let token = pattern[range]
            let key = String(token.dropFirst().dropLast())
            result += pattern[cursor..<range.lowerBound]
            result += fields[key] ?? String(token)
            cursor = range.upperBound
        }
        result += pattern[cursor...]
        return result
    }
}

private extension String {
    func rangesOfFileNameTokens() -> [Range<String.Index>] {
        guard let regex = try? NSRegularExpression(pattern: #"\{[A-Za-z]+\}"#) else { return [] }
        return regex.matches(in: self, range: NSRange(startIndex..., in: self)).compactMap { Range($0.range, in: self) }
    }
}
