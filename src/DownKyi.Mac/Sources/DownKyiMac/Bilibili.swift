import CryptoKit
import Foundation

enum DownKyiError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

enum MediaKind: String, Codable, Sendable {
    case video, bangumi, cheese
}

enum BiliInput: Equatable {
    case video(key: String, value: String, page: Int?)
    case season(kind: MediaKind, key: String, value: String)
    case short(URL)

    static func parse(_ text: String) throws -> Self {
        guard let input = recognize(text) else { throw invalidInput }
        return input
    }

    static func recognize(_ text: String) -> Self? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if let id = recognizeIdentifier(clean) { return id }
        let range = NSRange(clean.startIndex..., in: clean)
        for match in linkPattern?.matches(in: clean, range: range) ?? [] {
            guard let range = Range(match.range, in: clean) else { continue }
            let link = String(clean[range]).trimmingCharacters(in: trailingLinkPunctuation)
            let lowercased = link.lowercased()
            let hasScheme = lowercased.hasPrefix("https://") || lowercased.hasPrefix("http://")
            guard let url = URL(string: hasScheme ? link : "https://" + link),
                  url.user == nil, url.password == nil, let host = url.host?.lowercased() else { continue }
            let parts = url.path.split(separator: "/")
            guard let last = parts.last else { continue }
            if host == "b23.tv" { return .short(url) }
            guard isBiliHost(host) else { continue }
            let kind: MediaKind = parts.contains("cheese") ? .cheese : .bangumi
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            let page = query?.first { $0.name == "p" }?.value.flatMap(Int.init)
            if let input = recognizeIdentifier(String(last), kind: kind, page: page.flatMap({ $0 > 0 ? $0 : nil })) {
                return input
            }
        }
        return nil
    }

    private static func recognizeIdentifier(_ identifier: String, kind: MediaKind = .bangumi, page: Int? = nil) -> Self? {
        if identifier.range(of: #"^(?i:BV)[A-Za-z0-9]{10}$"#, options: .regularExpression) != nil {
            return .video(key: "bvid", value: "BV" + identifier.dropFirst(2), page: page)
        }
        let prefix = String(identifier.prefix(2)).lowercased()
        let number = String(identifier.dropFirst(2))
        guard let id = Int64(number), id > 0, number.utf8.allSatisfy({ (48...57).contains($0) }) else {
            return nil
        }
        switch prefix {
        case "av": return .video(key: "aid", value: String(id), page: page)
        case "ss": return .season(kind: kind, key: "season_id", value: String(id))
        case "ep": return .season(kind: kind, key: "ep_id", value: String(id))
        case "md" where kind == .bangumi: return .season(kind: kind, key: "media_id", value: String(id))
        default: return nil
        }
    }

    static func isBiliHost(_ host: String) -> Bool {
        host == "bilibili.com" || host.hasSuffix(".bilibili.com")
    }

    private static let linkPattern = try? NSRegularExpression(
        pattern: #"(?i)(?:https?://|(?<![a-z0-9_@./+-])(?:(?:[a-z0-9-]+\.)*bilibili\.com|b23\.tv)/)[^\s<>"“”\])）】，。！？；、]+"#
    )
    private static let trailingLinkPunctuation = CharacterSet(charactersIn: ".,;!?}")
    private static let invalidInput = DownKyiError.message("请输入 B 站视频、番剧或课程链接，也可以输入 BV、av、ss、ep 或 md 号。")
}

struct MediaItem: Codable {
    let title: String
    let cover: URL?
    let parts: [MediaPart]
    let initialSelection: Set<Int64>
    var published: Date?
    var uploader: String?
    var uploaderID: Int64?
    var uploaderAvatar: URL?
    var category: String?
    var summary: String?
    var statistics: MediaStatistics?

    func parts(matching filter: String) -> [MediaPart] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? parts : parts.filter { $0.title.localizedStandardContains(query) }
    }
}

struct MediaStatistics: Codable {
    let view: Int64?
    let danmaku: Int64?
    let like: Int64?
    let coin: Int64?
    let favorite: Int64?
    let share: Int64?
    let reply: Int64?

    var entries: [(label: String, count: Int64)] {
        [("播放", view), ("弹幕", danmaku), ("点赞", like), ("投币", coin),
         ("收藏", favorite), ("分享", share), ("评论", reply)]
            .compactMap { label, count in count.map { (label, $0) } }
    }
}

struct MediaPart: Identifiable, Codable, Sendable {
    let id: Int64
    let title: String
    let number: Int
    let duration: Int?
    let aid: Int64?
    let bvid: String?
    let cid: Int64
    let kind: MediaKind
    var section = 0
    var cover: URL?
    var published: Date?
}

enum Quality: Int, CaseIterable, Codable, Identifiable {
    case best = 127, dolby = 126, hdr = 125, ultraHD = 120, qhd = 116, highBitrate = 112
    case fullHD = 80, hd60 = 74, hd = 64, sd = 32, low = 16

    var id: Int { rawValue }
    static func label(for value: Int) -> String { Self(rawValue: value)?.label ?? "画质 \(value)" }

    var label: String {
        switch self {
        case .best: return "超高清 8K"
        case .dolby: return "杜比视界"
        case .hdr: return "HDR 真彩"
        case .ultraHD: return "4K 超清"
        case .qhd: return "1080P 60帧"
        case .highBitrate: return "1080P 高码率"
        case .fullHD: return "1080P 高清"
        case .hd60: return "720P 60帧"
        case .hd: return "720P 高清"
        case .sd: return "480P 清晰"
        case .low: return "360P 流畅"
        }
    }
}

enum VideoCodec: Int, CaseIterable, Codable, Identifiable {
    case avc = 7, hevc = 12, av1 = 13
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .avc: return "H.264/AVC"
        case .hevc: return "H.265/HEVC"
        case .av1: return "AV1"
        }
    }
}

struct QualityChoice: Equatable {
    let quality: Quality
    let codec: VideoCodec
    var audio = AudioQuality.high
}

enum MediaStreams {
    case dash(video: [URL], audio: [URL], codec: Int?)
    case segments([[URL]])
}

private struct Envelope<Value: Decodable>: Decodable {
    let code: Int
    let message: String?
    let data: Value?
    let result: Value?
}

private struct VideoDetail: Decodable {
    struct Owner: Decodable {
        let name: String
        let mid: Int64?
        let face: String?
    }
    struct Page: Decodable {
        let cid: Int64
        let page: Int
        let part: String
        let duration: Int?
    }

    let aid: Int64
    let bvid: String
    let title: String
    let pic: String?
    let pages: [Page]
    let pubdate: Int64?
    let owner: Owner?
    let tname: String?
    let desc: String?
    let stat: MediaStatistics?
}

private struct SeasonDetail: Decodable {
    struct Episode: Decodable {
        let id: Int64
        let aid: Int64?
        let bvid: String?
        let cid: Int64?
        let title: String?
        let longTitle: String?
        let duration: Int?
        let cover: String?
        let pubTime: Int64?
    }

    struct Section: Decodable {
        let episodes: [Episode]?
    }

    let title: String
    let cover: String?
    let episodes: [Episode]?
    let section: [Section]?
    let evaluate: String?
    let subtitle: String?
}

private struct BangumiReview: Decodable {
    struct Media: Decodable { let seasonId: Int64 }
    let media: Media
}

private struct Navigation: Decodable {
    struct WbiImage: Decodable {
        let imgUrl: String
        let subUrl: String
    }

    let wbiImg: WbiImage?
    let isLogin: Bool?
    let vipStatus: Int?
}

enum PlaybackAccess {
    case guest, member, vip

    var maximumQuality: Int {
        switch self {
        case .guest: return Quality.hd.rawValue
        case .member: return Quality.fullHD.rawValue
        case .vip: return Quality.best.rawValue
        }
    }
}

struct LoginQR: Decodable {
    let url: String
    let qrcodeKey: String
}

struct LoginPoll: Decodable {
    let code: Int
    let message: String?
    let url: String?
}

struct PlayURL: Decodable {
    struct Track: Decodable {
        let id: Int
        let bandwidth: Int?
        let codecid: Int?
        let baseUrl: String?
        let backupUrl: [String]?

        var urls: [URL] { ([baseUrl].compactMap { $0 } + (backupUrl ?? [])).compactMap(httpsURL) }
    }

    struct Dash: Decodable {
        struct Dolby: Decodable { let audio: [Track]? }
        struct Flac: Decodable { let audio: Track? }

        let video: [Track]?
        let audio: [Track]?
        let dolby: Dolby?
        let flac: Flac?
    }

    struct Segment: Decodable {
        let order: Int?
        let url: String
        let backupUrl: [String]?

        var urls: [URL] { ([url] + (backupUrl ?? [])).compactMap(httpsURL) }
    }

    let dash: Dash?
    let durl: [Segment]?
    let quality: Int?

    func videoTracks(access: PlaybackAccess) -> [Track] {
        (dash?.video ?? []).filter {
            !$0.urls.isEmpty && $0.id <= access.maximumQuality && (access == .vip || $0.id != Quality.hd60.rawValue)
        }
    }

    var segments: [[URL]] {
        let sources = (durl ?? []).enumerated().sorted {
            ($0.element.order ?? $0.offset + 1) < ($1.element.order ?? $1.offset + 1)
        }.map(\.element.urls)
        return sources.allSatisfy { !$0.isEmpty } ? sources : []
    }

    func streams(choice: QualityChoice, access: PlaybackAccess) throws -> MediaStreams {
        let maximumQuality = min(choice.quality.rawValue, access.maximumQuality)
        let available = videoTracks(access: access).filter { $0.id <= maximumQuality }
        if let quality = available.map(\.id).max() {
            let tracks = available.filter { $0.id == quality }
            let preferred = VideoCodec.allCases.filter { $0.rawValue <= choice.codec.rawValue }.reversed()
                .compactMap { codec in tracks.first { $0.codecid == codec.rawValue } }
            let track = preferred.first ?? tracks[0]
            let bestAudio = audio(choice: choice.audio)
            return .dash(video: track.urls, audio: bestAudio?.urls ?? [], codec: track.codecid)
        }

        if !segments.isEmpty { return .segments(segments) }
        throw DownKyiError.message("B 站未返回可下载的音视频流。请检查登录状态，或在浏览器确认当前账号可以播放该内容。")
    }

    private func audio(choice: AudioQuality) -> Track? {
        let qualities = AudioQuality.allCases.prefix(through: AudioQuality.allCases.firstIndex(of: choice) ?? 0)
        return qualities.reversed().compactMap(audioTrack).first
    }

    func audioTrack(_ quality: AudioQuality) -> Track? {
        let track: Track?
        switch quality {
        case .lossless: track = dash?.flac?.audio
        case .dolby: track = dash?.dolby?.audio?.first { !$0.urls.isEmpty }
        default: track = dash?.audio?.first { $0.id == quality.rawValue && !$0.urls.isEmpty }
        }
        guard let track, !track.urls.isEmpty else { return nil }
        return track
    }
}

struct PlaybackOptions {
    private let info: PlayURL
    private let video: [PlayURL.Track]
    let qualities: [Int]
    let audioQualities: [AudioQuality]
    private(set) var quality: Int?
    var audio: AudioQuality?
    var codec: Int?
    var isProgressive: Bool { video.isEmpty && !info.segments.isEmpty }

    init(info: PlayURL, access: PlaybackAccess, defaults: QualityChoice) throws {
        self.info = info
        video = info.videoTracks(access: access)
        if video.isEmpty {
            _ = try info.streams(choice: defaults, access: access)
            quality = info.quality
        }
        qualities = Set(video.map(\.id)).sorted(by: >)
        audioQualities = video.isEmpty ? [] : AudioQuality.allCases.reversed().filter { info.audioTrack($0) != nil }
        let preferred = AudioQuality.allCases.prefix(through: AudioQuality.allCases.firstIndex(of: defaults.audio) ?? 0)
        audio = preferred.reversed().first { audioQualities.contains($0) } ?? audioQualities.first
        if let initial = qualities.first(where: { $0 <= defaults.quality.rawValue }) ?? qualities.last {
            selectQuality(initial, preferredCodec: defaults.codec.rawValue)
        }
    }

    var codecs: [Int?] {
        video.filter { $0.id == quality }.reduce(into: []) { values, track in
            if !values.contains(track.codecid) { values.append(track.codecid) }
        }
    }

    mutating func selectQuality(_ id: Int, preferredCodec: Int? = nil) {
        let previous = preferredCodec ?? codec
        quality = id
        if let previous, codecs.contains(previous) {
            codec = previous
        } else if let previous, let fallback = codecs.compactMap({ $0 }).filter({ $0 < previous }).max() {
            codec = fallback
        } else {
            codec = codecs.first ?? nil
        }
    }

    var selection: PlaybackSelection {
        PlaybackSelection(quality: quality, codec: codec, audio: audio, isProgressive: isProgressive)
    }

    func streams(matching option: Self) throws -> MediaStreams { try streams(matching: option.selection) }

    func streams(matching selection: PlaybackSelection) throws -> MediaStreams {
        if isProgressive && selection.isProgressive && selection.quality == quality { return .segments(info.segments) }
        if let track = video.first(where: { $0.id == selection.quality && $0.codecid == selection.codec }) {
            let audioTrack = selection.audio.flatMap(info.audioTrack)
            if selection.audio == nil || audioTrack != nil {
                return .dash(video: track.urls, audio: audioTrack?.urls ?? [], codec: track.codecid)
            }
        }
        throw DownKyiError.message("所选音视频流已不可用，请重新解析这个分集。")
    }
}

func httpsURL(_ raw: String) -> URL? {
    let string = raw.hasPrefix("//") ? "https:" + raw : raw
    guard var components = URLComponents(string: string),
          let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
          let host = components.host, !host.isEmpty, components.user == nil, components.password == nil else {
        return nil
    }
    components.scheme = "https"
    return components.url
}

@MainActor
final class BilibiliClient {
    nonisolated static let referer = "https://www.bilibili.com/"
    nonisolated static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/108.0.0.0 Safari/537.36"
    private var session: URLSession
    private let baseConfiguration: URLSessionConfiguration
    private var network = NetworkPreferences()
    private let accountStore: LoginStore?
    private let navigationLifetime: Duration
    private var navigationGeneration = UUID()
    private var navigationLoginState: Bool?
    private var navigationCache: [String: (entry: NavigationEntry, expires: ContinuousClock.Instant)] = [:]
    private var navigationRequests: [String: (id: UUID, task: Task<Envelope<Navigation>, Error>)] = [:]

    private struct NavigationEntry {
        let id: UUID
        let response: Envelope<Navigation>
        let signingKey: String?
    }

    init(configuration: URLSessionConfiguration = .ephemeral, accountStore: LoginStore? = nil,
         navigationLifetime: Duration = .seconds(60)) {
        self.accountStore = accountStore
        self.navigationLifetime = navigationLifetime
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        baseConfiguration = configuration
        session = URLSession(configuration: configuration)
        let storage = session.configuration.httpCookieStorage
        accountStore?.restore().forEach { storage?.setCookie($0) }
    }

    func configure(_ options: NetworkPreferences) {
        guard options != network else { return }
        let previousProxy = network.proxy
        network = options
        resetNavigation()
        guard previousProxy != options.proxy,
              let configuration = baseConfiguration.copy() as? URLSessionConfiguration else { return }
        let previous = session
        if let proxy = options.proxy { proxy.apply(to: configuration) }
        session = URLSession(configuration: configuration)
        let storage = session.configuration.httpCookieStorage
        previous.configuration.httpCookieStorage?.cookies?.forEach { storage?.setCookie($0) }
        previous.finishTasksAndInvalidate()
    }

    var isLoggedIn: Bool {
        session.configuration.httpCookieStorage?.cookies?.contains {
            $0.name == "SESSDATA" && ($0.expiresDate ?? .distantFuture) > Date()
        } ?? false
    }

    func clearSavedLogin() throws { try accountStore?.remove() }

    func logout() {
        let storage = session.configuration.httpCookieStorage
        storage?.cookies?.forEach { storage?.deleteCookie($0) }
        resetNavigation()
    }

    func loginQR() async throws -> LoginQR {
        try await value("/x/passport-login/web/qrcode/generate", host: "passport.bilibili.com")
    }

    func pollLogin(_ key: String) async throws -> LoginPoll {
        let result: LoginPoll = try await value("/x/passport-login/web/qrcode/poll", ["qrcode_key": key], host: "passport.bilibili.com")
        if result.code == 0 && !isLoggedIn, let url = result.url {
            storeLoginCookies(from: url)
        }
        if result.code == 0 && isLoggedIn {
            resetNavigation()
            do { try accountStore?.save(session.configuration.httpCookieStorage?.cookies ?? []) }
            catch { throw DownKyiError.message("本次扫码已登录，但无法写入本地会话文件。") }
        }
        return result
    }

    func cover(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(for: request(url))
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true else {
            throw DownKyiError.message("封面加载失败。")
        }
        return data
    }

    func search(_ text: String) async throws -> MediaItem {
        var input = try BiliInput.parse(text)
        if case .short(let url) = input {
            let secureURL = try httpsURL(url.absoluteString).unwrap("短链格式无效。")
            let (_, response) = try await session.data(for: request(secureURL), delegate: ShortLinkRedirect())
            guard let destination = response.url, let host = destination.host,
                  BiliInput.isBiliHost(host) else {
                throw DownKyiError.message("B 站短链未跳转到站内视频页面。")
            }
            input = try BiliInput.parse(destination.absoluteString)
        }

        switch input {
        case .video(let key, let id, let page):
            let detail: VideoDetail = try await value("/x/web-interface/wbi/view", [key: id], signed: true)
            let parts = detail.pages.filter { $0.cid > 0 }.map {
                MediaPart(id: $0.cid, title: $0.part, number: $0.page, duration: $0.duration,
                          aid: detail.aid, bvid: detail.bvid, cid: $0.cid, kind: .video)
            }
            let chosen = parts.first { $0.number == page } ?? parts.first
            var item = try makeItem(title: detail.title, cover: detail.pic, parts: parts, selected: chosen)
            item.published = detail.pubdate.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            item.uploader = detail.owner?.name
            item.uploaderID = detail.owner?.mid
            item.uploaderAvatar = detail.owner?.face.flatMap(httpsURL)
            item.category = detail.tname
            item.summary = detail.desc
            item.statistics = detail.stat
            return item
        case .season(let kind, let key, let id):
            var parameters = [key: id]
            if key == "media_id" {
                let review: BangumiReview = try await value("/pgc/review/user", parameters)
                parameters = ["season_id": String(review.media.seasonId)]
            }
            let path = kind == .cheese ? "/pugv/view/web/season" : "/pgc/view/web/season"
            let detail: SeasonDetail = try await value(path, parameters)
            var seen = Set<Int64>()
            let sections = [detail.episodes ?? []] + (detail.section ?? []).map { $0.episodes ?? [] }
            let episodes = sections.enumerated().flatMap { index, episodes in episodes.map { (index, $0) } }
                .filter { ($0.1.cid ?? 0) > 0 && seen.insert($0.1.id).inserted }
            let parts = episodes.enumerated().compactMap { offset, entry -> MediaPart? in
                    let (section, episode) = entry
                    guard let cid = episode.cid else { return nil }
                    let title = [episode.title, episode.longTitle].compactMap { $0 }
                        .filter { !$0.isEmpty }.joined(separator: " · ")
                    let duration = episode.duration.map { kind == .bangumi ? $0 / 1000 : $0 }
                    return MediaPart(id: episode.id, title: title, number: offset + 1, duration: duration,
                                     aid: episode.aid, bvid: episode.bvid, cid: cid, kind: kind, section: section,
                                     cover: episode.cover.flatMap(httpsURL),
                                     published: episode.pubTime.map { Date(timeIntervalSince1970: TimeInterval($0)) })
                }
            let chosen = parts.first { key == "ep_id" && String($0.id) == id } ?? parts.first
            var item = try makeItem(title: detail.title, cover: detail.cover, parts: parts, selected: chosen)
            item.summary = detail.evaluate ?? detail.subtitle
            return item
        case .short:
            throw DownKyiError.message("无法解析这条短链。请粘贴浏览器打开后的完整链接。")
        }
    }

    func streams(for part: MediaPart, choice: QualityChoice) async throws -> MediaStreams {
        let (info, access) = try await playURL(for: part, maximum: choice.quality.rawValue)
        return try info.streams(choice: choice, access: access)
    }

    func playbackOptions(for part: MediaPart, defaults: QualityChoice, requestedQuality: Int? = nil) async throws -> PlaybackOptions {
        let (info, access) = try await playURL(for: part, maximum: requestedQuality ?? Quality.best.rawValue)
        return try PlaybackOptions(info: info, access: access, defaults: defaults)
    }

    private func playURL(for part: MediaPart, maximum: Int) async throws -> (PlayURL, PlaybackAccess) {
        let host = "api.bilibili.com"
        var parameters = ["cid": String(part.cid), "fourk": "1", "fnver": "0", "fnval": "4048"]
        if let bvid = part.bvid, !bvid.isEmpty { parameters["bvid"] = bvid }
        else if let aid = part.aid { parameters["aid"] = String(aid) }
        if part.kind == .video {
            parameters["from_client"] = "BROWSER"
            let (info, navigation): (PlayURL, Envelope<Navigation>) = try await signedValue(
                "/x/player/wbi/playurl", host: host
            ) { navigation in
                var query = parameters
                query["qn"] = String(min(maximum, self.playbackAccess(for: navigation).maximumQuality))
                return query
            }
            return (info, playbackAccess(for: navigation))
        }
        let access = playbackAccess(for: try await navigation(host: host).response)
        parameters["qn"] = String(min(maximum, access.maximumQuality))
        parameters["ep_id"] = String(part.id)
        let path = part.kind == .bangumi ? "/pgc/player/web/playurl" : "/pugv/player/web/playurl"
        let info: PlayURL = try await value(path, parameters)
        return (info, access)
    }

    private func playbackAccess(for navigation: Envelope<Navigation>) -> PlaybackAccess {
        let loggedIn = navigation.data?.isLogin ?? (navigation.code == 0 && isLoggedIn)
        return !loggedIn ? .guest : (navigation.data?.vipStatus == 1 ? .vip : .member)
    }

    private func makeItem(title: String, cover: String?, parts: [MediaPart], selected: MediaPart?) throws -> MediaItem {
        guard let selected else { throw DownKyiError.message("该链接没有可选分集。") }
        return MediaItem(title: title, cover: cover.flatMap(httpsURL),
                         parts: parts, initialSelection: [selected.id])
    }

    func value<Value: Decodable>(
        _ path: String, _ parameters: [String: String] = [:],
        host: String = "api.bilibili.com", signed: Bool = false
    ) async throws -> Value {
        if signed {
            let (result, _): (Value, Envelope<Navigation>) = try await signedValue(path, host: host) { _ in parameters }
            return result
        }
        return try responseValue(await load(path, parameters, host: host))
    }

    private func signedValue<Value: Decodable>(_ path: String, host: String,
        parameters: (Envelope<Navigation>) -> [String: String]
    ) async throws -> (Value, Envelope<Navigation>) {
        var entry = try await navigation(host: host)
        let generation = navigationGeneration
        let loggedIn = isLoggedIn
        func request(_ entry: NavigationEntry) async throws -> Envelope<Value> {
            try Task.checkCancellation()
            let query = try signedQuery(parameters(entry.response), navigation: entry)
            let response: Envelope<Value> = try await load(path, query, host: host)
            guard generation == navigationGeneration, loggedIn == isLoggedIn else { throw CancellationError() }
            return response
        }
        var envelope = try await request(entry)
        if envelope.code != 0,
           let message = envelope.message?.lowercased(),
           ["wbi", "w_rid", "wts", "签名"].contains(where: { message.contains($0) }) {
            entry = try await navigation(host: host, replacing: entry.id)
            guard generation == navigationGeneration else { throw CancellationError() }
            envelope = try await request(entry)
        }
        return (try responseValue(envelope), entry.response)
    }

    private func responseValue<Value: Decodable>(_ envelope: Envelope<Value>) throws -> Value {
        guard envelope.code == 0 else {
            throw DownKyiError.message("B 站返回 \(envelope.code) · \(envelope.message ?? "请求失败")")
        }
        return try (envelope.data ?? envelope.result).unwrap("B 站响应中没有所需数据。")
    }

    private func resetNavigation() {
        navigationGeneration = UUID()
        navigationLoginState = isLoggedIn
        navigationCache.removeAll()
        for request in navigationRequests.values { request.task.cancel() }
        navigationRequests.removeAll()
    }

    private func navigation(host: String, replacing rejectedID: UUID? = nil) async throws -> NavigationEntry {
        try Task.checkCancellation()
        let loggedIn = isLoggedIn
        if navigationLoginState != loggedIn {
            resetNavigation()
        }
        if let cached = navigationCache[host] {
            if cached.expires > .now, cached.entry.id != rejectedID { return cached.entry }
            navigationCache[host] = nil
        }
        let generation = navigationGeneration
        let request: (id: UUID, task: Task<Envelope<Navigation>, Error>)
        if let pending = navigationRequests[host] {
            request = pending
        } else {
            request = (UUID(), Task { try await load("/x/web-interface/nav", [:], host: host) })
            navigationRequests[host] = request
        }
        let result = await request.task.result
        guard generation == navigationGeneration, loggedIn == isLoggedIn else { throw CancellationError() }
        let isCurrent = navigationRequests[host]?.id == request.id
        if isCurrent { navigationRequests[host] = nil }
        let response = try result.get()
        let signingKey = response.data?.wbiImg.flatMap { try? WBISign.key(imageURL: $0.imgUrl, subURL: $0.subUrl) }
        let entry = NavigationEntry(id: request.id, response: response, signingKey: signingKey)
        if isCurrent, response.code == 0 || response.code == -101, signingKey != nil {
            navigationCache[host] = (entry, .now.advanced(by: navigationLifetime))
        }
        try Task.checkCancellation()
        return entry
    }

    private func signedQuery(_ query: [String: String], navigation: NavigationEntry) throws -> [String: String] {
        if let key = navigation.signingKey { return WBISign.parameters(query, key: key) }
        let response = navigation.response
        guard response.data?.wbiImg != nil else {
            throw DownKyiError.message("无法获取 B 站签名参数（\(response.code) · \(response.message ?? "缺少数据")）。")
        }
        throw DownKyiError.message("B 站返回了无效的 WBI 签名参数。")
    }

    private func load<Value: Decodable>(_ path: String, _ query: [String: String], host: String) async throws -> Envelope<Value> {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        if !query.isEmpty { components.percentEncodedQuery = WBISign.queryString(query) }
        let url = try components.url.unwrap("无法生成 B 站接口地址。")
        let (data, response) = try await session.data(for: request(url))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw DownKyiError.message("B 站请求失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）。")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(Envelope<Value>.self, from: data)
        } catch {
            throw DownKyiError.message("无法读取 B 站响应（\(path)）。")
        }
    }

    private func request(_ url: URL) throws -> URLRequest {
        if network.usesProxy && network.proxy == nil {
            throw DownKyiError.message("请先在「设置」中填写有效的代理地址和端口。")
        }
        var request = URLRequest(url: url)
        request.setValue(network.resolvedUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.referer, forHTTPHeaderField: "Referer")
        return request
    }

    func attachmentData(_ url: URL, allowsEmpty: Bool = false) async throws -> (Data, URLResponse) {
        let (data, response) = try await session.data(for: request(url))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, allowsEmpty || !data.isEmpty else {
            throw DownKyiError.message("附加文件下载失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）。")
        }
        return (data, response)
    }

    private func storeLoginCookies(from rawURL: String) {
        guard let components = URLComponents(string: rawURL), components.scheme == "https",
              let host = components.host, BiliInput.isBiliHost(host),
              let items = components.queryItems,
              let storage = session.configuration.httpCookieStorage else { return }

        for item in items where LoginStore.cookieNames.contains(item.name) {
            guard let value = item.value, !value.isEmpty,
                  value.rangeOfCharacter(from: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: ";"))) == nil else { continue }
            var properties: [HTTPCookiePropertyKey: Any] = [
                    .name: item.name, .value: value.replacingOccurrences(of: ",", with: "%2C"),
                    .domain: ".bilibili.com", .path: "/", .secure: "TRUE"
            ]
            if let text = items.first(where: { $0.name == "Expires" })?.value,
               let seconds = Double(text), seconds.isFinite, seconds > 0 {
                properties[.expires] = seconds > 1_000_000_000
                    ? Date(timeIntervalSince1970: seconds) : Date().addingTimeInterval(seconds)
            }
            guard let cookie = HTTPCookie(properties: properties) else { continue }
            storage.setCookie(cookie)
        }
    }
}

private final class ShortLinkRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let host = request.url?.host ?? ""
        let allowed = host == "b23.tv" || BiliInput.isBiliHost(host)
        completionHandler(allowed && request.url?.scheme == "https" ? request : nil)
    }
}

// Ported from DownKyi.Core/BiliApi/Sign/WbiSign.cs.
enum WBISign {
    private static let order = [46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
                                27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13]
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func parameters(_ values: [String: String], imageURL: String, subURL: String,
                           time: Int64 = Int64(Date().timeIntervalSince1970)) throws -> [String: String] {
        try parameters(values, key: key(imageURL: imageURL, subURL: subURL), time: time)
    }

    static func key(imageURL: String, subURL: String) throws -> String {
        let keys = [imageURL, subURL].compactMap { URL(string: $0)?.deletingPathExtension().lastPathComponent }
        guard keys.count == 2, keys.allSatisfy({ $0.utf8.count == 32 }) else {
            throw DownKyiError.message("B 站返回了无效的 WBI 签名参数。")
        }
        let source = Array(keys.joined().utf8)
        return String(decoding: order.map { source[$0] }, as: UTF8.self)
    }

    static func parameters(_ values: [String: String], key: String,
                           time: Int64 = Int64(Date().timeIntervalSince1970)) -> [String: String] {
        var result = values.mapValues { String($0.filter { !"!'()*".contains($0) }) }
        result["wts"] = String(time)
        let digest = Insecure.MD5.hash(data: Data((queryString(result) + key).utf8))
        result["w_rid"] = digest.map { String(format: "%02x", $0) }.joined()
        return result
    }

    static func queryString(_ values: [String: String]) -> String {
        values.sorted { $0.key < $1.key }.map { key, value in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
            return "\(encodedKey)=\(encodedValue)"
        }.joined(separator: "&")
    }
}

extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let value = self else { throw DownKyiError.message(message) }
        return value
    }
}
