import Darwin
import Foundation

@MainActor
enum MediaCommand {
    static func run(_ process: Process) async throws -> Int32 {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    try Task.checkCancellation()
                    process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard process.isRunning else { return }
                process.terminate()
                try? await Task.sleep(for: .milliseconds(1500))
                if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
            }
        }
    }

    static func version(of executable: URL, in scratch: URL = Workspace.temp) async throws -> String {
        let data = try await capture(executable, arguments: ["-version"], timeout: .seconds(5), in: scratch)
        let text = String(decoding: data, as: UTF8.self)
        guard let version = text.split(whereSeparator: \Character.isNewline).first,
              version.hasPrefix("ffmpeg version ") else {
            throw DownKyiError.message("该可执行文件未返回 FFmpeg 版本信息。")
        }
        return String(version)
    }

    static func capture(_ executable: URL, arguments: [String], timeout: Duration, in scratch: URL) async throws -> Data {
        let work = scratch.appendingPathComponent("probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let stdout = work.appendingPathComponent("stdout")
        let stderr = work.appendingPathComponent("stderr")
        try Data().write(to: stdout)
        try Data().write(to: stderr)
        let output = try FileHandle(forWritingTo: stdout)
        defer { try? output.close() }
        let errors = try FileHandle(forWritingTo: stderr)
        defer { try? errors.close() }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = work
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        var timedOut = false
        let timer = Task {
            try await Task.sleep(for: timeout)
            if process.isRunning {
                timedOut = true
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
        defer { timer.cancel() }
        let status = try await run(process)
        try Task.checkCancellation()
        if timedOut { throw DownKyiError.message("\(executable.lastPathComponent) 响应超时。") }
        guard status == 0, process.terminationReason == .exit else {
            let log = try FileHandle(forReadingFrom: stderr)
            defer { try? log.close() }
            let details = String(decoding: try log.read(upToCount: 2_000) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw DownKyiError.message(details.isEmpty ? "\(executable.lastPathComponent) 退出（\(status)）。" : details)
        }
        let reader = try FileHandle(forReadingFrom: stdout)
        defer { try? reader.close() }
        let data = try reader.read(upToCount: 1_000_001) ?? Data()
        guard data.count <= 1_000_000 else { throw DownKyiError.message("读取到的媒体信息过大。") }
        return data
    }
}
