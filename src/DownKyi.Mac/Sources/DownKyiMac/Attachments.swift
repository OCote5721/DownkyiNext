import CryptoKit
import Foundation

struct Attachment {
    let data: Data
    let suffix: String
    let extensionName: String
    var language: String?
    var isDanmaku = false
    var subtitleID: String?

    func save(as name: String, to folder: URL, in work: URL, label: String, key: String) throws -> URL {
        let publication = AttachmentPublication(key: key, label: label, name: name + suffix, fileExtension: extensionName)
        return try publication.save(data, in: work, to: folder)
    }
}

struct AttachmentPublication: Codable {
    let key: String
    let label: String
    let name: String
    let fileExtension: String

    private static let descriptor = "attachment.json"

    private static func prefix(for work: URL) -> String { "attachment-\(work.lastPathComponent)-" }

    private func directory(in work: URL) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return work.appendingPathComponent(Self.prefix(for: work) + digest, isDirectory: true)
    }

    func save(_ data: Data, in work: URL, to folder: URL) throws -> URL {
        let directory = directory(in: work)
        if let recovered = MediaPublication.recover(in: directory, to: folder) { return recovered }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let local = directory.appendingPathComponent("attachment.\(fileExtension)")
        try data.write(to: local, options: .atomic)
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent(Self.descriptor), options: .atomic)
        return try MediaPublication.publish(local, as: name, in: directory, to: folder)
    }

    static func restore(_ job: inout DownloadJob, in work: URL) {
        for directory in directories(in: work) {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(descriptor)),
                  let entry = try? JSONDecoder().decode(Self.self, from: data),
                  let output = MediaPublication.recover(in: directory, to: job.folder) else { continue }
            if job.savedAttachments == nil { job.savedAttachments = [:] }
            if let previous = job.savedAttachments?[entry.key], previous != output {
                job.outputs.removeAll { $0 == previous }
            }
            job.savedAttachments?[entry.key] = output
            if !job.outputs.contains(output) { job.outputs.append(output) }
            if entry.label == "封面" || entry.label == "弹幕" { job.completedAttachments.insert(entry.label) }
        }
    }

    static func cleanStaging(in work: URL, to folder: URL) {
        for directory in directories(in: work) { MediaPublication.cleanStaging(in: directory, to: folder) }
    }

    private static func directories(in work: URL) -> [URL] {
        let children = try? FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
        return (children ?? []).filter { $0.lastPathComponent.hasPrefix(prefix(for: work)) }
    }
}

struct SubtitleBatch {
    var attachments: [Attachment] = []
    var errors: [String] = []
}

extension BilibiliClient {
    func coverAttachment(_ url: URL) async throws -> Attachment {
        let (data, response) = try await attachmentData(url)
        let types = ["image/jpeg": "jpg", "image/png": "png", "image/webp": "webp", "image/avif": "avif",
                     "image/gif": "gif"]
        guard let type = response.mimeType, let ext = types[type] else {
            throw DownKyiError.message("B 站未返回可识别的封面文件。")
        }
        return Attachment(data: data, suffix: "", extensionName: ext)
    }

    func subtitles(for part: MediaPart, format: TextExportFormat = .srt, cachedIn folder: URL? = nil) async throws -> [Attachment] {
        let batch = try await subtitleBatch(for: part, format: format, cachedIn: folder)
        guard batch.errors.isEmpty else { throw DownKyiError.message(batch.errors.joined(separator: "\n")) }
        return batch.attachments
    }

    func subtitleBatch(for part: MediaPart, format: TextExportFormat, skipping saved: Set<String> = [],
                       cachedIn folder: URL? = nil) async throws -> SubtitleBatch {
        guard format != .none else { return SubtitleBatch() }
        var query = ["cid": String(part.cid)]
        if let aid = part.aid { query["avid"] = String(aid) }
        if let bvid = part.bvid { query["bvid"] = bvid }
        let response: PlayerMetadata = try await value("/x/player/wbi/v2", query, signed: true)
        var batch = SubtitleBatch()
        var occurrences: [String: Int] = [:]
        for track in response.subtitle?.subtitles ?? [] {
            try Task.checkCancellation()
            occurrences[track.lan, default: 0] += 1
            let id = track.id.map { "id:\($0)" } ?? "language:\(track.lan):\(occurrences[track.lan, default: 1])"
            guard !saved.contains(id) else { continue }
            do {
                let cacheName = Data(id.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
                let cache = folder?.appendingPathComponent("subtitle-\(cacheName).\(format.rawValue)")
                let data: Data
                if let cache, let previous = try? Data(contentsOf: cache) {
                    data = previous
                } else {
                    let url = try track.subtitleUrl.flatMap(httpsURL).unwrap("字幕链接无效。")
                    let (response, _) = try await attachmentData(url)
                    let subtitles = try JSONDecoder().decode(SubtitleDocument.self, from: response)
                    let text = format == .ass ? subtitles.ass() : subtitles.srt()
                    data = Data(text.utf8)
                    if let cache { try data.write(to: cache, options: .atomic) }
                }
                if !data.isEmpty {
                    batch.attachments.append(Attachment(data: data, suffix: ".\(track.lan)", extensionName: format.rawValue,
                                                        language: track.lan, subtitleID: id))
                }
            } catch {
                try Task.checkCancellation()
                batch.errors.append("\(track.lan) · \(error.localizedDescription)")
            }
        }
        return batch
    }

    func danmaku(for part: MediaPart, settings: DanmakuPreferences, format: TextExportFormat = .ass) async throws -> [Attachment] {
        guard format != .none else { return [] }
        let seconds = min(max(part.duration ?? 1, 1), 86_400)
        let segmentCount = (seconds + 359) / 360
        var comments: [DanmakuComment] = []
        for index in 1...segmentCount {
            let query = ["type": "1", "oid": String(part.cid), "pid": String(part.aid ?? 0),
                         "segment_index": String(index)]
            let url = try URL(string: "https://api.bilibili.com/x/v2/dm/web/seg.so?" + WBISign.queryString(query))
                .unwrap("无法生成弹幕地址。")
            let (data, _) = try await attachmentData(url, allowsEmpty: true)
            comments += try DanmakuComment.decodeSegment(data)
        }
        guard !comments.isEmpty else { return [] }
        let text = format == .srt ? settings.renderSRT(comments) : settings.render(comments)
        guard !text.isEmpty else { return [] }
        return [Attachment(data: Data(text.utf8), suffix: ".弹幕", extensionName: format.rawValue, isDanmaku: true)]
    }
}

private struct PlayerMetadata: Decodable {
    struct SubtitleInfo: Decodable {
        struct Track: Decodable {
            let lan: String
            let subtitleUrl: String?
            let id: String?

            private enum CodingKeys: String, CodingKey { case lan, subtitleUrl, id, idStr }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                lan = (try? fields.decode(String.self, forKey: .lan)) ?? "und"
                subtitleUrl = try? fields.decode(String.self, forKey: .subtitleUrl)
                id = (try? fields.decode(String.self, forKey: .idStr))
                    ?? (try? fields.decode(String.self, forKey: .id))
                    ?? (try? fields.decode(Int64.self, forKey: .id)).map(String.init)
            }
        }

        let subtitles: [Track]?
    }

    let subtitle: SubtitleInfo?
}

struct SubtitleDocument: Decodable {
    struct Line: Decodable {
        let from: Double
        let to: Double
        let content: String
    }

    let body: [Line]
    let fontSize: Double?
    let fontColor: String?
    let backgroundAlpha: Double?
    let backgroundColor: String?

    private enum CodingKeys: String, CodingKey {
        case body
        case fontSize = "font_size", fontColor = "font_color"
        case backgroundAlpha = "background_alpha", backgroundColor = "background_color"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        body = try fields.decode([Line].self, forKey: .body)
        fontSize = try? fields.decode(Double.self, forKey: .fontSize)
        fontColor = try? fields.decode(String.self, forKey: .fontColor)
        backgroundAlpha = try? fields.decode(Double.self, forKey: .backgroundAlpha)
        backgroundColor = try? fields.decode(String.self, forKey: .backgroundColor)
    }

    func srt() -> String {
        Self.srt(body)
    }

    static func srt(_ lines: [Line]) -> String {
        validLines(lines)
            .enumerated().map { index, line in
                "\(index + 1)\n\(srtTime(line.from)) --> \(srtTime(line.to))\n\(line.content)\n\n"
            }.joined()
    }

    func ass() -> String {
        let lines = Self.validLines(body)
        guard !lines.isEmpty else { return "" }
        let size = fontSize.flatMap { $0.isFinite && (10...120).contains($0) ? Int($0) : nil } ?? 48
        let alpha = backgroundAlpha.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil } ?? 0
        let primary = assColor(fontColor, fallback: 0xffffff, opacity: 1)
        let background = assColor(backgroundColor, fallback: 0, opacity: alpha)
        let borderStyle = alpha > 0 ? 3 : 1
        let border = alpha > 0 ? background : "&H00000000"
        let header = """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 1920
        PlayResY: 1080
        ScaledBorderAndShadow: yes

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,PingFang SC,\(size),\(primary),\(primary),\(border),\(background),0,0,0,0,100,100,0,0,\(borderStyle),2,0,2,30,30,36,1

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

        """
        return header + lines.map { line in
            let text = line.content.replacingOccurrences(of: "\\", with: "＼")
                .replacingOccurrences(of: "{", with: "｛").replacingOccurrences(of: "}", with: "｝")
                .replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: .newlines).joined(separator: "\\N")
            let start = Int((line.from * 1000).rounded())
            let end = max(start + 10, Int((line.to * 1000).rounded()))
            return "Dialogue: 0,\(assTimestamp(start)),\(assTimestamp(end)),Default,,0,0,0,,\(text)\n"
        }.joined()
    }

    private func assColor(_ value: String?, fallback: Int, opacity: Double) -> String {
        let rgb = value.flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) } ?? fallback
        let bgr = ((rgb & 0xff) << 16) | (rgb & 0xff00) | ((rgb >> 16) & 0xff)
        return String(format: "&H%02X%06X", Int(((1 - opacity) * 255).rounded()), bgr)
    }

    private static func validLines(_ lines: [Line]) -> [Line] {
        lines.filter { $0.from.isFinite && $0.to.isFinite && $0.from >= 0 && $0.to > $0.from && $0.to < 1_000_000_000 }
    }

    private static func srtTime(_ seconds: Double) -> String {
        let ms = Int((seconds * 1000).rounded())
        return String(format: "%02lld:%02lld:%02lld,%03lld", Int64(ms / 3_600_000),
                      Int64(ms / 60_000 % 60), Int64(ms / 1000 % 60), Int64(ms % 1000))
    }
}

func assTimestamp(_ milliseconds: Int) -> String {
    "\(milliseconds / 3_600_000)" + String(format: ":%02d:%02d.%02d", milliseconds / 60_000 % 60,
                                            milliseconds / 1000 % 60, milliseconds / 10 % 100)
}
