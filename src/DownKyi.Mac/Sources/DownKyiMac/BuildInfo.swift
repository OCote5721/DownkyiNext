import Foundation

struct BuildInfo {
    enum Channel: String {
        case dev, beta, stable
    }

    static let current = Self(Bundle.main.infoDictionary ?? [:])

    let version: String
    let build: String?
    let channel: Channel
    let betaNumber: Int?

    init(_ metadata: [String: Any]) {
        let version = metadata["CFBundleShortVersionString"] as? String
        self.version = version ?? "开发版本"
        build = metadata["CFBundleVersion"] as? String
        channel = (metadata["DownKyiBuildChannel"] as? String).flatMap(Channel.init(rawValue:))
            ?? (version == nil ? .dev : .stable)
        betaNumber = (metadata["DownKyiBetaNumber"] as? Int).flatMap { $0 > 0 ? $0 : nil }
    }

    var channelBadge: String {
        switch channel {
        case .dev: return "DEV"
        case .beta: return betaNumber.map { "BETA \($0)" } ?? "BETA"
        case .stable: return "RELEASE"
        }
    }

    var buildLabel: String? {
        build.map { "Build \($0)" }
    }

    var showsDevelopmentRibbon: Bool { channel == .dev }
}
