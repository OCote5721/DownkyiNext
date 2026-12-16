import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: DownloadModel
    @Environment(\.colorScheme) private var colorScheme
    @Binding var section: Section
    @State private var rpcStatus: RPCStatus?
    @State private var testingRPC = false
    @State private var ffmpegTest: (message: String, succeeded: Bool)?
    @State private var testingFFmpeg = false
    @State private var stagingDirectoryDraft: String?
    @State private var stagingDirectoryError: String?
    @State private var downloadDirectoryError: String?
    @FocusState private var editingField: SettingsField?

    private enum SettingsField: Hashable {
        case userAgent, proxyHost, sharedDirectory, aria2Proxy, ffmpegPath, downloadFolder, stagingDirectory, namePattern
        case proxyPort, rpcAddress, rpcSecret, downloadLimit, danmakuWidth, danmakuHeight, danmakuFont
    }

    private enum RPCStatus {
        case testing
        case connected(String)
        case failed(String)

        var presentation: (message: String, icon: String, color: Color) {
            switch self {
            case .testing: ("正在连接 Aria2…", "clock", .secondary)
            case .connected(let version): ("已连接 Aria2 \(version)", "checkmark.circle.fill", .green)
            case .failed(let error): ("连接失败：\(error)", "xmark.circle.fill", .red)
            }
        }
    }

    enum Section: String, CaseIterable, Identifiable {
        case general = "常规", network = "网络", video = "视频", danmaku = "弹幕", about = "关于"
        var id: Self { self }
    }

    var body: some View {
        VStack(spacing: 12) {
            Picker("设置分类", selection: $section) {
                ForEach(Section.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 450)

            Form {
                switch section {
                case .general: general
                case .network: network
                case .video: video
                case .danmaku: danmaku
                case .about: about
                }
            }
            .formStyle(.grouped)
            .disabled(model.isDownloading || model.isSearching || model.isParsingStreams)
            .onChange(of: model.preferences.aria2) { _ in rpcStatus = nil }
            .onChange(of: model.preferences.ffmpegPath) { _ in ffmpegTest = nil }
            .onChange(of: model.stagingDirectory) { _ in stagingDirectoryError = nil }
            .onChange(of: model.downloadFolderPath) { _ in downloadDirectoryError = nil }
            .onChange(of: editingField) { field in
                if field != .stagingDirectory { commitStagingDirectory() }
            }
        }
        .padding(.top, 12)
    }

    private var general: some View {
        Group {
            SwiftUI.Section("保存位置与格式") {
                placeholderField("下载目录", text: $model.downloadFolderPath,
                                 prompt: Text(model.defaultDownloadFolder.path), field: .downloadFolder)
                HStack {
                    Button("选择下载目录…") { model.chooseFolder() }
                    Button("在 Finder 中打开") {
                        downloadDirectoryError = openInFinder(model.resolvedDownloadFolder)
                    }
                }
                if let downloadDirectoryError {
                    Text(downloadDirectoryError).foregroundStyle(.red).textSelection(.enabled)
                }
                Toggle("直接使用下载目录", isOn: $model.preferences.keepDownloadFolder)
                Picker("封装格式", selection: $model.preferences.videoContainer) {
                    ForEach(VideoContainer.allCases) { Text($0.rawValue.uppercased()).tag($0) }
                }
            }
            SwiftUI.Section("剪贴板与解析") {
                Picker("复制 B 站链接时", selection: $model.preferences.clipboardAction) {
                    ForEach(ClipboardLinkAction.allCases) { Text($0.label).tag($0) }
                }
                Toggle("获取视频详情后自动解析播放流", isOn: $model.preferences.autoParseStreams)
                Picker("默认解析范围", selection: $model.preferences.parseScope) {
                    ForEach(ParseScope.allCases) { Text($0.label).tag($0) }
                }
                Toggle("解析完成后自动下载", isOn: $model.preferences.autoDownload)
            }
            SwiftUI.Section("下载完成") {
                Picker("全部保存成功后", selection: $model.preferences.afterDownload) {
                    ForEach(AfterDownload.allCases) { Text($0.label).tag($0) }
                }
            }
            SwiftUI.Section("外观") {
                Picker("主题", selection: $model.preferences.appearance) {
                    ForEach(AppearancePreference.allCases) { Text($0.label).tag($0) }
                }
            }
        }
    }

    private var network: some View {
        let aria2 = model.preferences.aria2
        let stagingPath = model.stagingDirectory.path
        return Group {
            SwiftUI.Section("请求") {
                placeholderField("User-Agent", text: $model.preferences.network.userAgent,
                                 prompt: Text(BilibiliClient.userAgent), field: .userAgent)
            }
            SwiftUI.Section("HTTP 代理") {
                Toggle("对 B 站接口和内建下载器使用代理", isOn: $model.preferences.network.usesProxy)
                if model.preferences.network.usesProxy {
                    placeholderField("代理地址", text: $model.preferences.network.proxyHost,
                                     prompt: Text("127.0.0.1"), field: .proxyHost)
                    editable(TextField("代理端口", value: $model.preferences.network.proxyPort,
                                       format: .number.grouping(.never)), field: .proxyPort)
                    if model.preferences.network.proxy == nil {
                        Text("请输入主机名或 IP 地址，以及 1 到 65535 之间的端口。")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            SwiftUI.Section("下载器") {
                Stepper(value: $model.preferences.concurrentDownloads, in: 1...6) {
                    LabeledContent("同时下载任务数", value: String(model.preferences.concurrentDownloads))
                }
                Picker("音视频下载器", selection: $model.preferences.aria2.enabled) {
                    Text("内建下载器").tag(false)
                    Text("外部 Aria2").tag(true)
                }
                placeholderField("本机中转目录", text: stagingDirectoryInput,
                                 prompt: Text(model.defaultStagingDirectory.path), field: .stagingDirectory)
                    .onSubmit {
                        if commitStagingDirectory() { editingField = nil }
                    }
                HStack {
                    Button("更改中转目录…") {
                        stagingDirectoryDraft = nil
                        stagingDirectoryError = nil
                        model.chooseStagingDirectory()
                    }
                    Button("在 Finder 中打开") { openStagingDirectory() }
                    Button("恢复默认") {
                        stagingDirectoryDraft = nil
                        stagingDirectoryError = nil
                        model.preferences.stagingDirectory = nil
                    }
                    .disabled(model.preferences.stagingDirectory == nil && stagingDirectoryDraft == nil)
                }
                if let stagingDirectoryError {
                    Text(stagingDirectoryError).foregroundStyle(.red).textSelection(.enabled)
                }
                if aria2.enabled {
                    editable(TextField("RPC 地址", text: $model.preferences.aria2.address), field: .rpcAddress)
                    editable(TextField("RPC 密钥", text: $model.preferences.aria2.secret), field: .rpcSecret)
                    if !aria2.isLoopback || !aria2.sharedDirectory.isEmpty {
                        placeholderField("Aria2 端共享目录", text: $model.preferences.aria2.sharedDirectory,
                                         prompt: Text(aria2.isLoopback ? stagingPath : "服务器上的共享目录绝对路径"),
                                         field: .sharedDirectory)
                            .help("填写 Aria2 所在设备上与本机中转目录对应的共享路径")
                    }
                    LabeledContent("单文件分片数") {
                        HStack(spacing: 8) {
                            Text(aria2.split.formatted())
                                .monospacedDigit()
                                .foregroundStyle(Color.primary)
                            Stepper("单文件分片数", value: $model.preferences.aria2.split, in: 1...16)
                                .labelsHidden()
                        }
                    }
                    editable(TextField("单文件限速（KiB/s，0 为不限）",
                                       value: $model.preferences.aria2.downloadLimit,
                                       format: .number.grouping(.never)), field: .downloadLimit)
                    Picker("文件预分配", selection: $model.preferences.aria2.fileAllocation) {
                        ForEach(Aria2Allocation.allCases) { Text($0.label).tag($0) }
                    }
                    placeholderField("Aria2 下载代理", text: $model.preferences.aria2.downloadProxy,
                                     prompt: Text("http://主机:端口"), field: .aria2Proxy)
                    Button("测试 RPC 连接") { testRPC() }
                        .disabled(testingRPC)
                    if let rpcStatus {
                        let presentation = rpcStatus.presentation
                        Label(presentation.message, systemImage: presentation.icon)
                            .foregroundStyle(presentation.color)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var stagingDirectoryInput: Binding<String> {
        Binding(get: { stagingDirectoryDraft ?? model.preferences.stagingDirectory?.path ?? "" }, set: {
            stagingDirectoryDraft = $0
            stagingDirectoryError = nil
        })
    }

    @discardableResult
    private func commitStagingDirectory() -> Bool {
        guard let draft = stagingDirectoryDraft else { return true }
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            model.preferences.stagingDirectory = nil
        } else {
            let path = (value as NSString).expandingTildeInPath
            guard path.hasPrefix("/") else {
                stagingDirectoryError = "请输入中转目录的绝对路径。"
                return false
            }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue {
                stagingDirectoryError = "这个路径指向文件。请选择一个目录。"
                return false
            }
            model.preferences.stagingDirectory = URL(fileURLWithPath: path, isDirectory: true)
        }
        stagingDirectoryDraft = nil
        stagingDirectoryError = nil
        return true
    }

    private func openStagingDirectory() {
        guard commitStagingDirectory() else { return }
        stagingDirectoryError = openInFinder(model.stagingDirectory)
    }

    private func openInFinder(_ directory: URL?) -> String? {
        guard let directory else { return "请输入有效的目录路径。" }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return NSWorkspace.shared.open(directory) ? nil : "无法在 Finder 中打开目录。"
        } catch {
            return "无法打开目录：\(error.localizedDescription)"
        }
    }

    private func placeholderField(_ title: LocalizedStringKey, text: Binding<String>, prompt: Text,
                                  field: SettingsField) -> some View {
        let value = text.wrappedValue
        let showPrompt = value.isEmpty || (field == .userAgent && value.allSatisfy(\.isWhitespace))
        return LabeledContent(title) {
            editable(TextField(title, text: text), field: field)
                .labelsHidden()
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, minHeight: field == .userAgent ? 34 : nil, alignment: .trailing)
                .overlay(alignment: .trailing) {
                    if showPrompt {
                        prompt.lineLimit(field == .userAgent ? 2 : 1)
                            .multilineTextAlignment(.trailing)
                            .truncationMode(.middle)
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
    }

    private func editable<Field: View>(_ fieldView: Field, field: SettingsField) -> some View {
        fieldView.editableField($editingField, as: field)
    }

    private func testRPC() {
        let settings = model.preferences.aria2
        testingRPC = true
        rpcStatus = .testing
        Task {
            defer { testingRPC = false }
            do {
                let client = try Aria2Client(settings)
                let version = try await client.version()
                rpcStatus = model.preferences.aria2 == settings ? .connected(version) : nil
            } catch {
                rpcStatus = model.preferences.aria2 == settings ? .failed(error.localizedDescription) : nil
            }
        }
    }

    private var video: some View {
        let ffmpegPath = model.preferences.ffmpegPath
        let ffmpeg = Workspace.ffmpeg(path: ffmpegPath)
        return Group {
            SwiftUI.Section("FFmpeg") {
                placeholderField("FFmpeg 路径", text: $model.preferences.ffmpegPath,
                                 prompt: Text(ffmpeg?.path ?? "留空时自动检测"), field: .ffmpegPath)
                HStack {
                    Button("选择可执行文件…") { chooseFFmpeg() }
                    Button("恢复自动检测") { model.preferences.ffmpegPath = "" }
                        .disabled(ffmpegPath.isEmpty)
                    if let ffmpeg {
                        Button("测试 FFmpeg") { testFFmpeg(ffmpeg, path: ffmpegPath) }
                            .disabled(testingFFmpeg)
                    }
                }
                if testingFFmpeg {
                    Text("正在检查 FFmpeg…").foregroundStyle(.secondary)
                } else if let ffmpegTest {
                    Label(ffmpegTest.message, systemImage: ffmpegTest.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(ffmpegTest.succeeded ? Color.green : Color.red)
                        .textSelection(.enabled)
                }
                if ffmpeg == nil {
                    Text(Workspace.ffmpegUnavailableMessage(for: ffmpegPath))
                        .foregroundStyle(.secondary)
                }
            }
            SwiftUI.Section("画质与下载内容") {
                Picker("画质", selection: $model.preferences.quality) {
                    ForEach(Quality.allCases) { Text($0.label).tag($0) }
                }
                Picker("优先编码", selection: $model.preferences.codec) {
                    ForEach(VideoCodec.allCases) { Text($0.label).tag($0) }
                }
                Picker("音质", selection: $model.preferences.audioQuality) {
                    ForEach(AudioQuality.allCases) { Text($0.label).tag($0) }
                }
                .disabled(model.preferences.content == .videoOnly || model.preferences.content == .attachmentsOnly)
                Button("恢复原版画质、编码和音质") { model.preferences.resetQuality() }
                Picker("音视频", selection: $model.preferences.content) {
                    ForEach(MediaContent.allCases) { Text($0.label).tag($0) }
                }
                Toggle("保存封面", isOn: $model.preferences.saveCover)
            }
            SwiftUI.Section("字幕与弹幕") {
                Picker("字幕", selection: $model.preferences.subtitleFormat) {
                    ForEach(TextExportFormat.allCases) { Text($0.label).tag($0) }
                }
                Picker("弹幕", selection: $model.preferences.danmakuFormat) {
                    ForEach(TextExportFormat.allCases) { Text($0.label).tag($0) }
                }
                if model.preferences.includesVideo && model.preferences.videoContainer == .mkv {
                    Toggle("将字幕封装进 MKV", isOn: $model.preferences.embedSubtitles)
                        .toggleStyle(.checkbox)
                        .disabled(model.preferences.subtitleFormat == .none)
                    Toggle("将弹幕封装进 MKV", isOn: $model.preferences.embedDanmaku)
                        .toggleStyle(.checkbox)
                        .disabled(model.preferences.danmakuFormat == .none)
                } else if model.preferences.hasTextTracks && model.preferences.videoContainer == .mp4 {
                    Text("MP4 下载任务将字幕和弹幕保存为独立文件。")
                        .foregroundStyle(.secondary)
                }
                if model.preferences.danmakuFormat == .srt {
                    Text("SRT 弹幕仅保留文字和时间。")
                        .foregroundStyle(.secondary)
                }
            }
            SwiftUI.Section("文件命名") {
                editable(TextField("命名模板", text: $model.preferences.namePattern), field: .namePattern)
                Text("{id} 视频编号 · {title} 主标题 · {part} 分集标题 · {number} 序号 · {partSuffix} 分集后缀 · {av} AV 号 · {bv} BV 号 · {cid} CID · {uploader} UP 主 · {date} 发布日期")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Toggle("分集序号补零", isOn: $model.preferences.padPartNumber)
                Picker("发布日期格式", selection: $model.preferences.dateFormat) {
                    Text("yyyy-MM-dd").tag("yyyy-MM-dd")
                    Text("yyyy.MM.dd").tag("yyyy.MM.dd")
                }
                Button("恢复默认模板") {
                    model.preferences.namePattern = DownloadPreferences.defaultNamePattern
                }
            }
        }
    }

    private func chooseFFmpeg() {
        let panel = NSOpenPanel()
        panel.title = "选择 FFmpeg 可执行文件"
        panel.directoryURL = Workspace.ffmpeg(path: model.preferences.ffmpegPath)?.deletingLastPathComponent()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.begin { response in
            if response == .OK, let url = panel.url {
                model.preferences.ffmpegPath = url.path
            }
        }
    }

    private func testFFmpeg(_ executable: URL, path: String) {
        testingFFmpeg = true
        ffmpegTest = nil
        Task {
            defer { testingFFmpeg = false }
            let result: (String, Bool)
            do { result = (try await MediaCommand.version(of: executable, in: model.stagingDirectory), true) }
            catch { result = (error.localizedDescription, false) }
            if model.preferences.ffmpegPath == path { ffmpegTest = result }
        }
    }

    private var danmaku: some View {
        Group {
            SwiftUI.Section("显示内容") {
                Toggle("过滤顶部弹幕", isOn: $model.preferences.danmaku.hideTop)
                Toggle("过滤底部弹幕", isOn: $model.preferences.danmaku.hideBottom)
                Toggle("过滤滚动弹幕", isOn: $model.preferences.danmaku.hideScrolling)
            }
            SwiftUI.Section("字幕画布") {
                Toggle("自定义分辨率", isOn: $model.preferences.danmaku.customResolution)
                if model.preferences.danmaku.customResolution {
                    editable(TextField("宽度", value: $model.preferences.danmaku.width,
                                       format: .number.grouping(.never)), field: .danmakuWidth)
                    editable(TextField("高度", value: $model.preferences.danmaku.height,
                                       format: .number.grouping(.never)), field: .danmakuHeight)
                }
                editable(TextField("字体", text: $model.preferences.danmaku.font), field: .danmakuFont)
                Stepper(value: $model.preferences.danmaku.fontSize, in: 10...120) {
                    LabeledContent("字号", value: String(model.preferences.danmaku.fontSize))
                }
                Stepper(value: $model.preferences.danmaku.rows, in: 0...100) {
                    LabeledContent("弹幕行数", value: model.preferences.danmaku.rows == 0
                                   ? "自动" : String(model.preferences.danmaku.rows))
                }
                Picker("布局", selection: $model.preferences.danmaku.layout) {
                    ForEach(DanmakuLayout.allCases) { Text($0.label).tag($0) }
                }
            }
        }
    }

    private var about: some View {
        let build = BuildInfo.current
        let badgeColor = buildChannelColor(build.channel)
        return SwiftUI.Section("DownKyi Next") {
            HStack(spacing: 8) {
                Text(build.version)
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                Text(build.channelBadge)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(badgeColor.opacity(0.14), in: Capsule())
                if let label = build.buildLabel {
                    Text(label)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            LabeledContent("macOS 版", value: "Swift、SwiftUI 与 AppKit")
            Text("基于 leiurayer 的 DownKyi 1.6.1 重构，独立维护。")
            if let license = URL(string: "https://www.gnu.org/licenses/gpl-3.0.en.html") {
                Link("查看开源许可（GPL-3.0）", destination: license)
            }
        }
    }

    private func buildChannelColor(_ channel: BuildInfo.Channel) -> Color {
        switch channel {
        case .dev:
            return colorScheme == .dark ? Color(red: 1, green: 0.56, blue: 0.59)
                : Color(red: 0.66, green: 0.14, blue: 0.19)
        case .beta:
            return colorScheme == .dark ? Color(red: 0.80, green: 0.66, blue: 0.97)
                : Color(red: 0.44, green: 0.26, blue: 0.65)
        case .stable:
            return colorScheme == .dark ? Color(red: 0.63, green: 0.80, blue: 0.67)
                : Color(red: 0.23, green: 0.43, blue: 0.30)
        }
    }
}
