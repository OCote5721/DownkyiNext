import Foundation

enum AriaTransferState: String, Sendable {
    case active, waiting, paused
}

enum Aria2Allocation: String, Codable, CaseIterable, Identifiable {
    case none, prealloc, trunc, falloc

    var id: Self { self }
    var label: String {
        switch self {
        case .none: return "不预分配"
        case .prealloc: return "预分配（prealloc）"
        case .trunc: return "调整文件大小（trunc）"
        case .falloc: return "系统预分配（falloc）"
        }
    }
}

struct Aria2Preferences: Codable, Equatable {
    var enabled = false
    var address = "http://127.0.0.1:6800/jsonrpc"
    var secret = ""
    var sharedDirectory = ""
    var split = 5
    var downloadLimit = 0
    var fileAllocation = Aria2Allocation.none
    var downloadProxy = ""

    var endpoint: URL? {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = value.contains("://") ? value : "http://" + value
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              (1...65535).contains(components.port ?? 6800) else { return nil }
        components.scheme = scheme
        if components.path.isEmpty || components.path == "/" { components.path = "/jsonrpc" }
        if scheme == "http" && components.port == nil { components.port = 6800 }
        return components.url
    }

    var isLoopback: Bool {
        guard let host = endpoint?.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "[::1]" || host == "::1"
    }

    var mediaProxy: String? {
        let text = downloadProxy.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URLComponents(string: text), url.scheme?.lowercased() == "http",
              let host = url.host, !host.isEmpty, let port = url.port, (1...65535).contains(port),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { return nil }
        return text
    }

    func serverDirectory(for local: URL, tempRoot: URL) throws -> String {
        let work = local.deletingLastPathComponent()
        guard work.deletingLastPathComponent().standardizedFileURL.path == tempRoot.standardizedFileURL.path else {
            throw DownKyiError.message("Aria2 下载目录必须位于应用的下载中转目录下。")
        }
        let sharedPath = sharedDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        if sharedPath.isEmpty && isLoopback { return work.resolvingSymlinksInPath().path }
        guard sharedPath.hasPrefix("/") || sharedPath.range(of: #"^[A-Za-z]:/"#, options: .regularExpression) != nil else {
            throw DownKyiError.message("请填写 Aria2 服务器上与本机下载中转目录对应的共享目录绝对路径。")
        }
        return sharedPath.trimmingSuffixSlash() + "/" + work.lastPathComponent
    }
}

private extension String {
    func trimmingSuffixSlash() -> String {
        var path = self
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

final class Aria2Client: Sendable {
    private let options: Aria2Preferences
    private let endpoint: URL
    private let session: URLSession
    private let pollInterval: Duration

    init(_ options: Aria2Preferences, configuration: URLSessionConfiguration = .ephemeral,
         pollInterval: Duration = .milliseconds(450)) throws {
        endpoint = try options.endpoint.unwrap("Aria2 RPC 地址无效。请输入 HTTP 或 HTTPS 地址。")
        self.options = options
        self.pollInterval = pollInterval
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "ProxyAutoConfigEnable": 0,
                                                   "ProxyAutoDiscoveryEnable": 0, "SOCKSEnable": 0]
        session = URLSession(configuration: configuration, delegate: NoRPCRedirect(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func version() async throws -> String {
        do {
            let response: Version = try await call("getVersion", [])
            guard !response.version.isEmpty else { throw DownKyiError.message("Aria2 未返回版本号。") }
            return response.version
        } catch {
            throw connectionError(error)
        }
    }

    func download(_ urls: [URL], to local: URL, tempRoot: URL, userAgent: String,
                  validationConfiguration: URLSessionConfiguration = .ephemeral,
                  interruption: DownloadInterruption? = nil,
                  progress: @escaping @Sendable (TransferMetrics) -> Void) async throws {
        try Task.checkCancellation()
        guard let primary = urls.first else { throw DownKyiError.message("B 站未提供有效的媒体下载地址。") }
        let directory = try options.serverDirectory(for: local, tempRoot: tempRoot)
        let marker = local.appendingPathExtension("aria2-gid")
        let existing = (try? String(contentsOf: marker, encoding: .utf8)).flatMap(Self.validID)
        var gid = existing ?? String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).lowercased()
        let split = min(max(options.split, 1), 16)
        var settings = [
            "dir": directory, "out": local.lastPathComponent,
            "referer": BilibiliClient.referer, "user-agent": userAgent,
            "auto-file-renaming": "false", "allow-overwrite": "false",
            "continue": "true",
            "split": String(split), "max-connection-per-server": String(split),
            "file-allocation": options.fileAllocation.rawValue, "check-certificate": "true"
        ]
        if options.downloadLimit > 0 {
            settings["max-download-limit"] = "\(options.downloadLimit)K"
        }
        if !options.downloadProxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            settings["all-proxy"] = try options.mediaProxy.unwrap("Aria2 下载代理无效。请输入 http://主机:端口。")
        }

        do {
            var submit = true
            var attachedToExisting = false
            if existing != nil {
                do {
                    let current: Status = try await call("tellStatus", [gid, ["status"]])
                    switch current.status {
                    case "paused", "waiting", "active":
                        if current.status == "paused" {
                            try await setPaused(false, gid: gid)
                        }
                        // Rewriting URLs on an existing download can crash aria2's write cache on resume.
                        attachedToExisting = true
                        submit = false
                    case "complete":
                        submit = false
                    default:
                        await cleanup(gid, stop: false)
                        gid = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).lowercased()
                    }
                } catch RPCState.missingTask {
                    switch try await recoverMissingResult(
                        gid, at: local, sources: urls, userAgent: userAgent, configuration: validationConfiguration
                    ) {
                    case .complete(let bytes):
                        try recordCompletion(at: local, source: primary, bytes: bytes)
                        try? FileManager.default.removeItem(at: marker)
                        progress(.init(receivedBytes: bytes, totalBytes: bytes))
                        return
                    case .needsTransfer:
                        break
                    case .unverified:
                        throw RPCState.missingTask
                    }
                }
            }
            if submit {
                try await submitDownload(gid, sources: urls, settings: settings, marker: marker)
            }
            let bytes: Int64
            do {
                bytes = try await waitForTransfer(gid, at: local, sources: urls, userAgent: userAgent,
                                                  configuration: validationConfiguration, progress: progress)
            } catch let failure as DownloadFailure where attachedToExisting && failure.canRefreshSource {
                await cleanup(gid, stop: false)
                gid = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).lowercased()
                try await submitDownload(gid, sources: urls, settings: settings, marker: marker)
                bytes = try await waitForTransfer(gid, at: local, sources: urls, userAgent: userAgent,
                                                  configuration: validationConfiguration, progress: progress)
            }
            try recordCompletion(at: local, source: primary, bytes: bytes)
            await cleanup(gid, stop: false)
            try? FileManager.default.removeItem(at: marker)
        } catch {
            if Task.isCancelled, interruption?.shouldPause == true {
                let taskID = gid
                let error = await Task.detached { () -> String? in
                    do {
                        try await self.setPaused(true, gid: taskID)
                        return nil
                    } catch RPCState.missingTask {
                        return nil
                    } catch {
                        return self.connectionError(error).localizedDescription
                    }
                }.value
                interruption?.setPauseError(error)
            } else if interruption == nil {
                await cleanup(gid, stop: true)
                try? FileManager.default.removeItem(at: marker)
            }
            try Task.checkCancellation()
            throw connectionError(error)
        }
    }

    private func submitDownload(_ gid: String, sources: [URL], settings: [String: String], marker: URL) async throws {
        try Task.checkCancellation()
        let options = settings.merging(["gid": gid]) { _, new in new }
        let addresses = sources.map(\.absoluteString)
        try gid.write(to: marker, atomically: true, encoding: .utf8)
        // Let submission settle before a queued pause or cancel acts on its GID.
        let reported: String = try await Task.detached {
            try await self.call("addUri", [addresses, options])
        }.value
        guard reported.lowercased() == gid else {
            throw DownKyiError.message("Aria2 返回了不匹配的任务 ID。")
        }
    }

    private func waitForTransfer(_ gid: String, at local: URL, sources: [URL], userAgent: String,
                                 configuration: URLSessionConfiguration,
                                 progress: @escaping @Sendable (TransferMetrics) -> Void) async throws -> Int64 {
        do {
            return try await waitForFile(gid: gid, at: local, progress: progress)
        } catch RPCState.missingTask {
            guard case .complete(let bytes) = try await recoverMissingResult(
                gid, at: local, sources: sources, userAgent: userAgent, configuration: configuration
            ) else { throw RPCState.missingTask }
            progress(.init(receivedBytes: bytes, totalBytes: bytes))
            return bytes
        }
    }

    func resumeWork(in directory: URL) async throws {
        do {
            for gid in try Self.workIDs(in: directory) { try await setPaused(false, gid: gid) }
        } catch {
            throw connectionError(error)
        }
    }

    private func setPaused(_ paused: Bool, gid: String) async throws {
        let status: Status = try await call("tellStatus", [gid, ["status"]])
        let needsChange = paused ? status.status == "active" || status.status == "waiting" : status.status == "paused"
        guard needsChange else { return }
        do {
            let _: String = try await call(paused ? "forcePause" : "unpause", [gid])
        } catch {
            let updated: Status? = try? await call("tellStatus", [gid, ["status"]])
            // The engine can complete or change state between the two RPCs.
            guard let state = updated?.status,
                  state == "complete" || (paused ? state == "paused" : state == "active" || state == "waiting")
            else { throw error }
        }
    }

    func discardTransfers(_ ids: [String]) async throws {
        // Cancellation of the local transfer must not cancel the RPC that stops its engine task.
        do {
            try await Task.detached {
                for gid in ids {
                    try await self.stopTransfer(gid)
                    let _: String? = try? await self.call("removeDownloadResult", [gid])
                }
            }.value
        } catch {
            throw connectionError(error)
        }
    }

    private func stopTransfer(_ gid: String) async throws {
        do {
            let removalError: Error?
            do {
                let removed: String = try await call("forceRemove", [gid])
                guard removed.lowercased() == gid.lowercased() else {
                    throw DownKyiError.message("Aria2 返回了不匹配的任务 ID。")
                }
                removalError = nil
            } catch RPCState.missingTask {
                return
            } catch let error as URLError {
                throw error
            } catch {
                removalError = error
            }

            // An accepted removal can take effect after the RPC reply.
            for attempt in 1...4 {
                let status: Status = try await call("tellStatus", [gid, ["status"]])
                if ["complete", "error", "removed"].contains(status.status) { return }
                if let removalError { throw removalError }
                if attempt < 4 { try await Task.sleep(for: pollInterval) }
            }
            throw DownKyiError.message("Aria2 尚未停止该任务。")
        } catch RPCState.missingTask {
            return
        }
    }

    static func workIDs(in directory: URL) throws -> [String] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
        return try files.filter { $0.pathExtension == "aria2-gid" }.map { file in
            let id = try String(contentsOf: file, encoding: .utf8)
            return try validID(id).unwrap("无法读取 Aria2 任务 ID。")
        }
    }

    private static func validID(_ text: String) -> String? {
        text.count == 16 && UInt64(text, radix: 16) != nil ? text : nil
    }

    private func recordCompletion(at local: URL, source: URL, bytes: Int64) throws {
        try TransferCheckpoint(identity: TransferCheckpoint.identity(of: source), validator: nil, completed: bytes)
            .save(for: local)
    }

    func probeSize(of urls: [URL], userAgent: String, configuration: URLSessionConfiguration) async -> Int64? {
        let media = mediaSession(using: configuration)
        defer { media.invalidateAndCancel() }
        for url in urls where url.scheme == "https" || url.scheme == "http" {
            guard !Task.isCancelled else { return nil }
            var request = mediaRequest(url, userAgent: userAgent, timeout: 3)
            request.httpMethod = "HEAD"
            if let (_, response) = try? await media.data(for: request),
               let http = uncompressedMediaResponse(response), http.statusCode == 200,
               let size = contentLength(in: http) {
                return size
            }
            guard !Task.isCancelled else { return nil }
            request.httpMethod = "GET"
            request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            if let (_, response) = try? await media.bytes(for: request),
               let http = uncompressedMediaResponse(response) {
                if http.statusCode == 206, let size = TransferCheckpoint.rangeTotal(in: http, startingAt: 0, endingAt: 0) {
                    return size
                }
                if http.statusCode == 200, let size = contentLength(in: http) { return size }
            }
        }
        return nil
    }

    private func uncompressedMediaResponse(_ response: URLResponse) -> HTTPURLResponse? {
        guard let http = response as? HTTPURLResponse,
              (http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity") == "identity",
              http.mimeType != "text/html", http.mimeType != "application/json" else { return nil }
        return http
    }

    private func contentLength(in response: HTTPURLResponse) -> Int64? {
        guard let field = response.value(forHTTPHeaderField: "Content-Length"),
              let size = Int64(field), size > 0 else { return nil }
        return size
    }

    private func mediaRequest(_ url: URL, userAgent: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(BilibiliClient.referer, forHTTPHeaderField: "Referer")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private func mediaSession(using configuration: URLSessionConfiguration) -> URLSession {
        let configuration = configuration.copy() as? URLSessionConfiguration ?? .ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        if let proxy = options.mediaProxy, let address = URL(string: proxy),
           let host = address.host, let port = address.port {
            NetworkPreferences.Proxy(host: host, port: port).apply(to: configuration)
        }
        return URLSession(configuration: configuration, delegate: MediaRedirect(), delegateQueue: nil)
    }

    private func recoverMissingResult(_ gid: String, at local: URL, sources: [URL], userAgent: String,
                                      configuration: URLSessionConfiguration) async throws -> ResultRecovery {
        let bytes = TransferCheckpoint.size(of: local)
        guard bytes > 0, !FileManager.default.fileExists(atPath: local.appendingPathExtension("aria2").path) else {
            return .needsTransfer
        }
        do {
            // Motrix may keep unfinished checkpoints in SQLite instead of a control file.
            let status: CheckpointStatus = try await call("getCheckpointStatus", [gid])
            if status.exists == "true" { return .needsTransfer }
            guard status.exists == "false" else { return .unverified }
        } catch RPCState.unsupportedCheckpointStatus {
            // Standard aria2 uses the control file checked above.
        }

        let start = max(0, bytes - 16 * 1024)
        let file = try FileHandle(forReadingFrom: local)
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(start))
        guard let tail = try file.read(upToCount: Int(bytes - start)), tail.count == Int(bytes - start) else {
            return .unverified
        }
        let media = mediaSession(using: configuration)
        defer { media.invalidateAndCancel() }
        for url in sources {
            guard url.scheme == "https" || url.scheme == "http" else { continue }
            do {
                try Task.checkCancellation()
                var request = mediaRequest(url, userAgent: userAgent, timeout: 6)
                request.setValue("bytes=\(start)-\(bytes - 1)", forHTTPHeaderField: "Range")
                let (body, response) = try await media.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 206,
                      (http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity") == "identity",
                      TransferCheckpoint.rangeTotal(in: http, startingAt: start) == bytes else { continue }
                var iterator = body.makeAsyncIterator()
                var matches = true
                for expected in tail {
                    guard try await iterator.next() == expected else { matches = false; break }
                }
                if matches, try await iterator.next() == nil, TransferCheckpoint.size(of: local) == bytes {
                    try Task.checkCancellation()
                    return .complete(bytes)
                }
            } catch {
                try Task.checkCancellation()
            }
        }
        return .unverified
    }

    private func waitForFile(gid: String, at local: URL,
                             progress: @escaping @Sendable (TransferMetrics) -> Void) async throws -> Int64 {
        var failures = 0
        while true {
            try Task.checkCancellation()
            let result: Status
            do {
                result = try await call("tellStatus", [
                    gid, ["status", "totalLength", "completedLength", "downloadSpeed", "errorCode", "errorMessage"]
                ])
                failures = 0
            } catch let error as URLError where error.code != .cancelled && failures < 2 {
                failures += 1
                try await Task.sleep(for: pollInterval)
                continue
            }
            let total = result.totalLength.flatMap(Int64.init) ?? 0
            let completed = result.completedLength.flatMap(Int64.init) ?? 0
            let speed = result.downloadSpeed.flatMap(Int64.init).map { Double(max(0, $0)) }
            switch result.status {
            case "complete":
                guard total > 0, completed == total else {
                    throw DownKyiError.message("Aria2 报告文件为空或不完整。")
                }
                for _ in 0..<8 {
                    try Task.checkCancellation()
                    if let file = try? FileManager.default.attributesOfItem(atPath: local.path),
                       file[.type] as? FileAttributeType == .typeRegular,
                       (file[.size] as? NSNumber)?.int64Value == total {
                        progress(.init(receivedBytes: completed, totalBytes: total, bytesPerSecond: speed,
                                       ariaState: .active))
                        return completed
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
                throw DownKyiError.message("Aria2 已下载，但本机下载中转目录中找不到完整文件。请检查共享目录映射和写入权限。")
            case "active", "waiting", "paused":
                progress(.init(receivedBytes: max(0, completed), totalBytes: total > 0 ? total : nil,
                               bytesPerSecond: speed, ariaState: AriaTransferState(rawValue: result.status)))
            case "removed":
                throw DownKyiError.message("Aria2 任务已被移除。")
            case "error":
                let code = result.errorCode.map { "（错误码 \($0)）" } ?? ""
                throw DownloadFailure(code: result.errorCode,
                                      message: "Aria2 下载失败\(code)" + formattedDetail(result.errorMessage))
            default:
                throw DownKyiError.message("Aria2 返回了未知的任务状态。")
            }
            try await Task.sleep(for: pollInterval)
        }
    }

    private func cleanup(_ gid: String, stop: Bool) async {
        // A cancelled parent must still allow the RPC that stops its own transfer.
        await Task.detached {
            if stop { let _: String? = try? await self.call("forceRemove", [gid]) }
            let _: String? = try? await self.call("removeDownloadResult", [gid])
        }.value
    }

    private func call<Result: Decodable>(_ method: String, _ arguments: [Any]) async throws -> Result {
        let id = UUID().uuidString
        let authentication: [Any] = options.secret.isEmpty ? [] : ["token:" + options.secret]
        var request = URLRequest(url: endpoint, timeoutInterval: 6)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": id, "method": "aria2." + method, "params": authentication + arguments
        ])
        request.httpBody = body
        request.setValue(String(body.count), forHTTPHeaderField: "Content-Length")

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reply = try? JSONDecoder().decode(Reply<Result>.self, from: data)
        if let reply, reply.id == id, let error = reply.error {
            let message = error.message.lowercased()
            if let gid = arguments.first as? String, let gid = Self.validID(gid),
               message.replacingOccurrences(of: "gid#", with: "gid ").contains("gid \(gid.lowercased()) is not found") {
                throw RPCState.missingTask
            }
            if method == "getCheckpointStatus",
               error.code == -32601 || message.contains("no such method") || message.contains("method not found") {
                throw RPCState.unsupportedCheckpointStatus
            }
            if error.message.caseInsensitiveCompare("Unauthorized") == .orderedSame {
                throw DownKyiError.message("Aria2 RPC 拒绝认证。请检查 RPC 密钥。")
            }
            throw DownKyiError.message("Aria2 RPC \(method) 失败（错误码 \(error.code)）" + formattedDetail(error.message))
        }
        if status == 401 || status == 403 {
            throw DownKyiError.message("Aria2 RPC 拒绝认证（HTTP \(status)）。请检查 RPC 密钥。")
        }
        guard (200..<300).contains(status) else {
            throw DownKyiError.message("Aria2 RPC 请求失败（HTTP \(status)）。")
        }
        guard let reply, reply.id == id, let result = reply.result else {
            throw DownKyiError.message("服务器未返回有效的 Aria2 JSON-RPC 响应。")
        }
        return result
    }

    private func connectionError(_ error: Error) -> Error {
        guard let error = error as? URLError else { return error }
        switch error.code {
        case .timedOut:
            return DownKyiError.message("Aria2 RPC 请求超时。请检查服务和网络连接。")
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost, .notConnectedToInternet:
            return DownKyiError.message("无法连接 Aria2 RPC。请检查服务、地址和端口。\n\(error.localizedDescription)")
        default:
            return error
        }
    }

    private func formattedDetail(_ detail: String?) -> String {
        guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else { return "。" }
        let text = options.secret.isEmpty ? detail : detail.replacingOccurrences(of: "token:" + options.secret, with: "token:…")
        return " · " + text
    }

    private struct Reply<Value: Decodable>: Decodable {
        struct RPCError: Decodable { let code: Int; let message: String }
        let id: String?
        let result: Value?
        let error: RPCError?
    }

    private struct Version: Decodable { let version: String }
    private struct DownloadFailure: LocalizedError {
        let code: String?
        let message: String

        var errorDescription: String? { message }
        var canRefreshSource: Bool { code == "3" || code == "22" || code == "24" }
    }
    private struct CheckpointStatus: Decodable { let exists: String }
    private enum ResultRecovery {
        case needsTransfer
        case unverified
        case complete(Int64)
    }

    private enum RPCState: LocalizedError {
        case missingTask
        case unsupportedCheckpointStatus

        var errorDescription: String? {
            switch self {
            case .missingTask: return "Aria2 已找不到该下载任务，无法确认本地文件完整。"
            case .unsupportedCheckpointStatus: return "Aria2 不支持查询续传检查点。"
            }
        }
    }

    private struct Status: Decodable {
        let status: String
        let totalLength: String?
        let completedLength: String?
        let downloadSpeed: String?
        let errorCode: String?
        let errorMessage: String?
    }
}

private final class MediaRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }
}

private final class NoRPCRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
