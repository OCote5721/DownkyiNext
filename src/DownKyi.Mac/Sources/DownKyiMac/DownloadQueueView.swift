import AppKit
import SwiftUI

struct DownloadQueueView: View {
    @ObservedObject var model: DownloadModel
    @State private var historyToRemove: SavedDownload?
    @State private var jobToRemove: QueuedDownload?
    @State private var confirmClearHistory = false
    @State private var confirmClearCompleted = false
    @State private var jobsToCancel: [UUID]?

    private enum Row: Identifiable {
        case task(QueuedDownload)
        case saved([SavedDownload])

        var id: String {
            switch self {
            case .task(let task): return task.id.uuidString
            case .saved(let files): return files[0].jobID?.uuidString ?? files[0].path
            }
        }

        var date: Date {
            switch self {
            case .task(let task): return task.submittedAt
            case .saved(let files): return files[0].submittedAt ?? files[0].date
            }
        }
    }

    private var rows: [Row] {
        let queueIDs = Set(model.queue.map(\.id))
        let visibleHistory = model.history.filter { file in
            file.jobID.map { !queueIDs.contains($0) } ?? true
        }
        let associatedFiles = Dictionary(grouping: visibleHistory.filter { $0.jobID != nil }, by: \.jobID)
        var shown = Set<UUID>()
        let saved: [Row] = visibleHistory.compactMap { file in
            guard let id = file.jobID else { return .saved([file]) }
            guard shown.insert(id).inserted, let files = associatedFiles[id] else { return nil }
            return .saved(files)
        }
        return (model.queue.reversed().map(Row.task) + saved).sorted { $0.date > $1.date }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            controls
            if let error = model.queuePersistenceError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
            if model.hasUnsavedJobs {
                Button("重试保存新任务") { model.retrySavingNewJobs() }
            }
            if let error = model.historyPersistenceError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
            let entries = rows
            if entries.isEmpty {
                Text("加入下载的分集会显示在这里")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(entries) { row in
                            switch row {
                            case .task(let job): taskCard(job)
                            case .saved(let files):
                                SavedDownloadCard(files: files) { historyToRemove = files[0] }
                            }
                        }
                    }
                    .padding(1)
                }
            }
        }
        .padding(12)
        .alert("取消全部下载？", isPresented: Binding(
            get: { jobsToCancel != nil },
            set: { if !$0 { jobsToCancel = nil } }
        ), presenting: jobsToCancel) { ids in
            Button("返回", role: .cancel) {}
            Button("取消全部下载", role: .destructive) { ids.forEach(model.cancel) }
        } message: { ids in
            Text("将取消 \(ids.count) 项下载任务。已暂停或等待保存的任务也会取消。已保存的成品和附件会保留。")
        }
        .alert("清空下载记录？", isPresented: $confirmClearHistory) {
            Button("取消", role: .cancel) {}
            Button("清空记录", role: .destructive) { model.clearHistory() }
        } message: {
            Text("已保存的文件会保留在原目录。")
        }
        .alert("清除已完成任务？", isPresented: $confirmClearCompleted) {
            Button("取消", role: .cancel) {}
            Button("清除已完成任务", role: .destructive) { model.clearCompletedDownloads() }
        } message: {
            Text("只清除已完成的下载记录。已保存的文件和未完成任务都会保留。")
        }
        .alert("移除下载记录？", isPresented: Binding(
            get: { historyToRemove != nil },
            set: { if !$0 { historyToRemove = nil } }
        ), presenting: historyToRemove) { entry in
            Button("取消", role: .cancel) {}
            Button("移除记录", role: .destructive) { model.removeHistory(entry) }
        } message: { entry in
            Text("将移除「\(entry.url.lastPathComponent)」所属任务的记录。已保存的文件会保留。")
        }
        .alert("\(jobToRemove.map(removalTitle) ?? "移除任务")？", isPresented: Binding(
            get: { jobToRemove != nil },
            set: { if !$0 { jobToRemove = nil } }
        ), presenting: jobToRemove) { job in
            Button("取消", role: .cancel) {}
            Button("移除任务", role: .destructive) { model.removeTerminalJob(job.id) }
        } message: { job in
            Text("将移除「\(job.title)」并清理该任务的中间文件。已保存的文件会保留。")
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Spacer()
            let count = model.transferringCount
            if count > 0 {
                Text("下载中 \(count) 项")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("正在下载 \(count) 项")
            }
            DownloadActions {
                iconButton("暂停全部", icon: "pause.fill", action: model.pauseAll)
                    .disabled(!model.queue.contains(where: \.canPause))
                iconButton("继续全部", icon: "play.fill", action: model.resumeAll)
                    .disabled(!model.queue.contains(where: \.canResume))
                Menu {
                    Button("取消全部下载…", role: .destructive) {
                        jobsToCancel = model.queue.filter(\.canCancelInBulk).map(\.id)
                    }
                        .disabled(!model.queue.contains(where: \.canCancelInBulk))
                    Button("清除已取消或无法重试的任务", action: model.clearFinishedJobs)
                        .disabled(!model.queue.contains(where: \.canClear))
                    Button("清除已完成任务…") { confirmClearCompleted = true }
                        .disabled(!model.hasCompletedDownloads)
                    Button("清空下载记录…", role: .destructive) { confirmClearHistory = true }
                        .disabled(model.history.isEmpty)
                } label: {
                    Label("队列操作", systemImage: "ellipsis").labelStyle(.iconOnly)
                }
                .help("队列操作")
            }
        }
    }

    private func taskCard(_ job: QueuedDownload) -> some View {
        DownloadCard {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.title).font(.headline).lineLimit(2)
                    if let details = job.mediaDetails {
                        Text(details).foregroundStyle(.secondary)
                    }
                    Text(job.status).foregroundStyle(job.state == .failed ? Color.red : .secondary)
                }
                Spacer()
                if job.canCancelInBulk || job.canRemove {
                    DownloadActions {
                        if job.canPause {
                            iconButton("暂停", icon: "pause.fill") { model.pause(job.id) }
                        }
                        if job.canResume {
                            iconButton("继续", icon: "play.fill") { model.resume(job.id) }
                        }
                        if job.state.isActive || job.state == .waitingForSave {
                            iconButton("取消", icon: "xmark") { model.cancel(job.id) }
                        }
                        if job.state == .cancellationPending {
                            Button("重试取消") { model.cancel(job.id) }
                        }
                        if job.state == .failed {
                            failureControls(job)
                        }
                        if job.canRemove {
                            iconButton(removalTitle(job), icon: "trash") { jobToRemove = job }
                        }
                    }
                }
            }
            .font(.callout)
            if (job.state == .running && job.isFinishingMedia) || (job.isTransferring && job.fraction == nil) {
                ProgressView().progressViewStyle(.linear)
            } else {
                DownloadProgressBar(value: job.fraction ?? 0,
                                    color: job.state == .failed ? .red : job.isTransferring ? .accentColor : .secondary)
            }
            if let metrics = job.metrics {
                HStack {
                    Text(metrics.sizeLabel)
                    Spacer()
                    if job.isTransferring {
                        TimelineView(.periodic(from: .now, by: 0.5)) { context in
                            Text(metrics.speedLabel(at: context.date))
                        }
                    }
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            if !job.errors.isEmpty {
                Text(job.errors.joined(separator: "\n"))
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func failureControls(_ job: QueuedDownload) -> some View {
        if let directory = job.retryDirectory {
            Button("重试混流") { model.retryMix(job.id) }
            if model.canChooseRetryFolder(job.id) {
                Button("换目录重试…") { model.chooseRetryFolder(job.id) }
            }
            iconButton("查看中间文件", icon: "folder") { NSWorkspace.shared.open(directory) }
        }
        if job.canRetryAttachments {
            Button("重试附件") { model.retryAttachments(job.id) }
        }
        if job.canRetryHistory {
            Button("重试保存记录") { model.retryHistory(job.id) }
        }
        if job.canRetryTransfer {
            Button("继续下载") { model.retryTransfer(job.id) }
        }
    }

    private func removalTitle(_ job: QueuedDownload) -> String {
        job.state == .cancelled ? "移除已取消任务" : "移除失败任务"
    }

    private func iconButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).labelStyle(.iconOnly).frame(minWidth: 24, minHeight: 22)
        }
        .help(title)
    }
}

private struct DownloadActions<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.primary.opacity(0.075), in: Capsule())
            .overlay { Capsule().strokeBorder(.primary.opacity(0.14)).allowsHitTesting(false) }
            .fixedSize(horizontal: true, vertical: false)
    }
}

private struct DownloadCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.19))
                    .allowsHitTesting(false)
            }
    }
}

private struct DownloadProgressBar: View {
    let value: Double
    let color: Color

    var body: some View {
        let fraction = min(max(value, 0), 1)
        GeometryReader { bounds in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.13))
                Capsule().fill(color).frame(width: bounds.size.width * fraction)
            }
        }
        .frame(height: 6)
        .accessibilityRepresentation { ProgressView(value: fraction) }
    }
}

private struct SavedDownloadCard: View {
    let files: [SavedDownload]
    let remove: () -> Void
    @State private var metadata: FileMetadata?

    private var file: SavedDownload { files[0] }
    private var isComplete: Bool { file.jobCompleted != false }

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
        DownloadCard {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(file.url.lastPathComponent).font(.headline).lineLimit(2)
                    if let mediaDetails = file.mediaDetails {
                        Text(mediaDetails).foregroundStyle(.secondary)
                    }
                    Text(isComplete ? "已完成" : "未完成 · 已保存部分文件")
                        .foregroundStyle(isComplete ? Color.secondary : .red)
                }
                Spacer()
                DownloadActions {
                    Button { NSWorkspace.shared.open(file.url) } label: {
                        Label("打开文件", systemImage: "arrow.up.forward.square").labelStyle(.iconOnly)
                            .frame(minWidth: 24, minHeight: 22)
                            .foregroundStyle(metadata?.exists == true ? Color.primary : Color.secondary)
                    }
                    .help("打开文件")
                    .disabled(metadata?.exists != true)
                    Menu {
                        Button("在 Finder 中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting(files.map(\.url))
                        }.disabled(metadata?.exists != true && files.count == 1)
                        ForEach(files.dropFirst()) { attachment in
                            Button(attachment.url.lastPathComponent) { NSWorkspace.shared.open(attachment.url) }
                        }
                        Divider()
                        Button("移除记录…", role: .destructive, action: remove)
                    } label: {
                        Label("文件操作", systemImage: "ellipsis").labelStyle(.iconOnly)
                    }
                    .help("文件操作")
                }
            }
            .font(.callout)
            DownloadProgressBar(value: isComplete ? 1 : file.progressFraction ?? 0, color: isComplete ? .green : .red)
            Text(details).font(.callout).foregroundStyle(.secondary)
        }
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
