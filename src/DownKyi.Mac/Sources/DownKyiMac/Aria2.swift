import Foundation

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
        let response: Version = try await call("getVersion", [])
        guard !response.version.isEmpty else { throw DownKyiError.message("Aria2 未返回版本号。") }
        return response.version
    }

    func download(_ urls: [URL], to local: URL, tempRoot: URL, userAgent: String,
                  interruption: DownloadInterruption? = nil,
                  progress: @escaping @Sendable (TransferMetrics) -> Void) async throws {
        try Task.checkCancellation()
        guard !urls.isEmpty else { throw DownKyiError.message("B 站未提供有效的媒体下载地址。") }
        let directory = try options.serverDirectory(for: local, tempRoot: tempRoot)
        let marker = local.appendingPathExtension("aria2-gid")
        let existing = (try? String(contentsOf: marker, encoding: .utf8)).flatMap(validID)
        var gid = existing ?? String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).lowercased()
        let sources = urls.map(\.absoluteString)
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
            if existing != nil {
                do {
                    let current: Status = try await call("tellStatus", [gid, ["status"]])
                    switch current.status {
                    case "paused", "waiting", "active":
                        let previous: [URI] = try await call("getUris", [gid])
                        if previous.map(\.uri) != sources {
                            let _: [Int] = try await call("changeUri", [gid, 1, previous.map(\.uri), sources])
                        }
                        if current.status == "paused" {
                            let _: String = try await call("unpause", [gid])
                        }
                        submit = false
                    case "complete":
                        submit = false
                    default:
                        await cleanup(gid, stop: false)
                        gid = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).lowercased()
                    }
                } catch RPCState.missingTask {}
            }
            if submit {
                settings["gid"] = gid
                try gid.write(to: marker, atomically: true, encoding: .utf8)
                let reported: String = try await call("addUri", [sources, settings])
                guard reported.lowercased() == gid else { throw DownKyiError.message("Aria2 返回了不匹配的任务 ID。") }
            }
            try await waitForFile(gid: gid, at: local, progress: progress)
            await cleanup(gid, stop: false)
            try? FileManager.default.removeItem(at: marker)
        } catch {
            if Task.isCancelled ? interruption?.shouldPause == true : interruption != nil {
                let taskID = gid
                await Task.detached { let _: String? = try? await self.call("forcePause", [taskID]) }.value
            } else {
                await cleanup(gid, stop: true)
                try? FileManager.default.removeItem(at: marker)
            }
            try Task.checkCancellation()
            throw error
        }
    }

    func discardWork(in directory: URL) async {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "aria2-gid" {
            if let id = (try? String(contentsOf: file, encoding: .utf8)).flatMap(validID) {
                await cleanup(id, stop: true)
            }
        }
    }

    private func validID(_ text: String) -> String? {
        text.count == 16 && UInt64(text, radix: 16) != nil ? text : nil
    }

    private func waitForFile(gid: String, at local: URL,
                             progress: @escaping @Sendable (TransferMetrics) -> Void) async throws {
        var failures = 0
        while true {
            try Task.checkCancellation()
            let result: Status
            do {
                result = try await call("tellStatus", [
                    gid, ["status", "totalLength", "completedLength", "downloadSpeed", "errorCode"]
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
                        progress(.init(receivedBytes: completed, totalBytes: total, bytesPerSecond: speed))
                        return
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
                throw DownKyiError.message("Aria2 已下载，但本机下载中转目录中找不到完整文件。请检查共享目录映射和写入权限。")
            case "active", "waiting", "paused":
                progress(.init(receivedBytes: max(0, completed), totalBytes: total > 0 ? total : nil,
                               bytesPerSecond: speed))
            case "removed":
                throw DownKyiError.message("Aria2 任务已被移除。")
            case "error":
                let code = result.errorCode.flatMap(Int.init) ?? 0
                throw DownKyiError.message("Aria2 下载失败（错误码 \(code)）。")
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
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": id, "method": "aria2." + method, "params": authentication + arguments
        ])

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reply = try? JSONDecoder().decode(Reply<Result>.self, from: data)
        if let reply, reply.id == id, let error = reply.error {
            if error.message.lowercased().contains("is not found") { throw RPCState.missingTask }
            if error.message == "Unauthorized" {
                throw DownKyiError.message("Aria2 RPC 拒绝认证。请检查 RPC 密钥。")
            }
            throw DownKyiError.message("Aria2 RPC \(method) 失败（错误码 \(error.code)）。")
        }
        guard (200..<300).contains(status) else {
            throw DownKyiError.message("Aria2 RPC 请求失败（HTTP \(status)）。")
        }
        guard let reply, reply.id == id, let result = reply.result else {
            throw DownKyiError.message("服务器未返回有效的 Aria2 JSON-RPC 响应。")
        }
        return result
    }

    private struct Reply<Value: Decodable>: Decodable {
        struct RPCError: Decodable { let code: Int; let message: String }
        let id: String?
        let result: Value?
        let error: RPCError?
    }

    private struct Version: Decodable { let version: String }
    private struct URI: Decodable { let uri: String }
    private enum RPCState: Error { case missingTask }

    private struct Status: Decodable {
        let status: String
        let totalLength: String?
        let completedLength: String?
        let downloadSpeed: String?
        let errorCode: String?
    }
}

private final class NoRPCRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
