import Foundation

struct TransferCheckpoint: Codable {
    let identity: String
    let validator: String?
    var completed: Int64?

    static func identity(of url: URL) -> String { url.path }

    private static func file(for target: URL) -> URL {
        target.appendingPathExtension("resume.json")
    }

    static func load(for target: URL) -> Self? {
        guard let data = try? Data(contentsOf: file(for: target)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save(for target: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.file(for: target), options: .atomic)
    }

    static func size(of target: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: target.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular else { return 0 }
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func validator(in response: HTTPURLResponse) -> String? {
        if let tag = response.value(forHTTPHeaderField: "ETag"), tag.hasPrefix("\""), tag.hasSuffix("\"") {
            return tag
        }
        return response.value(forHTTPHeaderField: "Last-Modified")
    }

    static func rangeTotal(in response: HTTPURLResponse, startingAt offset: Int64,
                           endingAt end: Int64? = nil) -> Int64? {
        guard let header = response.value(forHTTPHeaderField: "Content-Range"), header.hasPrefix("bytes ") else { return nil }
        let values = header.dropFirst(6).split(whereSeparator: { $0 == "-" || $0 == "/" })
        guard values.count == 3, Int64(values[0]) == offset,
              let last = Int64(values[1]), let total = Int64(values[2]),
              total > offset, last >= offset, last < total, last == (end ?? (total - 1)) else { return nil }
        return total
    }
}

enum TransferResumeError: Error {
    case invalidRange
}
