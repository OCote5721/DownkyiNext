import Foundation

struct DanmakuComment {
    var time = 0
    var mode = 1
    var color = 0xffffff
    var text = ""

    static func decodeSegment(_ data: Data) throws -> [Self] {
        var message = ProtoReader(Array(data)[...])
        var comments: [Self] = []
        while let field = try message.next() {
            if field.number == 1, let bytes = field.bytes {
                var element = ProtoReader(bytes)
                var comment = Self()
                while let property = try element.next() {
                    switch property.number {
                    case 2: comment.time = property.integer ?? comment.time
                    case 3: comment.mode = property.integer ?? comment.mode
                    case 5: comment.color = property.integer ?? comment.color
                    case 7: comment.text = property.bytes.map { String(decoding: $0, as: UTF8.self) } ?? ""
                    default: break
                    }
                }
                if comment.time <= 86_400_000 && !comment.text.isEmpty { comments.append(comment) }
            }
        }
        return comments
    }
}

// Wire fields used by DmSegMobileReply and DanmakuElem in the original project.
private struct ProtoReader {
    struct Field {
        let number: Int
        var integer: Int?
        var bytes: ArraySlice<UInt8>?
    }

    private var buffer: ArraySlice<UInt8>
    private static let invalid = DownKyiError.message("无法读取 B 站弹幕数据。")

    init(_ buffer: ArraySlice<UInt8>) {
        self.buffer = buffer
    }

    mutating func next() throws -> Field? {
        guard !buffer.isEmpty else { return nil }
        let tag = try varint()
        guard tag >= 8, tag <= UInt64(UInt32.max) else { throw Self.invalid }
        var field = Field(number: Int(tag >> 3))
        switch tag & 7 {
        case 0: field.integer = Int(exactly: try varint())
        case 1: _ = try take(8)
        case 2:
            guard let count = Int(exactly: try varint()) else { throw Self.invalid }
            field.bytes = try take(count)
        case 5: _ = try take(4)
        default: throw Self.invalid
        }
        return field
    }

    private mutating func varint() throws -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard let byte = buffer.popFirst(), shift < 63 || byte <= 1 else { throw Self.invalid }
            value |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return value }
        }
        throw Self.invalid
    }

    private mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count <= buffer.count else { throw Self.invalid }
        let result = buffer.prefix(count)
        buffer = buffer.dropFirst(count)
        return result
    }
}

enum DanmakuLayout: String, Codable, CaseIterable, Identifiable {
    case avoidOverlap, cycleRows

    var id: Self { self }
    var label: String { self == .avoidOverlap ? "按行避让" : "循环用行" }
}

struct DanmakuPreferences: Codable, Equatable {
    var hideTop = false
    var hideBottom = false
    var hideScrolling = false
    var customResolution = false
    var width = 1920
    var height = 1080
    var font = "PingFang SC"
    var fontSize = 50
    var rows = 0
    var layout = DanmakuLayout.avoidOverlap

    private func includes(_ comment: DanmakuComment) -> Bool {
        switch comment.mode {
        case 1, 2, 3, 6: return !hideScrolling
        case 4: return !hideBottom
        case 5: return !hideTop
        default: return false
        }
    }

    func renderSRT(_ comments: [DanmakuComment]) -> String {
        let lines = comments.filter(includes).sorted { $0.time < $1.time }.map { comment in
            let start = Double(comment.time) / 1000
            return SubtitleDocument.Line(from: start, to: start + 4, content: comment.text)
        }
        return SubtitleDocument.srt(lines)
    }

    func render(_ comments: [DanmakuComment]) -> String {
        let screenWidth = customResolution ? min(max(width, 320), 8192) : 1920
        let screenHeight = customResolution ? min(max(height, 180), 4320) : 1080
        let size = min(max(fontSize, 10), 120)
        var fontName = font.components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: ",")))
            .joined().trimmingCharacters(in: .whitespacesAndNewlines)
        if fontName.isEmpty { fontName = "PingFang SC" }

        let lineHeight = size + 4
        let maxRows = max(1, screenHeight / lineHeight)
        let rowCount = rows > 0 ? min(rows, maxRows) : maxRows
        var rowEnd = Array(repeating: 0, count: rowCount)
        var cycle = 0
        var output = """
        [Script Info]
        ScriptType: v4.00+
        ScaledBorderAndShadow: yes
        WrapStyle: 2
        PlayResX: \(screenWidth)
        PlayResY: \(screenHeight)

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,\(fontName),\(size),&H00FFFFFF,&H00FFFFFF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,7,0,0,0,1

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

        """

        for comment in comments.sorted(by: { $0.time < $1.time }) {
            let scrolling = [1, 2, 3, 6].contains(comment.mode)
            let bottom = comment.mode == 4
            guard includes(comment) else { continue }

            let end = comment.time + (scrolling ? 7000 : 4000)
            let row: Int
            if layout == .cycleRows {
                row = cycle % rowCount
                cycle += 1
            } else {
                let order = bottom ? Array(rowEnd.indices.reversed()) : Array(rowEnd.indices)
                guard let free = order.first(where: { rowEnd[$0] <= comment.time }) else { continue }
                row = free
                rowEnd[row] = end
            }

            let y = (bottom && layout == .cycleRows ? rowCount - 1 - row : row) * lineHeight
            let text = comment.text.prefix(300).replacingOccurrences(of: "\\", with: "＼")
                .replacingOccurrences(of: "{", with: "｛").replacingOccurrences(of: "}", with: "｝")
                .components(separatedBy: .newlines).joined(separator: " ")
            let position: String
            if scrolling {
                let far = screenWidth + size
                let near = -text.count * size
                let x1 = comment.mode == 6 ? near : far
                let x2 = comment.mode == 6 ? far : near
                position = "\\an7\\move(\(x1),\(y),\(x2),\(y))"
            } else {
                position = "\\an8\\pos(\(screenWidth / 2),\(y))"
            }
            let rgb = comment.color
            let bgr = ((rgb & 0xff) << 16) | (rgb & 0xff00) | ((rgb >> 16) & 0xff)
            let color = String(format: "%06X", bgr)
            output += "Dialogue: 0,\(assTimestamp(comment.time)),\(assTimestamp(end)),Default,,0,0,0,,{\(position)\\c&H\(color)&}\(text)\n"
        }
        return output
    }

}
