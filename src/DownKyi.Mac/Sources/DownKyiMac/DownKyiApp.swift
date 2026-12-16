import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

@main
struct DownKyiApp: App {
    @NSApplicationDelegateAdaptor(DownloadAppDelegate.self) private var appDelegate
    @StateObject private var model = DownloadModel(
        queueFile: Workspace.temp.appendingPathComponent("queue.json"),
        historyFile: URL.applicationSupportDirectory.appendingPathComponent("DownKyi/history.json")
    )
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

private enum MainWindow: String, Codable {
    case downloads
}

private enum MainTab: String, CaseIterable {
    case download = "下载"
    case queue = "下载队列"
    case settings = "设置"
}

private extension AppearancePreference {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

private enum AuxiliaryPage: String {
    case account = "B 站账号"
    case toolbox = "工具箱"
}

private struct MainTabShortcuts: NSViewRepresentable {
    let select: (MainTab) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(select: select) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: MainTab.allCases.map(\.rawValue), trackingMode: .momentary,
            target: context.coordinator, action: #selector(Coordinator.activate(_:)))
        control.controlSize = .large
        if #available(macOS 26, *) {
            control.segmentDistribution = .fillEqually
        }
        return control
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        guard #available(macOS 26, *) else { return nil }
        // Match the three-tab SwiftUI TabView platter in the Liquid Glass toolbar.
        return CGSize(width: 219, height: nsView.intrinsicContentSize.height)
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.select = select
    }

    final class Coordinator: NSObject {
        var select: (MainTab) -> Void

        init(select: @escaping (MainTab) -> Void) { self.select = select }

        @objc func activate(_ control: NSSegmentedControl) {
            let index = control.selectedSegment
            guard MainTab.allCases.indices.contains(index) else { return }
            select(MainTab.allCases[index])
        }
    }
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

private struct DevelopmentRibbon: View {
    var body: some View {
        let length: CGFloat = 68
        let edgeOffset: CGFloat = 24
        ZStack {
            Path { path in
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: edgeOffset, y: 0))
                path.addLine(to: CGPoint(x: length, y: length - edgeOffset))
                path.addLine(to: CGPoint(x: length, y: length))
                path.closeSubpath()
            }
            .fill(Color(red: 0.70, green: 0.09, blue: 0.14))

            Text(BuildInfo.current.channelBadge)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .rotationEffect(.degrees(45))
                .offset(x: edgeOffset / 4, y: -edgeOffset / 4)
        }
        .frame(width: length, height: length)
        .allowsHitTesting(false)
        .accessibilityLabel("开发构建")
    }
}

private struct MainView: View {
    @ObservedObject var model: DownloadModel
    @Binding var tab: MainTab
    @Binding var auxiliaryPage: AuxiliaryPage?
    @State private var loginVisible = false
    @State private var partFilter = ""
    @State private var settingsSection = SettingsView.Section.general
    @FocusState private var editingField: DownloadField?

    private enum DownloadField { case link, partFilter }

    var body: some View {
        Group {
            if let auxiliaryPage {
                auxiliaryContent(auxiliaryPage)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                primaryTabs
            }
        }
        .padding(18)
        .overlay(alignment: .topTrailing) {
            if BuildInfo.current.showsDevelopmentRibbon { DevelopmentRibbon() }
        }
        .task(id: model.preferences.clipboardAction) {
            if model.preferences.clipboardAction != .none { await model.watchClipboard() }
        }
        .toolbar {
            if auxiliaryPage != nil {
                ToolbarItem(placement: .principal) {
                    MainTabShortcuts { next in
                        tab = next
                        auxiliaryPage = nil
                    }
                    .fixedSize()
                }
            }
            ToolbarItem(placement: .automatic) {
                if model.isLoggedIn {
                    Menu {
                        Button("退出 B 站登录", role: .destructive) { model.logout() }
                            .disabled(!model.canChangeLogin)
                    } label: {
                        Label("已登录 B 站", systemImage: "person.crop.circle.badge.checkmark")
                    }
                } else {
                    Button {
                        loginVisible = true
                    } label: {
                        Label("扫码登录 B 站", systemImage: "qrcode")
                    }
                    .disabled(!model.canChangeLogin)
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
        .preferredColorScheme(model.preferences.appearance.colorScheme)
        .alert("FFmpeg 不可用", isPresented: Binding(
            get: { model.ffmpegWarning != nil },
            set: { if !$0 { model.ffmpegWarning = nil } }
        ), presenting: model.ffmpegWarning) { warning in
            Button("继续下载") { warning.proceed() }
            Button("取消", role: .cancel) {}
        } message: { warning in
            Text("\(warning.message)\n\n继续下载会保留音视频流。修复 FFmpeg 后，可在下载队列中重试混流。")
        }
        .alert("再次下载这些项目？", isPresented: Binding(
            get: { model.redownloadRequest != nil },
            set: { if !$0 { model.resolveRedownload(confirm: false) } }
        ), presenting: model.redownloadRequest) { request in
            Button("重新下载") { model.resolveRedownload(confirm: true) }
            if !request.pendingNewJobs.isEmpty {
                Button("仅下载新项目") { model.resolveRedownload(confirm: false, acceptNew: true) }
            }
            Button("取消", role: .cancel) { model.resolveRedownload(confirm: false) }
        } message: { request in
            let details = [
                request.queuedJobs.isEmpty ? nil : "\(request.queuedJobs.count) 项已在队列中（含暂停的任务）。",
                request.savedJobs.isEmpty ? nil : "\(request.savedJobs.count) 项已有成品。",
                request.sameNameJobs.isEmpty ? nil : "\(request.sameNameJobs.count) 项在下载目录中找到同名媒体文件。",
                "重新下载会创建独立任务，已有文件会保留。",
                request.missingFFmpeg.map { "\($0) 继续下载会保留音视频流，修复 FFmpeg 后，可在队列中重试混流。" }
            ]
            Text(details.compactMap { $0 }.joined(separator: "\n"))
        }
        .onChange(of: model.isSearching) { searching in
            if searching { partFilter = "" }
        }
    }

    private var primaryTabs: some View {
        TabView(selection: $tab) {
            downloadPage.tabItem { Label(MainTab.download.rawValue, systemImage: "arrow.down.circle") }.tag(MainTab.download)
            DownloadQueueView(model: model).tabItem { Label(MainTab.queue.rawValue, systemImage: "list.bullet") }
                .tag(MainTab.queue)
            SettingsView(model: model, section: $settingsSection)
                .tabItem { Label(MainTab.settings.rawValue, systemImage: "gearshape") }
                .tag(MainTab.settings)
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
                    .editableField($editingField, as: .link)
                    .onSubmit { model.search() }
                    .disabled(model.isSearching || model.isParsingStreams)
                Button("解析") { model.search() }
                    .buttonStyle(.borderedProminent)
                    .tint(model.canSearch ? .blue : .gray)
                    .disabled(!model.canSearch)
                Button("清空") {
                    model.clearLookup()
                    partFilter = ""
                    editingField = .link
                }
                .disabled(!model.canClearLookup)
            }
            .controlSize(.large)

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
                        .editableField($editingField, as: .partFilter, suggestions: true)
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
                if !model.queue.isEmpty { Button("查看下载队列") { tab = .queue } }
                Button("下载所选（\(model.selected.count)）") {
                    Task { await model.startDownload() }
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canDownload || model.isParsingStreams)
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
