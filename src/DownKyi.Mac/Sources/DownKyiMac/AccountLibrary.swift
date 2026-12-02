import Foundation
import SwiftUI

enum LibrarySection: String, CaseIterable, Identifiable {
    case favorites = "收藏夹", follows = "追番 / 追剧", later = "稍后再看", history = "观看历史", space = "UP 主投稿"
    var id: Self { self }
}

struct LibraryEntry: Identifiable {
    let title: String
    let input: String
    var id: String { input }
}

struct LibraryFolder: Decodable, Identifiable {
    let id: Int64
    let title: String
}

enum LibraryPageToken: Equatable {
    case page(Int)
    case cursor(Int64, Int64, String)
}

struct LibraryPage {
    let entries: [LibraryEntry]
    var next: LibraryPageToken?
}

extension BilibiliClient {
    func favoriteFolders() async throws -> [LibraryFolder] {
        let mid = try await accountID()
        var result: [LibraryFolder] = []
        var seen = Set<Int64>()
        for kind in ["created", "collected"] {
            for page in 1... {
                try Task.checkCancellation()
                let response: FolderList = try await value("/x/v3/fav/folder/\(kind)/list",
                    ["up_mid": String(mid), "pn": String(page), "ps": "20"])
                let items = response.list ?? []
                let fresh = items.filter { seen.insert($0.id).inserted }
                result += fresh
                if fresh.isEmpty || items.count < 20 || response.hasMore == false { break }
            }
        }
        return result
    }

    func library(_ section: LibrarySection, id: Int64? = nil, followType: Int = 1,
                 token: LibraryPageToken? = nil) async throws -> LibraryPage {
        let page: Int
        if case .page(let number) = token { page = number } else { page = 1 }
        let paging = ["pn": String(page), "ps": "20"]
        switch section {
        case .favorites:
            let folder = try id.unwrap("请选择收藏夹。")
            let response: Favorites = try await value("/x/v3/fav/resource/list",
                paging.merging(["media_id": String(folder), "platform": "web"]) { current, _ in current })
            return LibraryPage(entries: (response.medias ?? []).compactMap(\.entry), next: response.hasMore == true ? .page(page + 1) : nil)
        case .follows:
            let mid = try await accountID()
            let response: FollowList = try await value("/x/space/bangumi/follow/list",
                paging.merging(["vmid": String(mid), "type": String(followType)]) { current, _ in current })
            return LibraryPage(entries: (response.list ?? []).compactMap(\.entry),
                               next: page * 20 < (response.total ?? 0) ? .page(page + 1) : nil)
        case .later:
            let response: LaterList = try await value("/x/v2/history/toview")
            return LibraryPage(entries: (response.list ?? []).compactMap(\.entry))
        case .history:
            var query = ["ps": "20"]
            if case let .cursor(max, time, business) = token {
                query["max"] = String(max)
                query["view_at"] = String(time)
                query["business"] = business
            }
            let response: HistoryPage = try await value("/x/web-interface/history/cursor", query)
            let rows = response.list ?? []
            let next = response.cursor.map { LibraryPageToken.cursor($0.max, $0.viewAt, $0.business ?? "") }
            return LibraryPage(entries: rows.compactMap(\.entry), next: !rows.isEmpty && next != token ? next : nil)
        case .space:
            let mid = try id.unwrap("请输入 UP 主 UID。")
            let response: Space = try await value("/x/space/wbi/arc/search",
                paging.merging(["mid": String(mid), "order": "pubdate"]) { current, _ in current }, signed: true)
            return LibraryPage(entries: (response.list?.vlist ?? []).compactMap(\.entry),
                               next: page * 20 < (response.page?.count ?? 0) ? .page(page + 1) : nil)
        }
    }

    private func accountID() async throws -> Int64 {
        let profile: Profile = try await value("/x/web-interface/nav")
        guard profile.isLogin != false, let mid = profile.mid, mid > 0 else {
            throw DownKyiError.message("登录已失效，请退出并重新扫码。")
        }
        return mid
    }
}

private struct Profile: Decodable { let mid: Int64?; let isLogin: Bool? }
private struct FolderList: Decodable { let list: [LibraryFolder]?; let hasMore: Bool? }
private struct Favorites: Decodable { let medias: [LibraryVideo]?; let hasMore: Bool? }
private struct LaterList: Decodable { let list: [LibraryVideo]? }
private struct FollowList: Decodable { let list: [LibraryVideo]?; let total: Int? }
private struct Space: Decodable {
    struct Videos: Decodable { let vlist: [LibraryVideo]? }
    struct Page: Decodable { let count: Int? }
    let list: Videos?
    let page: Page?
}

private struct LibraryVideo: Decodable {
    let title: String
    let bvid: String?
    let bvId: String?
    let aid: Int64?
    let id: Int64?
    let type: Int?
    let seasonId: Int64?
    let link: String?

    var entry: LibraryEntry? {
        if let seasonId, seasonId > 0 { return .init(title: title, input: "ss\(seasonId)") }
        if let bvid = bvid ?? bvId, !bvid.isEmpty { return .init(title: title, input: bvid) }
        if let link, (try? BiliInput.parse(link)) != nil { return .init(title: title, input: link) }
        if let aid = aid ?? (type == 2 ? id : nil), aid > 0 { return .init(title: title, input: "av\(aid)") }
        return nil
    }
}

private struct HistoryPage: Decodable {
    struct Cursor: Decodable { let max: Int64; let viewAt: Int64; let business: String? }
    struct Row: Decodable {
        struct Playback: Decodable { let bvid: String?; let epid: Int64?; let oid: Int64?; let business: String? }
        let title: String
        let uri: String?
        let history: Playback?

        var entry: LibraryEntry? {
            if let uri, (try? BiliInput.parse(uri)) != nil { return .init(title: title, input: uri) }
            if let episode = history?.epid, episode > 0 { return .init(title: title, input: "ep\(episode)") }
            if let bvid = history?.bvid, !bvid.isEmpty { return .init(title: title, input: bvid) }
            if history?.business == "archive", let oid = history?.oid, oid > 0 {
                return .init(title: title, input: "av\(oid)")
            }
            return nil
        }
    }
    let list: [Row]?
    let cursor: Cursor?
}

struct AccountLibraryView: View {
    @ObservedObject var model: DownloadModel
    var open: (LibraryEntry, Bool) -> Void
    @State private var section = LibrarySection.favorites
    @State private var folders: [LibraryFolder] = []
    @State private var folder: Int64?
    @State private var uid = ""
    @State private var followType = 1
    @State private var entries: [LibraryEntry] = []
    @State private var next: LibraryPageToken?
    @State private var busy = false
    @State private var error = ""
    @State private var request: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("列表", selection: $section) {
                    ForEach(LibrarySection.allCases) { Text($0.rawValue).tag($0) }
                }
                if section == .favorites && !folders.isEmpty {
                    Picker("收藏夹", selection: Binding(get: { folder }, set: { folder = $0; reload() })) {
                        ForEach(folders) { Text($0.title).tag(Optional($0.id)) }
                    }
                }
                if section == .follows {
                    Picker("类型", selection: $followType) {
                        Text("追番").tag(1)
                        Text("追剧").tag(2)
                    }.onChange(of: followType) { _ in reload() }
                }
                if section == .space {
                    TextField("UP 主 UID", text: $uid).onSubmit { reload() }
                }
                Spacer()
                Button("刷新") { reload() }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.secondary).textSelection(.enabled) }
            List(entries) { entry in
                HStack {
                    Text(entry.title).lineLimit(2)
                    Spacer()
                    Button("详情") { open(entry, false) }
                    Button("下载") { open(entry, true) }
                }
            }
            if busy { ProgressView().controlSize(.small) }
            if next != nil { Button("加载更多") { reload(more: true) }.disabled(busy) }
        }
        .padding(12)
        .onChange(of: section) { _ in reload() }
        .onChange(of: model.isLoggedIn) { _ in folders = []; folder = nil; reload() }
        .onAppear { if entries.isEmpty { reload() } }
        .onDisappear { request?.cancel(); busy = false }
    }

    private func reload(more: Bool = false) {
        request?.cancel()
        if !more { entries = []; next = nil }
        error = ""
        if section != .space && !model.isLoggedIn {
            busy = false
            error = "请先扫码登录 B 站。"
            return
        }
        let scope = section
        let token = more ? next : nil
        let type = followType
        busy = true
        request = Task {
            defer { if !Task.isCancelled { busy = false } }
            do {
                if scope == .favorites && folders.isEmpty {
                    let loaded = try await model.client.favoriteFolders()
                    try Task.checkCancellation()
                    folders = loaded
                    guard let first = loaded.first else { return }
                    folder = first.id
                }
                let id = scope == .favorites ? folder : Int64(uid.trimmingCharacters(in: .whitespacesAndNewlines))
                let page = try await model.client.library(scope, id: id, followType: type, token: token)
                try Task.checkCancellation()
                var seen = Set(entries.map(\.id))
                entries += page.entries.filter { seen.insert($0.id).inserted }
                next = page.next
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
