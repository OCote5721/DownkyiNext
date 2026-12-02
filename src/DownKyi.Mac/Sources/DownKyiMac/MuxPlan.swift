import Foundation

struct MuxPlan: Codable {
    enum Input: Codable {
        case dash(video: Bool, audio: Bool, hevc: Bool)
        case segments(count: Int, video: Bool, audio: Bool)
    }

    struct TextTrack: Codable {
        enum Format: String, Codable { case srt, ass }
        let format: Format
        let language: String?
        private var danmaku: Bool?

        var isDanmaku: Bool { danmaku ?? (format == .ass) }

        init(format: Format, language: String?, isDanmaku: Bool) {
            self.format = format
            self.language = language
            self.danmaku = isDanmaku
        }

        func name(at index: Int) -> String { "text-\(index).\(format.rawValue)" }
    }

    let input: Input
    let fileExtension: String
    var outputReady = false
    var textTracks: [TextTrack]?

    static func load(in folder: URL) -> MuxPlan? {
        guard let data = try? Data(contentsOf: file(in: folder)),
              let plan = try? JSONDecoder().decode(Self.self, from: data),
              ["mp4", "m4a", "flv", "mkv"].contains(plan.fileExtension) else { return nil }
        return plan
    }

    func save(in folder: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.file(in: folder), options: .atomic)
    }

    func output(in folder: URL) -> URL {
        folder.appendingPathComponent("output.\(fileExtension)")
    }

    mutating func stageTextTracks(_ attachments: [Attachment], in folder: URL) throws {
        if fileExtension == "mp4", attachments.count > 1 || attachments.contains(where: {
            $0.extensionName != "srt" || $0.isDanmaku
        }) {
            throw DownKyiError.message("MP4 只支持封装一条普通 SRT 字幕。")
        }
        var tracks: [TextTrack] = []
        for (index, attachment) in attachments.enumerated() {
            guard let format = TextTrack.Format(rawValue: attachment.extensionName) else {
                throw DownKyiError.message("不支持封装此字幕格式。")
            }
            let track = TextTrack(format: format, language: attachment.language, isDanmaku: attachment.isDanmaku)
            try attachment.data.write(to: folder.appendingPathComponent(track.name(at: index)), options: .atomic)
            tracks.append(track)
        }
        textTracks = tracks
        try save(in: folder)
    }

    func arguments(in folder: URL) throws -> [String] {
        var inputs: [String] = []
        var maps: [String] = []
        var flags = ["-c", "copy"]
        let inputCount: Int
        switch input {
        case .dash(let video, let audio, let hevc):
            if video {
                try require("video.m4s", in: folder)
                inputs += ["-i", "video.m4s"]
                maps += ["-map", "0:v:0"]
            }
            if audio {
                try require("audio.m4s", in: folder)
                inputs += ["-i", "audio.m4s"]
                maps += ["-map", video ? "1:a:0" : "0:a:0"]
            }
            inputCount = (video ? 1 : 0) + (audio ? 1 : 0)
            if video && hevc && fileExtension == "mp4" { flags += ["-tag:v", "hvc1"] }
        case .segments(let count, let video, let audio):
            guard (1...100_000).contains(count) else { throw DownKyiError.message("媒体分段数量无效。") }
            let names = (0..<count).map { "segment-\($0).media" }
            for name in names { try require(name, in: folder) }
            maps = (video ? ["-map", "0:v:0"] : []) + (audio ? ["-map", video ? "0:a:0?" : "0:a:0"] : [])
            inputCount = 1
            if count == 1 {
                inputs = ["-i", names[0]]
            } else {
                let list = names.map { "file '\($0)'\n" }.joined()
                try list.write(to: folder.appendingPathComponent("segments.txt"), atomically: false, encoding: .utf8)
                inputs = ["-f", "concat", "-safe", "1", "-i", "segments.txt"]
            }
        }
        let tracks = textTracks ?? []
        if fileExtension == "mp4" && !tracks.isEmpty { flags += ["-c:s", "mov_text"] }
        let defaultTrack = tracks.firstIndex { !$0.isDanmaku }
        for (index, track) in tracks.enumerated() {
            let name = track.name(at: index)
            try require(name, in: folder)
            inputs += ["-i", name]
            maps += ["-map", "\(inputCount + index):s:0"]
            let title = track.isDanmaku ? "弹幕" : "字幕" + (track.language.map { " · \($0)" } ?? "")
            flags += ["-metadata:s:s:\(index)", "title=\(title)",
                      "-disposition:s:\(index)", index == defaultTrack ? "default" : "0"]
            if fileExtension == "mp4" { flags += ["-metadata:s:s:\(index)", "handler_name=\(title)"] }
            if let language = track.language { flags += ["-metadata:s:s:\(index)", "language=\(language)"] }
        }
        return inputs + maps + flags
    }

    private static func file(in folder: URL) -> URL {
        folder.appendingPathComponent("mux-plan.json")
    }

    private func require(_ name: String, in folder: URL) throws {
        if TransferCheckpoint.size(of: folder.appendingPathComponent(name)) <= 0 {
            throw DownKyiError.message("找不到完整的已下载文件 \(name)。")
        }
    }
}
