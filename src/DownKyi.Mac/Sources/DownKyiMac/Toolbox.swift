import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum BilibiliIdentifiers {
    private static let alphabet = Array("fZodR9XQDSUm21yCkr6zBqiveYah8bt4xsWpHnJE7jL5VG3guMTKNPAwcF")
    private static let positions = [11, 10, 3, 8, 4, 6]
    private static let mask: UInt64 = 177451812
    private static let offset: UInt64 = 8728348608

    static func convert(_ input: String) throws -> String {
        guard case let .video(key, value, _) = try BiliInput.parse(input) else {
            throw DownKyiError.message("请输入 AV、BV 或相应的视频链接。")
        }
        if key == "aid", let id = UInt64(value) { return try bv(id) }
        let characters = Array(value)
        let indexes = positions.reversed().compactMap { alphabet.firstIndex(of: characters[$0]) }
        guard indexes.count == 6 else { throw invalid }
        let number = indexes.reduce(UInt64(0)) { $0 * 58 + UInt64($1) }
        guard number >= offset else { throw invalid }
        let aid = (number - offset) ^ mask
        guard aid > 0, try bv(aid) == value else { throw invalid }
        return "av\(aid)"
    }

    private static func bv(_ aid: UInt64) throws -> String {
        let (encoded, overflow) = (aid ^ mask).addingReportingOverflow(offset)
        guard !overflow, encoded < 38_068_692_544 else { throw invalid } // 58^6
        var template = Array("BV1  4 1 7  ")
        var digits = encoded
        for position in positions {
            template[position] = alphabet[Int(digits % 58)]
            digits /= 58
        }
        return String(template)
    }

    private static let invalid = DownKyiError.message("此编号无法用 Windows 1.6.1 的 AV/BV 算法转换。")
}

enum DanmakuSenderLookup {
    private static let crc = (0..<256).map { number in
        (0..<8).reduce(UInt32(number)) { value, _ in
            (value >> 1) ^ (value & 1 == 0 ? 0 : 0xedb88320)
        }
    }
    private static let reverse = Dictionary(uniqueKeysWithValues: crc.enumerated().map { ($0.element >> 24, $0.offset) })

    // As in Windows 1.6.1, search decimal IDs of up to eleven digits.
    static func candidates(_ hash: String) throws -> [UInt64] {
        guard (1...8).contains(hash.count), let target = UInt32(hash, radix: 16) else {
            throw DownKyiError.message("请输入一到八位十六进制弹幕发送者哈希。")
        }
        var prefixes: [[UInt32: UInt64]] = Array(repeating: [:], count: 6)
        prefixes[0][UInt32.max] = 0
        func visitPrefix(_ state: UInt32, _ number: UInt64, _ length: Int) {
            if length == 5 { return }
            for digit in (length == 0 ? 1 : 0)...9 {
                let state = (state >> 8) ^ crc[Int((state ^ UInt32(digit + 48)) & 255)]
                let number = number * 10 + UInt64(digit)
                prefixes[length + 1][state] = number
                visitPrefix(state, number, length + 1)
            }
        }
        visitPrefix(UInt32.max, 0, 0)
        var results = Set<UInt64>()
        func visitSuffix(_ state: UInt32, _ suffix: UInt64, _ factor: UInt64, _ depth: Int) throws {
            if depth >= 1, let prefix = prefixes[5][state] { results.insert(prefix * factor + suffix) }
            guard depth < 6 else { return }
            if depth <= 2 { try Task.checkCancellation() }
            guard let index = reverse[state >> 24] else { return }
            let high = (state ^ crc[index]) << 8
            for digit in 0...9 {
                try visitSuffix(high | UInt32(index ^ (digit + 48)), suffix + UInt64(digit) * factor,
                                factor * 10, depth + 1)
            }
        }
        let targetState = target ^ UInt32.max
        for length in 1...5 { if let number = prefixes[length][targetState] { results.insert(number) } }
        try visitSuffix(targetState, 0, 1, 0)
        return results.sorted()
    }
}

struct SubtitleStream: Decodable, Identifiable {
    let index: Int
    let codec: String
    let tags: [String: String]?

    var id: Int { index }
    var isText: Bool { ["ass", "ssa", "subrip", "srt", "mov_text", "webvtt", "text", "ttml", "microdvd"].contains(codec) }
    var copiesToMKV: Bool {
        ["ass", "ssa", "subrip", "srt", "webvtt", "text", "hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle"].contains(codec)
    }

    func canInclude(in container: VideoContainer) -> Bool { isText || (container == .mkv && copiesToMKV) }

    func label(number: Int) -> String {
        let details = [tags?["title"] ?? tags?["handler_name"], tags?["language"], codec]
            .compactMap { $0 }.filter { !$0.isEmpty && $0 != "und" }
        return (["第 \(number) 轨"] + details).joined(separator: " · ")
    }

    private enum CodingKeys: String, CodingKey { case index, codec = "codec_name", tags }

    @MainActor
    static func read(from source: URL, ffmpeg: URL, in scratch: URL = Workspace.temp) async throws -> [Self] {
        struct Result: Decodable { let streams: [SubtitleStream] }
        let ffprobe = try Workspace.ffprobe(for: ffmpeg).unwrap("找不到 ffprobe。请将它放在 FFmpeg 同目录或 PATH 中。")
        let arguments = ["-v", "error", "-select_streams", "s", "-show_entries",
                         "stream=index,codec_name:stream_tags=title,language,handler_name", "-of", "json", source.path]
        let data = try await MediaCommand.capture(ffprobe, arguments: arguments, timeout: .seconds(15), in: scratch)
        return try JSONDecoder().decode(Result.self, from: data).streams
    }
}

enum ToolboxMediaAction: String, CaseIterable, Identifiable {
    case audio = "提取音频", video = "提取视频", mux = "混流", subtitle = "提取字幕", delogo = "淡化水印"
    var id: Self { self }

    struct Region {
        let x: Int
        let y: Int
        let width: Int
        let height: Int
    }

    struct Mix {
        let container: VideoContainer
        let audio: URL?
        let subtitles: [URL]
        var sourceSubtitles: [SubtitleStream] = []
    }

    struct Subtitle {
        let streamIndex: Int
        let format: TextExportFormat
    }

    @MainActor
    func export(_ source: URL, ffmpeg: URL, in work: URL, region: Region? = nil,
                mix: Mix? = nil, subtitle: Subtitle? = nil) async throws -> URL {
        var arguments = ["-i", source.path]
        let fileExtension: String
        switch self {
        case .audio:
            fileExtension = "m4a"
            arguments += ["-map", "0:a:0", "-c", "copy"]
        case .video:
            fileExtension = "mp4"
            arguments += ["-map", "0:v:0", "-c", "copy"]
        case .mux:
            let mix = try mix.unwrap("请选择封装格式。")
            fileExtension = mix.container.rawValue
            let allowedSubtitles = mix.container == .mp4 ? ["srt"] : ["srt", "ass"]
            guard mix.subtitles.allSatisfy({ allowedSubtitles.contains($0.pathExtension.lowercased()) }) else {
                throw DownKyiError.message("MP4 混流请使用 SRT 字幕，ASS 字幕请选择 MKV。")
            }
            var maps = ["-map", "0:v:0", "-map", mix.audio == nil ? "0:a?" : "1:a:0"]
            guard mix.sourceSubtitles.allSatisfy({ $0.canInclude(in: mix.container) }) else {
                throw DownKyiError.message("所选原字幕轨与目标封装格式不兼容。")
            }
            for stream in mix.sourceSubtitles { maps += ["-map", "0:\(stream.index)"] }
            if let audio = mix.audio { arguments += ["-i", audio.path] }
            let firstSubtitle = mix.audio == nil ? 1 : 2
            for (index, file) in mix.subtitles.enumerated() {
                arguments += ["-i", file.path]
                maps += ["-map", "\(firstSubtitle + index):s:0"]
            }
            arguments += maps + ["-c", "copy"]
            if mix.container == .mp4 && (!mix.subtitles.isEmpty || !mix.sourceSubtitles.isEmpty) {
                arguments += ["-c:s", "mov_text"]
            }
            if mix.container == .mkv {
                for (index, stream) in mix.sourceSubtitles.enumerated() where !stream.copiesToMKV {
                    arguments += ["-c:s:\(index)", "srt"]
                }
            }
        case .subtitle:
            guard let subtitle, subtitle.streamIndex >= 0, subtitle.format != .none else {
                throw DownKyiError.message("请选择要提取的字幕轨及保存格式。")
            }
            fileExtension = subtitle.format.rawValue
            arguments += ["-map", "0:\(subtitle.streamIndex)", "-c:s", subtitle.format == .ass ? "ass" : "srt"]
        case .delogo:
            fileExtension = "mp4"
            guard let region, min(region.x, region.y) >= 0, min(region.width, region.height) >= 2 else {
                throw DownKyiError.message("请输入有效的水印区域。")
            }
            let coordinates = "x=\(region.x):y=\(region.y):w=\(region.width):h=\(region.height)"
            arguments += ["-map", "0:v:0", "-map", "0:a:0?", "-vf", "delogo=\(coordinates)",
                          "-c:v", "libx264", "-c:a", "copy"]
        }
        let processor = MediaDownloader(ffmpeg: ffmpeg, tempDirectory: work)
        return try await processor.mux(arguments, in: work, fileExtension: fileExtension)
    }
}

@MainActor
struct ToolboxView: View {
    let ffmpegPath: String
    @State private var idInput = ""
    @State private var idOutput = ""
    @State private var hash = ""
    @State private var candidates = ""
    @State private var lookup: Task<Void, Never>?
    @State private var action = ToolboxMediaAction.audio
    @State private var inputFile: URL?
    @State private var mixContainer = VideoContainer.mkv
    @State private var mixAudio: URL?
    @State private var mixSubtitles: [URL] = []
    @State private var subtitleStreams: [SubtitleStream] = []
    @State private var keptSubtitleStreams: Set<Int> = []
    @State private var subtitleStreamIndex: Int?
    @State private var subtitleProbeStatus = ""
    @State private var probingSubtitles = false
    @State private var subtitleFormat = TextExportFormat.srt
    @State private var x = 0
    @State private var y = 0
    @State private var width = 120
    @State private var height = 60
    @State private var outputURL: URL?
    @State private var status = ""
    @State private var processing: Task<Void, Never>?
    @FocusState private var editingField: ToolboxField?

    private enum ToolboxField { case identifier, hash, x, y, width, height }

    private func editable<Field: View>(_ fieldView: Field, field: ToolboxField) -> some View {
        fieldView.editableField($editingField, as: field)
    }

    var body: some View {
        Form {
            Section("AV / BV 互转") {
                editable(TextField("编号或视频链接", text: $idInput), field: .identifier)
                    .onSubmit { convertID() }
                Button("转换") { convertID() }.disabled(idInput.isEmpty)
                if !idOutput.isEmpty { Text(idOutput).textSelection(.enabled) }
            }
            Section("弹幕发送者") {
                editable(TextField("弹幕发送者哈希", text: $hash), field: .hash)
                Button("查找匹配 UID") { findSender() }.disabled(hash.isEmpty || lookup != nil)
                if !candidates.isEmpty { Text(candidates).textSelection(.enabled) }
            }
            Section("本地音视频") {
                Picker("操作", selection: $action) {
                    ForEach(ToolboxMediaAction.allCases) { Text($0.rawValue).tag($0) }
                }.disabled(processing != nil)
                LabeledContent("源文件") {
                    HStack {
                        if let inputFile { Text(inputFile.lastPathComponent).lineLimit(1) }
                        Button("选择…") { chooseFile() }.disabled(processing != nil)
                    }
                }
                if action == .delogo {
                    HStack {
                        editable(TextField("X", value: $x, format: .number), field: .x)
                        editable(TextField("Y", value: $y, format: .number), field: .y)
                        editable(TextField("宽", value: $width, format: .number), field: .width)
                        editable(TextField("高", value: $height, format: .number), field: .height)
                    }.disabled(processing != nil)
                }
                if action == .mux { mixControls.disabled(processing != nil) }
                if action == .subtitle {
                    if subtitleStreams.contains(where: \.isText) {
                        Picker("字幕轨", selection: $subtitleStreamIndex) {
                            ForEach(Array(subtitleStreams.enumerated()), id: \.element.id) { number, stream in
                                if stream.isText { Text(stream.label(number: number + 1)).tag(Optional(stream.index)) }
                            }
                        }.disabled(processing != nil)
                    }
                    Picker("导出格式", selection: $subtitleFormat) {
                        Text("SRT").tag(TextExportFormat.srt)
                        Text("ASS").tag(TextExportFormat.ass)
                    }.disabled(processing != nil)
                }
                if (action == .mux || action == .subtitle) && !subtitleProbeStatus.isEmpty {
                    Text(subtitleProbeStatus).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let processing {
                    Button("取消", role: .cancel) { processing.cancel() }
                } else {
                    Button("开始处理") { processMedia() }
                        .disabled(inputFile == nil || (action == .subtitle && subtitleStreamIndex == nil)
                                  || (action == .mux && probingSubtitles))
                }
                if !status.isEmpty { Text(status).textSelection(.enabled) }
                if let outputURL {
                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([outputURL]) }
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { lookup?.cancel() }
        .task(id: action == .mux || action == .subtitle ? inputFile : nil) {
            if (action == .mux || action == .subtitle), let inputFile { await readSubtitleStreams(inputFile) }
        }
    }

    private func readSubtitleStreams(_ source: URL) async {
        subtitleStreams = []
        keptSubtitleStreams = []
        subtitleStreamIndex = nil
        subtitleProbeStatus = "正在读取字幕轨…"
        probingSubtitles = true
        defer { if !Task.isCancelled { probingSubtitles = false } }
        do {
            let ffmpeg = try Workspace.ffmpeg(path: ffmpegPath).unwrap(Workspace.ffmpegUnavailableMessage(for: ffmpegPath))
            let streams = try await SubtitleStream.read(from: source, ffmpeg: ffmpeg)
            try Task.checkCancellation()
            subtitleStreams = streams
            subtitleStreamIndex = streams.first(where: \.isText)?.index
            if streams.isEmpty { subtitleProbeStatus = "源文件没有字幕轨。" }
            else if subtitleStreamIndex == nil { subtitleProbeStatus = "源文件没有可导出为 SRT 或 ASS 的文本字幕轨。" }
            else { subtitleProbeStatus = "" }
        } catch {
            if !Task.isCancelled { subtitleProbeStatus = error.localizedDescription }
        }
    }

    private var mixControls: some View {
        Group {
            Picker("封装格式", selection: $mixContainer) {
                ForEach(VideoContainer.allCases) { Text($0.rawValue.uppercased()).tag($0) }
            }
            if !subtitleStreams.isEmpty {
                ForEach(Array(subtitleStreams.enumerated()), id: \.element.id) { number, stream in
                    Toggle("保留\(stream.label(number: number + 1))", isOn: Binding(
                        get: { keptSubtitleStreams.contains(stream.index) && stream.canInclude(in: mixContainer) },
                        set: { if $0 { keptSubtitleStreams.insert(stream.index) } else { keptSubtitleStreams.remove(stream.index) } }
                    ))
                    .toggleStyle(.checkbox)
                    .disabled(!stream.canInclude(in: mixContainer))
                }
            }
            LabeledContent("替换音频") {
                HStack {
                    if let mixAudio {
                        Text(mixAudio.lastPathComponent).lineLimit(1)
                        Button("移除") { self.mixAudio = nil }
                    }
                    Button("选择…") { chooseFiles(types: [.audio]) { mixAudio = $0.first } }
                }
            }
            LabeledContent("添加字幕") {
                HStack {
                    if !mixSubtitles.isEmpty {
                        Text("\(mixSubtitles.count) 项")
                            .help(mixSubtitles.map(\.lastPathComponent).joined(separator: "\n"))
                        Button("移除") { mixSubtitles = [] }
                    }
                    Button("选择…") {
                        let formats = mixContainer == .mp4 ? ["srt"] : ["srt", "ass"]
                        chooseFiles(types: formats.map { UTType(filenameExtension: $0) ?? .data }, multiple: true) {
                            mixSubtitles = $0
                        }
                    }
                }
            }
        }
    }

    private func convertID() {
        do { idOutput = try BilibiliIdentifiers.convert(idInput) }
        catch { idOutput = error.localizedDescription }
    }

    private func findSender() {
        let input = hash.trimmingCharacters(in: .whitespacesAndNewlines)
        candidates = "正在查找…"
        lookup = Task {
            let worker = Task.detached { try DanmakuSenderLookup.candidates(input) }
            defer { lookup = nil }
            do {
                let values = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                candidates = values.isEmpty ? "未找到匹配 UID。"
                    : "候选 UID（哈希可能碰撞）：" + values.map(String.init).joined(separator: "、")
            } catch is CancellationError { candidates = "" }
            catch { candidates = error.localizedDescription }
        }
    }

    private func chooseFile() {
        let extra = ["mkv", "flv", "m4s"].compactMap { UTType(filenameExtension: $0) }
        chooseFiles(types: [.audiovisualContent, .movie] + extra) {
            if inputFile != $0.first {
                subtitleStreams = []
                keptSubtitleStreams = []
                subtitleStreamIndex = nil
            }
            inputFile = $0.first
        }
    }

    private func chooseFiles(types: [UTType], multiple: Bool = false, completion: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = multiple
        panel.begin { response in
            if response == .OK { completion(panel.urls) }
        }
    }

    private func processMedia() {
        guard let source = inputFile else { return }
        guard let ffmpeg = Workspace.ffmpeg(path: ffmpegPath) else {
            status = Workspace.ffmpegUnavailableMessage(for: ffmpegPath)
            return
        }
        let operation = action
        let region = ToolboxMediaAction.Region(x: x, y: y, width: width, height: height)
        let kept = subtitleStreams.filter { keptSubtitleStreams.contains($0.index) && $0.canInclude(in: mixContainer) }
        let mix = ToolboxMediaAction.Mix(container: mixContainer, audio: mixAudio, subtitles: mixSubtitles, sourceSubtitles: kept)
        let subtitle = subtitleStreamIndex.map { ToolboxMediaAction.Subtitle(streamIndex: $0, format: subtitleFormat) }
        let subtitleNumber = subtitleStreams.firstIndex { $0.index == subtitleStreamIndex }.map { $0 + 1 }
        let work = Workspace.temp.appendingPathComponent("tool-\(UUID().uuidString)", isDirectory: true)
        status = "正在处理…"
        outputURL = nil
        processing = Task {
            defer {
                processing = nil
                try? FileManager.default.removeItem(at: work)
            }
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let file = try await operation.export(source, ffmpeg: ffmpeg, in: work, region: region,
                                                      mix: mix, subtitle: subtitle)
                let actionName = operation == .subtitle ? "字幕 \(subtitleNumber ?? 1)" : operation.rawValue
                let name = source.deletingPathExtension().lastPathComponent + " - " + actionName
                outputURL = try MediaDownloader.moveResult(file, name: name, into: source.deletingLastPathComponent())
                status = "已保存 \(outputURL?.lastPathComponent ?? "")"
            } catch is CancellationError { status = "已取消。" }
            catch { status = error.localizedDescription }
        }
    }
}
