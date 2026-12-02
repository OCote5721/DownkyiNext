import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

@main
struct DownKyiApp: App {
    @NSApplicationDelegateAdaptor(DownloadAppDelegate.self) private var appDelegate
    @StateObject private var model = DownloadModel(queueFile: Workspace.temp.appendingPathComponent("queue.json"))
    @State private var tab = MainTab.download
    @State private var auxiliaryPage: AuxiliaryPage?

    var body: some Scene {
        WindowGroup("DownKyi Next", id: "main", for: MainWindow.self) { _ in
            MainView(model: model, tab: $tab, auxiliaryPage: $auxiliaryPage)
                .frame(minWidth: 640, minHeight: 480)
                .onAppear { appDelegate.downloads = model }
        } defaultValue: {
            .downloads
        }
        .defaultSize(width: 780, height: 560)
        .commands {
            CommandGroup(replacing: .newItem) { ShowMainWindowButton() }
            CommandGroup(replacing: .appSettings) {
                ShowSettingsButton(tab: $tab, auxiliaryPage: $auxiliaryPage)
            }
        }
    }
}

private final class DownloadAppDelegate: NSObject, NSApplicationDelegate {
    weak var downloads: DownloadModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let downloads, downloads.isDownloading else { return .terminateNow }
        Task {
            await downloads.prepareToQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

private enum MainWindow: String, Codable {
    case downloads
}

private enum MainTab { case download, queue, history, settings }

private enum AuxiliaryPage: String {
    case account = "B 站账号"
    case toolbox = "工具箱"
}

private struct ShowMainWindowButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("显示主窗口") { openWindow(id: "main", value: MainWindow.downloads) }
            .keyboardShortcut("n")
    }
}

private struct ShowSettingsButton: View {
    @Environment(\.openWindow) private var openWindow
    @Binding var tab: MainTab
    @Binding var auxiliaryPage: AuxiliaryPage?

    var body: some View {
        Button("设置…") {
            tab = .settings
            auxiliaryPage = nil
            openWindow(id: "main", value: MainWindow.downloads)
        }
        .keyboardShortcut(",", modifiers: .command)
    }
}

private struct MainView: View {
    @ObservedObject var model: DownloadModel
    @Binding var tab: MainTab
    @Binding var auxiliaryPage: AuxiliaryPage?
    @State private var loginVisible = false
    @State private var partFilter = ""
    @State private var historyToRemove: SavedDownload?
    @State private var confirmClearHistory = false

    var body: some View {
        ZStack {
            primaryTabs
                .opacity(auxiliaryPage == nil ? 1 : 0)
                .disabled(auxiliaryPage != nil)
                .accessibilityHidden(auxiliaryPage != nil)
            if let auxiliaryPage { auxiliaryContent(auxiliaryPage) }
        }
        .padding(18)
        .task(id: model.preferences.listenClipboard) {
            if model.preferences.listenClipboard { await model.watchClipboard() }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                if model.isLoggedIn {
                    Menu {
                        Button("退出 B 站登录", role: .destructive) { model.logout() }
                    } label: {
                        Label("已登录 B 站", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    .disabled(model.isDownloading || model.isParsingStreams)
                } else {
                    Button {
                        loginVisible = true
                    } label: {
                        Label("扫码登录 B 站", systemImage: "qrcode")
                    }
                    .disabled(model.isDownloading || model.isParsingStreams)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { auxiliaryPage = .account } label: {
                        Label("B 站账号", systemImage: "person.crop.circle")
                    }
                    Button { auxiliaryPage = .toolbox } label: {
                        Label("工具箱", systemImage: "wrench.and.screwdriver")
                    }
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                }
                .help("更多")
            }
        }
        .sheet(isPresented: $loginVisible) { LoginView(model: model) }
        .alert("FFmpeg 不可用", isPresented: Binding(
            get: { model.ffmpegWarning != nil },
            set: { if !$0 { model.ffmpegWarning = nil } }
        ), presenting: model.ffmpegWarning) { warning in
            Button("继续下载") { warning.proceed() }
            Button("取消", role: .cancel) {}
        } message: { warning in
            Text("\(warning.message)\n\n继续下载会保留音视频流。修复 FFmpeg 后，可在下载任务中重试混流。")
        }
        .onChange(of: model.isSearching) { searching in
            if searching { partFilter = "" }
        }
    }

    private var primaryTabs: some View {
        TabView(selection: $tab) {
            downloadPage.tabItem { Label("下载", systemImage: "arrow.down.circle") }.tag(MainTab.download)
            queuePage.tabItem { Label("下载任务", systemImage: "list.bullet") }
                .badge(model.queue.filter { $0.state.isActive }.count)
                .tag(MainTab.queue)
            historyPage.tabItem { Label("下载记录", systemImage: "clock") }.tag(MainTab.history)
            SettingsView(model: model).tabItem { Label("设置", systemImage: "gearshape") }.tag(MainTab.settings)
        }
    }

    private func auxiliaryContent(_ page: AuxiliaryPage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { auxiliaryPage = nil } label: { Label("返回", systemImage: "chevron.left") }
                Text(page.rawValue).font(.headline)
                Spacer()
            }
            switch page {
            case .account:
                AccountLibraryView(model: model) { entry, download in
                    guard !model.isSearching, !model.isParsingStreams else { return }
                    model.input = entry.input
                    tab = .download
                    auxiliaryPage = nil
                    model.search(downloadAll: download)
                }
            case .toolbox:
                ToolboxView(ffmpegPath: model.preferences.ffmpegPath)
            }
        }
    }

    private var downloadPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField("B 站链接、BV 号或 av 号", text: $model.input)
                    .accessibilityLabel("B 站链接或编号")
                    .onSubmit { model.search() }
                Button("解析") { model.search() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSearch)
            }
            .controlSize(.large)
            .disabled(model.isSearching || model.isParsingStreams)

            if model.isSearching {
                ProgressView("正在解析链接…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let item = model.item {
                itemView(item)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: model.searchError == nil ? "link" : "exclamationmark.circle")
                        .font(.system(size: 32))
                    Text(model.searchError ?? "粘贴视频、番剧或课程链接开始下载")
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
                .foregroundStyle(.secondary)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            options
        }
        .padding(16)
    }

    private func itemView(_ item: MediaItem) -> some View {
        let visible = item.parts(matching: partFilter)
        let visibleIDs = Set(visible.map(\.id))
        let allVisibleSelected = visibleIDs.isSubset(of: model.selected)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if let cover = item.cover {
                    CoverView(url: cover, client: model.client, allowCopy: true)
                        .frame(width: 104, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .textSelection(.enabled)
                    let metadata = [item.category, item.published?.formatted(date: .abbreviated, time: .shortened)]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    if !metadata.isEmpty { Text(metadata).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if let uploader = item.uploader, !uploader.isEmpty {
                    HStack(spacing: 6) {
                        if let avatar = item.uploaderAvatar {
                            CoverView(url: avatar, client: model.client)
                                .frame(width: 26, height: 26)
                                .clipShape(Circle())
                                .accessibilityHidden(true)
                        }
                        if let id = item.uploaderID, id > 0,
                           let url = URL(string: "https://space.bilibili.com/\(id)") {
                            Link(uploader, destination: url).lineLimit(1)
                        } else {
                            Text(uploader).lineLimit(1)
                        }
                    }
                    .font(.callout)
                }
            }
            if let stats = item.statistics, !stats.entries.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(stats.entries, id: \.label) { entry in
                            Text("\(entry.count.formatted()) \(entry.label)")
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if let summary = item.summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                DisclosureGroup("简介") {
                    ScrollView {
                        Text(summary).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 115)
                }
            }
            HStack {
                if item.parts.count > 1 {
                    TextField("搜索分集名称", text: $partFilter)
                        .frame(maxWidth: 230)
                }
                Spacer()
                Button("解析所选分集") { model.parseSelectedStreams() }
                    .disabled(model.selected.isEmpty || model.isParsingStreams)
                Button(allVisibleSelected && !visibleIDs.isEmpty ? "取消全选" : "全选") {
                    if allVisibleSelected { model.selected.subtract(visibleIDs) }
                    else { model.selected.formUnion(visibleIDs) }
                }
                .disabled(visibleIDs.isEmpty || model.isParsingStreams)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if visible.isEmpty {
                        Text("没有匹配的分集").font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
                    }
                    ForEach(visible) { part in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Toggle(isOn: Binding {
                                    model.selected.contains(part.id)
                                } set: { isSelected in
                                    if isSelected { model.selected.insert(part.id) }
                                    else { model.selected.remove(part.id) }
                                }) {
                                    Text("P\(part.number)  \(part.title)")
                                        .lineLimit(2)
                                }
                                .toggleStyle(.checkbox)
                                Spacer(minLength: 12)
                                if let duration = part.duration, duration > 0 {
                                    Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if let streams = model.playback[part.id] {
                                playbackControls(for: part, streams: streams)
                            } else if let error = model.playbackErrors[part.id] {
                                Text(error).font(.caption).foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 7)
                        Divider()
                    }
                }
            }
            .disabled(model.isParsingStreams)
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder private func playbackControls(for part: MediaPart, streams: PlaybackOptions) -> some View {
        if streams.isProgressive {
            LabeledContent("可用画质", value: streams.quality.map(Quality.label(for:)) ?? "接口未标明")
                .font(.callout)
        } else {
            HStack {
                Picker("画质", selection: Binding(
                    get: { streams.quality },
                    set: { if let value = $0 { model.selectQuality(value, for: part.id) } }
                )) {
                    ForEach(streams.qualities, id: \.self) { Text(Quality.label(for: $0)).tag(Optional($0)) }
                }
                if streams.audioQualities.isEmpty {
                    Text("无独立音轨").foregroundStyle(.secondary)
                } else {
                    Picker("音质", selection: Binding(
                        get: { streams.audio }, set: { model.selectAudio($0, for: part.id) }
                    )) {
                        ForEach(streams.audioQualities) { Text($0.label).tag(Optional($0)) }
                    }
                }
                Picker("编码", selection: Binding(
                    get: { streams.codec }, set: { model.selectCodec($0, for: part.id) }
                )) {
                    ForEach(streams.codecs.indices, id: \.self) { index in
                        let id = streams.codecs[index]
                        Text(id.flatMap(VideoCodec.init(rawValue:))?.label ?? "源编码").tag(id)
                    }
                }
                Spacer(minLength: 0)
            }
            .controlSize(.small)
            .padding(.leading, 20)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Button("下载目录…") { model.chooseFolder() }
                Text(model.folder.path)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.folder.path)
                Spacer()
            }

            HStack {
                Picker("默认画质", selection: $model.preferences.quality) {
                    ForEach(Quality.allCases) { Text($0.label).tag($0) }
                }.fixedSize()
                Picker("优先编码", selection: $model.preferences.codec) {
                    ForEach(VideoCodec.allCases) { Text($0.label).tag($0) }
                }.fixedSize()
                Picker("默认音质", selection: $model.preferences.audioQuality) {
                    ForEach(AudioQuality.allCases) { Text($0.label).tag($0) }
                }
                .fixedSize()
                .disabled(model.preferences.content == .videoOnly || model.preferences.content == .attachmentsOnly)
                Spacer()
            }

            HStack {
                if !model.status.isEmpty {
                    Text(model.status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if !model.queue.isEmpty { Button("查看下载任务") { tab = .queue } }
                Button("下载所选（\(model.selected.count)）") { model.startDownload() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canDownload || model.isParsingStreams)
            }
        }
    }

    private var queuePage: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = model.queuePersistenceError {
                Text(error).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if model.queue.isEmpty {
                Text("加入下载的分集会显示在这里")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Button("暂停全部") { model.pauseAll() }
                        .disabled(!model.queue.contains { $0.state == .running || $0.state == .waiting })
                    Button("继续全部") { model.resumeAll() }
                        .disabled(!model.queue.contains { $0.state == .paused })
                    Button("取消全部", role: .destructive) { model.cancelAll() }
                        .disabled(!model.queue.contains { $0.state.isActive })
                    Spacer()
                    Button("清除已结束任务") { model.clearFinishedJobs() }
                        .disabled(model.queue.allSatisfy {
                            $0.state.isActive || $0.retryDirectory != nil || $0.canRetryAttachments || $0.canRetryTransfer
                        })
                }
                List(model.queue) { job in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(job.title).font(.headline).lineLimit(2)
                                if let details = job.mediaDetails {
                                    Text(details).font(.callout).foregroundStyle(.secondary)
                                }
                                Text(job.status).font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if job.state == .waiting || job.state == .running {
                                Button("暂停") { model.pause(job.id) }
                            }
                            if job.state == .paused {
                                Button("继续") { model.resume(job.id) }
                            }
                            if job.state.isActive && job.state != .cancelling {
                                Button("取消", role: .cancel) { model.cancel(job.id) }
                            }
                        }
                        if job.state == .running {
                            if let fraction = job.fraction { ProgressView(value: fraction) }
                            else { ProgressView().progressViewStyle(.linear) }
                        }
                        if let metrics = job.metrics {
                            HStack {
                                Text(metrics.sizeLabel)
                                Spacer()
                                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                                    Text(metrics.speedLabel(at: context.date))
                                }
                            }
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                        if !job.errors.isEmpty {
                            DisclosureGroup("失败详情") {
                                Text(job.errors.joined(separator: "\n")).textSelection(.enabled)
                            }
                        }
                        if let directory = job.retryDirectory, job.state == .failed {
                            HStack {
                                Button("重试混流") { model.retryMix(job.id) }
                                Button("查看中间文件") { NSWorkspace.shared.open(directory) }
                            }
                        }
                        if job.canRetryAttachments && job.state == .failed {
                            Button("重试附件") { model.retryAttachments(job.id) }
                        }
                        if job.canRetryTransfer && job.state == .failed {
                            HStack {
                                Button("继续下载") { model.retryTransfer(job.id) }
                                Button("放弃续传", role: .destructive) { model.cancel(job.id) }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }

    @ViewBuilder private var historyPage: some View {
        if model.history.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "clock").font(.system(size: 32))
                Text("已保存的视频会显示在这里")
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Picker("排序", selection: $model.preferences.historySort) {
                        ForEach(HistorySort.allCases) { Text($0.label).tag($0) }
                    }
                    .fixedSize()
                    Spacer()
                    Button("清空记录…") { confirmClearHistory = true }
                }
                List(model.sortedHistory) { file in
                    HistoryRow(file: file) { historyToRemove = file }
                }
            }
            .alert("清空下载记录？", isPresented: $confirmClearHistory) {
                Button("取消", role: .cancel) {}
                Button("清空记录", role: .destructive) { model.clearHistory() }
            } message: {
                Text("已保存的文件会保留在原目录。")
            }
            .alert("移除下载记录？", isPresented: Binding(
                get: { historyToRemove != nil },
                set: { if !$0 { historyToRemove = nil } }
            ), presenting: historyToRemove) { entry in
                Button("取消", role: .cancel) {}
                Button("移除记录", role: .destructive) { model.removeHistory(entry) }
            } message: { entry in
                Text(entry.url.lastPathComponent)
            }
        }
    }
}

private struct HistoryRow: View {
    let file: SavedDownload
    let remove: () -> Void
    @State private var metadata: FileMetadata?

    private struct FileMetadata: Sendable {
        let exists: Bool
        let size: Int?
    }

    private static let fileLookups: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    private var details: String {
        let date = file.date.formatted(date: .abbreviated, time: .shortened)
        guard let metadata else { return date }
        guard metadata.exists else { return date + " · 文件已移动或删除" }
        guard let size = metadata.size else { return date }
        return date + " · " + ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(file.url.lastPathComponent).lineLimit(2)
                Text(details).foregroundStyle(.secondary)
            }
            Spacer()
            Button("打开文件") { NSWorkspace.shared.open(file.url) }
                .disabled(metadata?.exists != true)
            Menu("更多") {
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([file.url])
                }.disabled(metadata?.exists != true)
                Button("移除记录…", role: .destructive, action: remove)
            }
            .fixedSize()
        }
        .padding(.vertical, 4)
        .task(id: file.date) {
            guard !Task.isCancelled else { return }
            metadata = nil
            let result = await Self.readMetadata(file.url)
            if !Task.isCancelled { metadata = result }
        }
    }

    private static func readMetadata(_ url: URL) async -> FileMetadata {
        await withCheckedContinuation { continuation in
            fileLookups.addOperation {
                let metadata: FileMetadata
                do {
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    metadata = FileMetadata(exists: true, size: size)
                } catch {
                    metadata = FileMetadata(exists: FileManager.default.fileExists(atPath: url.path), size: nil)
                }
                continuation.resume(returning: metadata)
            }
        }
    }
}

private struct CoverView: View {
    let url: URL
    let client: BilibiliClient
    var allowCopy = false
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                    .overlay(Image(systemName: "film").foregroundStyle(.secondary))
            }
        }
        .task(id: url) {
            image = nil
            guard let data = try? await client.cover(url), !Task.isCancelled else { return }
            image = NSImage(data: data)
        }
        .contextMenu {
            if allowCopy {
                Button("复制封面链接") {
                    let clipboard = NSPasteboard.general
                    clipboard.clearContents()
                    clipboard.setString(url.absoluteString, forType: .string)
                }
                Button("复制封面图片") {
                    guard let image else { return }
                    let clipboard = NSPasteboard.general
                    clipboard.clearContents()
                    clipboard.writeObjects([image])
                }
                .disabled(image == nil)
            }
        }
    }
}

private struct LoginView: View {
    @ObservedObject var model: DownloadModel
    @Environment(\.dismiss) private var dismiss
    @State private var image: NSImage?
    @State private var message = ""
    @State private var refresh = UUID()
    @State private var canRefresh = false

    var body: some View {
        VStack(spacing: 14) {
            Text("扫码登录 B 站").font(.title2.bold())
            if let image {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 182, height: 182)
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("B 站登录二维码")
            } else if !canRefresh {
                ProgressView()
            }
            Text(message)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            HStack {
                Button("关闭", role: .cancel) { dismiss() }
                if canRefresh {
                    Button("刷新二维码") { refresh = UUID() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(24)
        .frame(width: 360)
        .task(id: refresh) { await poll() }
    }

    private func poll() async {
        image = nil
        canRefresh = false
        message = "正在获取二维码…"
        do {
            let qr = try await model.client.loginQR()
            try Task.checkCancellation()
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(qr.url.utf8)
            filter.correctionLevel = "M"
            guard let output = filter.outputImage,
                  let generated = CIContext().createCGImage(output, from: output.extent) else {
                throw DownKyiError.message("无法生成登录二维码。")
            }
            image = NSImage(cgImage: generated, size: NSSize(width: output.extent.width, height: output.extent.height))
            message = "打开哔哩哔哩 App 扫码"
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(2))
                let result = try await model.client.pollLogin(qr.qrcodeKey)
                try Task.checkCancellation()
                switch result.code {
                case 0:
                    model.syncLogin()
                    if !model.isLoggedIn {
                        throw DownKyiError.message("B 站已确认扫码，但没有返回登录会话。请刷新二维码后重试。")
                    }
                    dismiss()
                    return
                case 86101: message = "打开哔哩哔哩 App 扫码"
                case 86090: message = "已扫码，请在手机上确认"
                case 86038: throw DownKyiError.message("二维码已过期。")
                default: throw DownKyiError.message(result.message ?? "扫码登录失败（\(result.code)）。")
                }
            }
        } catch {
            if Task.isCancelled { return }
            model.syncLogin()
            image = nil
            message = error.localizedDescription
            canRefresh = true
        }
    }
}
