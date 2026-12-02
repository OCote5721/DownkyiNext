import Darwin
import Foundation

struct LoginStore {
    static let cookieNames: Set<String> = ["SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "sid"]
    let file: URL

    init(file: URL = URL.applicationSupportDirectory.appendingPathComponent("DownKyi/Account/session.json")) {
        self.file = file
    }

    func restore() -> [HTTPCookie] {
        guard let data = try? Data(contentsOf: file),
              let snapshots = try? JSONDecoder().decode([Cookie].self, from: data) else { return [] }
        let cookies = snapshots.compactMap { $0.cookie() }
        return cookies.contains { $0.name == "SESSDATA" } ? cookies : []
    }

    func save(_ cookies: [HTTPCookie]) throws {
        let snapshots = cookies.compactMap(Cookie.init)
        guard snapshots.contains(where: { $0.name == "SESSDATA" }) else { return }
        let directory = file.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let temporary = directory.appendingPathComponent(".session-\(UUID().uuidString)")
        let handle = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard handle >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { try? manager.removeItem(at: temporary) }
        let writer = FileHandle(fileDescriptor: handle, closeOnDealloc: true)
        try writer.write(contentsOf: JSONEncoder().encode(snapshots))
        try writer.close()
        guard Darwin.rename(temporary.path, file.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func remove() throws {
        do { try FileManager.default.removeItem(at: file) }
        catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    private struct Cookie: Codable {
        let name: String
        let value: String
        let domain: String
        let path: String
        let expires: Date?

        init?(_ cookie: HTTPCookie) {
            guard Self.allowed(name: cookie.name, domain: cookie.domain),
                  (cookie.expiresDate ?? .distantFuture) > Date() else { return nil }
            name = cookie.name
            value = cookie.value
            domain = cookie.domain
            path = cookie.path
            expires = cookie.expiresDate
        }

        func cookie() -> HTTPCookie? {
            guard Self.allowed(name: name, domain: domain), (expires ?? .distantFuture) > Date() else { return nil }
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name, .value: value, .domain: domain, .path: path, .secure: "TRUE"
            ]
            if let expires { properties[.expires] = expires }
            return HTTPCookie(properties: properties)
        }

        private static func allowed(name: String, domain: String) -> Bool {
            LoginStore.cookieNames.contains(name) && BiliInput.isBiliHost(domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
        }
    }
}
