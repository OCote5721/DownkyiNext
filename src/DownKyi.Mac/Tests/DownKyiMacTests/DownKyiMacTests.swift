import Foundation
import XCTest
@testable import DownKyiMac

final class DownKyiMacTests: XCTestCase {
    func testBuildLabelFollowsReleaseChannel() {
        let metadata = ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "33"]
        let dev = BuildInfo(metadata.merging(["DownKyiBuildChannel": "dev"]) { _, new in new })
        XCTAssertEqual(dev.version, "0.1.0")
        XCTAssertEqual(dev.build, "33")
        XCTAssertEqual(dev.buildLabel, "Build 33")
        XCTAssertEqual(dev.channelBadge, "DEV")
        XCTAssertTrue(dev.showsDevelopmentRibbon)

        var betaMetadata: [String: Any] = metadata
        betaMetadata["DownKyiBuildChannel"] = "beta"
        betaMetadata["DownKyiBetaNumber"] = 1
        let beta = BuildInfo(betaMetadata)
        XCTAssertEqual(beta.channelBadge, "BETA 1")
        XCTAssertFalse(beta.showsDevelopmentRibbon)
        betaMetadata["DownKyiBetaNumber"] = 2
        XCTAssertEqual(BuildInfo(betaMetadata).channelBadge, "BETA 2")

        let stable = BuildInfo(metadata.merging(["DownKyiBuildChannel": "stable"]) { _, new in new })
        XCTAssertEqual(stable.channelBadge, "RELEASE")
        XCTAssertFalse(stable.showsDevelopmentRibbon)
        XCTAssertEqual(stable.build, "33")
    }

    @MainActor
    func testClipboardModesAndLegacyPreferences() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(DownloadPreferences()))
            as? [String: Any])
        for (listen, parse, action): (Bool?, Bool?, ClipboardLinkAction) in [
            (nil, nil, .none), (false, false, .none), (true, false, .fill), (true, true, .parse), (false, true, .parse)
        ] {
            legacy["listenClipboard"] = listen
            legacy["autoParseClipboard"] = parse
            defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: DownloadPreferences.storageKey)
            XCTAssertEqual(DownloadPreferences.load(from: defaults).clipboardAction, action)
        }
        let model = DownloadModel(client: BilibiliClient(configuration: fixtureConfiguration()), defaults: defaults)
        model.preferences.clipboardAction = .none
        model.processCopiedLink("BV17x411w7KC")
        XCTAssertEqual(model.input, "")
        model.preferences.clipboardAction = .fill
        model.processCopiedLink("  BV17x411w7KC\n")
        XCTAssertEqual(model.input, "BV17x411w7KC")
        XCTAssertTrue(model.canSearch)
        XCTAssertFalse(model.isSearching)
        model.processCopiedLink("invalid")
        XCTAssertEqual(model.input, "BV17x411w7KC")
        model.preferences.clipboardAction = .parse
        model.input = "av170001"
        XCTAssertFalse(model.isSearching)
        model.processCopiedLink("BV17x411w7KC")
        XCTAssertTrue(model.isSearching)
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.item?.title, "示例视频")
        XCTAssertEqual(DownloadPreferences.load(from: defaults).clipboardAction, .parse)
    }

    @MainActor
    func testMixedRedownloadUsesOriginalSelectionAndStoresActualPlayback() async throws {
        let files = FileManager.default
        let folder = testTemp.appendingPathComponent("DownKyiDirect-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let ffmpeg = try XCTUnwrap(Workspace.ffmpeg())
        try ffmpegRun(ffmpeg, in: folder, ["-f", "lavfi", "-i", "color=s=128x96:d=1", "-c:v", "libx264", "sample.mp4"])
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let client = BilibiliClient(configuration: fixtureConfiguration())
        let historyFile = folder.appendingPathComponent("history.json")
        let legacy = folder.appendingPathComponent("legacy.mkv")
        let legacyEntry = SavedDownload(path: legacy.path, date: .distantPast, jobID: UUID())
        let partial = SavedDownload(path: folder.appendingPathComponent("partial.ass").path,
                                    date: .distantPast, jobID: UUID(), jobCompleted: false)
        let leftover = SavedDownload(path: folder.appendingPathComponent("legacy.ass").path,
                                     date: .distantPast, jobID: legacyEntry.jobID, jobCompleted: false)
        defaults.set(try JSONEncoder().encode([legacyEntry, partial, leftover]), forKey: "downloadHistory")
        let model = DownloadModel(client: client, defaults: defaults, tempDirectory: folder, historyFile: historyFile,
                                  transferConfiguration: { _ in fixtureConfiguration() })
        XCTAssertEqual(model.history.first?.path, legacy.path)
        XCTAssertNil(model.history.first?.mediaDetails)
        model.downloadFolderPath = folder.path
        model.preferences.network.userAgent = folder.lastPathComponent
        model.preferences.subtitleFormat = .srt
        model.preferences.parseScope = .selected
        model.input = "BV17x411w7KC"
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        let parts = try XCTUnwrap(model.item?.parts)
        XCTAssertEqual(parts.count, 3)
        let ids = parts.map(\.id)
        model.selected = [ids[0]]
        await model.startDownload()
        for _ in 0..<200 where model.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.queue.isEmpty, model.queue.flatMap(\.errors).joined(separator: "\n"))
        let original = try XCTUnwrap(model.history.first { $0.completedKey?.cid == parts[0].cid })
        let originalContents = try Data(contentsOf: original.url)
        XCTAssertEqual(original.playback?.selection.quality, Quality.sd.rawValue)
        XCTAssertEqual(original.mediaDetails, "\(Quality.sd.label) · 源编码 · 源音轨")

        model.preferences.autoDownload = true
        model.search()
        for _ in 0..<100 where model.isSearching || model.isCheckingDownload { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(model.redownloadRequest)
        XCTAssertTrue(model.queue.isEmpty, model.status)
        model.preferences.autoDownload = false
        model.preferences.quality = .hd
        await model.startDownload()
        XCTAssertEqual(model.redownloadRequest?.savedJobs.map(\.part.id), [ids[0]],
                       "Changing quality should still warn for the same completed part")
        model.resolveRedownload(confirm: false)
        XCTAssertTrue(model.queue.isEmpty)
        model.preferences.quality = .ultraHD

        model.selected = [ids[1]]
        await model.startDownload()
        model.selected = Set(ids)
        await model.startDownload()
        let request = try XCTUnwrap(model.redownloadRequest)
        XCTAssertEqual(request.savedJobs.map(\.part.id), [ids[0]])
        XCTAssertEqual(request.queuedJobs.map(\.part.id), [ids[1]])
        XCTAssertEqual(request.added, 1)
        XCTAssertEqual(model.queue.count, 2, "Only the existing task and the new part should run before confirmation")
        model.selected = []
        model.resolveRedownload(confirm: true)
        XCTAssertEqual(model.queue.count, 4)
        for _ in 0..<300 where model.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.queue.isEmpty)
        let copies = model.history.filter { $0.completedKey == original.completedKey }
        XCTAssertEqual(copies.count, 2)
        XCTAssertTrue(copies.contains { $0.url.deletingPathExtension().lastPathComponent.hasSuffix(" (2)") })
        XCTAssertEqual(try Data(contentsOf: original.url), originalContents)
        XCTAssertTrue(model.history.filter { $0.url.pathExtension == "srt" }.allSatisfy { $0.playback == nil })
        let duplicates = model.history.filter { $0.completedKey?.cid == parts[1].cid }
        XCTAssertEqual(duplicates.count, 2)
        XCTAssertEqual(Set(duplicates.compactMap(\.jobID)).count, 2)

        for copy in copies { try files.removeItem(at: copy.url) }
        model.selected = [ids[0]]
        await model.startDownload()
        XCTAssertNil(model.redownloadRequest)
        XCTAssertEqual(model.queue.count, 1)
        for _ in 0..<200 where model.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.queue.isEmpty)
        let restored = DownloadModel(client: client, defaults: defaults, tempDirectory: folder, historyFile: historyFile)
        XCTAssertEqual(restored.history.map(\.path), model.history.map(\.path))
        XCTAssertEqual(restored.history.first?.mediaDetails, original.mediaDetails)

        model.search(downloadAll: true)
        for _ in 0..<100 where model.isSearching || model.isCheckingDownload { try await Task.sleep(for: .milliseconds(10)) }
        let libraryRequest = try XCTUnwrap(model.redownloadRequest)
        XCTAssertEqual(Set(libraryRequest.jobs.map(\.part.id)), Set(ids))
        XCTAssertEqual(libraryRequest.added, 0)
        model.resolveRedownload(confirm: false)
        XCTAssertTrue(model.queue.isEmpty)

        let completed = model.history.filter { $0.jobCompleted == true && files.fileExists(atPath: $0.path) }
        XCTAssertFalse(completed.isEmpty)
        XCTAssertTrue(model.hasCompletedDownloads)
        model.clearCompletedDownloads()
        XCTAssertEqual(model.history.map(\.path), [partial.path])
        XCTAssertFalse(model.hasCompletedDownloads)
        XCTAssertTrue(completed.allSatisfy { files.fileExists(atPath: $0.path) })
        model.preferences.namePattern = "{cid} {part}"
        model.preferences.quality = .hd
        model.selected = [ids[1]]
        await model.startDownload()
        let diskRequest = try XCTUnwrap(model.redownloadRequest)
        XCTAssertEqual(diskRequest.sameNameJobs.map(\.part.id), [ids[1]])
        XCTAssertTrue(diskRequest.savedJobs.isEmpty)
        model.resolveRedownload(confirm: false)
        XCTAssertTrue(model.queue.isEmpty)
        let afterClear = DownloadModel(client: client, defaults: defaults, tempDirectory: folder, historyFile: historyFile)
        XCTAssertEqual(afterClear.history.map(\.path), [partial.path])
    }

    @MainActor
    func testCompletedAttachmentSurvivesHistoryWriteFailure() async throws {
        let files = FileManager.default
        let folder = testTemp.appendingPathComponent("test-history-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let client = BilibiliClient(configuration: fixtureConfiguration())
        let queueFile = folder.appendingPathComponent("queue.json")
        let historyFile = folder.appendingPathComponent("history.json")
        let model = DownloadModel(client: client, defaults: defaults, tempDirectory: folder,
                                  queueFile: queueFile, historyFile: historyFile)
        try files.createDirectory(at: historyFile, withIntermediateDirectories: false)
        model.downloadFolderPath = folder.path
        model.preferences.content = .attachmentsOnly
        model.preferences.danmakuFormat = .ass
        model.input = "BV17x411w7KC"
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        await model.startDownload()
        for _ in 0..<200 where model.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.history.isEmpty)
        let failed = try XCTUnwrap(model.queue.first)
        XCTAssertTrue(failed.canRetryHistory)
        XCTAssertFalse(failed.canClear)
        model.clearFinishedJobs()
        XCTAssertEqual(model.queue.first?.id, failed.id)
        let checkpoints = try JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: queueFile))
        let saved = try XCTUnwrap(checkpoints.first)
        XCTAssertEqual(saved.outputsAreComplete, true)
        let attachment = try XCTUnwrap(saved.outputs.first)
        let savedBytes = try Data(contentsOf: attachment)
        try files.removeItem(at: historyFile)

        let restored = DownloadModel(client: client, defaults: defaults, tempDirectory: folder,
                                     queueFile: queueFile, historyFile: historyFile)
        XCTAssertTrue(restored.queue.isEmpty)
        XCTAssertEqual(restored.history.map(\.url), [attachment])
        XCTAssertNil(restored.history.first?.mediaDetails)
        XCTAssertEqual(try Data(contentsOf: attachment), savedBytes)
        XCTAssertTrue(try JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: queueFile)).isEmpty)
    }

    @MainActor
    func testDownloadQueueConcurrencyRedownloadAndCancellation() async throws {
        let folder = testTemp.appendingPathComponent("test-queue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        var preferences = DownloadPreferences()
        preferences.parseScope = .all
        preferences.network.userAgent = "DownKyiQueueFixture"
        preferences.concurrentDownloads = 2
        let firstStaging = folder.appendingPathComponent("first-staging", isDirectory: true)
        let secondStaging = folder.appendingPathComponent("second-staging", isDirectory: true)
        preferences.stagingDirectory = firstStaging
        defaults.register(defaults: [
            "downloadFolder": folder.path,
            DownloadPreferences.storageKey: try JSONEncoder().encode(preferences)
        ])
        let queueFile = folder.appendingPathComponent("queue.json")
        let model = DownloadModel(client: BilibiliClient(configuration: fixtureConfiguration()),
                                  defaults: defaults, tempDirectory: folder, queueFile: queueFile)
        model.input = "BV17x411w7KC"
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.selected.count, 3)
        model.preferences.ffmpegPath = folder.appendingPathComponent("missing-ffmpeg").path
        await model.startDownload()
        XCTAssertNotNil(model.ffmpegWarning)
        XCTAssertTrue(model.queue.isEmpty)
        model.ffmpegWarning = nil
        XCTAssertTrue(model.queue.isEmpty)
        await model.startDownload()
        let warning = try XCTUnwrap(model.ffmpegWarning)
        model.ffmpegWarning = nil
        warning.proceed()
        model.preferences.ffmpegPath = ""
        await model.startDownload(allowRedownload: false)
        XCTAssertEqual(model.queue.map(\.state), [.running, .running, .waiting])
        XCTAssertEqual(model.transferringCount, 0, "Waiting and playback lookup do not count as transfers")
        XCTAssertTrue(model.status.contains("3 项已有下载任务"))
        let queued = model.queue.map(\.id)
        model.clearLookup()
        XCTAssertNil(model.item)
        XCTAssertEqual(model.queue.map(\.id), queued)
        let first = try XCTUnwrap(model.queue.first)
        model.pause(first.id)
        for _ in 0..<100 where model.queue.last?.state == .waiting { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.queue.map(\.state), [.paused, .running, .running])
        model.input = "BV17x411w7KC"
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        await model.startDownload()
        let repeated = try XCTUnwrap(model.redownloadRequest)
        XCTAssertEqual(repeated.queuedJobs.count, 3, "Running and paused matches need confirmation")
        XCTAssertEqual(model.queue.map(\.id), queued)
        model.resolveRedownload(confirm: false)
        XCTAssertEqual(model.queue.map(\.id), queued)
        model.preferences.ffmpegPath = folder.appendingPathComponent("missing-again").path
        await model.startDownload()
        XCTAssertNotNil(model.redownloadRequest?.missingFFmpeg)
        XCTAssertNil(model.ffmpegWarning, "Both warnings should appear in the same confirmation")
        model.resolveRedownload(confirm: true)
        XCTAssertEqual(model.queue.count, 6, "Confirmed downloads can repeat running and paused parts")
        XCTAssertEqual(Set(model.queue.map(\.id)).count, 6)
        await model.prepareToQuit()
        let oldWork = Workspace.downloadDirectory(for: first.id, in: firstStaging)
        let newWork = Workspace.downloadDirectory(for: first.id, in: secondStaging)
        try FileManager.default.createDirectory(at: oldWork, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newWork, withIntermediateDirectories: true)
        model.preferences.stagingDirectory = secondStaging
        let savedPartial = folder.appendingPathComponent("partial.ass")
        try Data("partial subtitles".utf8).write(to: savedPartial)
        let historyFile = folder.appendingPathComponent("history.json")
        let partial = SavedDownload(path: savedPartial.path, date: .now, jobID: first.id, jobCompleted: false)
        try JSONEncoder().encode([partial]).write(to: historyFile)
        let restored = DownloadModel(client: BilibiliClient(configuration: fixtureConfiguration()),
                                     defaults: defaults, tempDirectory: folder, queueFile: queueFile, historyFile: historyFile)
        XCTAssertEqual(restored.stagingDirectory, secondStaging)
        XCTAssertEqual(restored.queue.map(\.id), model.queue.map(\.id))
        XCTAssertEqual(restored.queue.map(\.state), Array(repeating: .paused, count: 6))
        XCTAssertEqual(restored.transferringCount, 0)
        restored.resumeAll()
        XCTAssertEqual(restored.queue.map(\.state), [.running, .running] + Array(repeating: .waiting, count: 4))
        restored.cancelAll()
        for _ in 0..<100 where restored.queue.contains(where: { $0.state.isActive }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(restored.isDownloading)
        XCTAssertEqual(restored.queue.map(\.state), Array(repeating: .cancelled, count: 6))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldWork.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newWork.path))
        restored.removeTerminalJob(first.id)
        XCTAssertEqual(restored.queue.map(\.id), Array(model.queue.map(\.id).dropFirst()))
        XCTAssertTrue(restored.history.isEmpty)
        XCTAssertEqual(try Data(contentsOf: savedPartial), Data("partial subtitles".utf8))
        restored.clearFinishedJobs()
        XCTAssertTrue(restored.queue.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: queueFile)).count, 0)
    }

    @MainActor
    func testPublishedAttachmentsRecoverBeforeQueueRecordsThem() throws {
        let files = FileManager.default
        let root = testTemp.appendingPathComponent("test-attachment-publication-\(UUID().uuidString)")
        let output = root.appendingPathComponent("output")
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let id = UUID()
        let work = Workspace.downloadDirectory(for: id, in: root)
        let cover = try XCTUnwrap(URL(string: "https://media.invalid/cover.png"))
        let part = MediaPart(id: 1, title: "示例", number: 1, duration: 1, aid: nil, bvid: nil, cid: 1, kind: .video)
        let item = MediaItem(title: "示例", cover: cover, parts: [part], initialSelection: [part.id])
        var options = DownloadPreferences()
        options.content = .attachmentsOnly
        options.saveCover = true
        options.danmakuFormat = .ass
        options.subtitleFormat = .none
        let key = DownloadKey(kind: part.kind.rawValue, cid: part.cid, folder: output.path, quality: nil, codec: nil,
                              audio: nil, content: .attachmentsOnly, cover: true, subtitle: false, danmaku: true, convertFLV: true)
        let job = DownloadJob(id: id, key: key, item: item, part: part, options: options, folder: output)
        let queueFile = root.appendingPathComponent("queue.json")
        try JSONEncoder().encode([job]).write(to: queueFile)
        let coverFile = try Attachment(data: Data("cover".utf8), suffix: "", extensionName: "png")
            .save(as: "示例", to: output, in: work, label: "封面", key: "cover")
        let danmaku = try Attachment(data: Data("comments".utf8), suffix: ".弹幕", extensionName: "ass")
            .save(as: "示例", to: output, in: work, label: "弹幕", key: "danmaku")

        let model = DownloadModel(client: BilibiliClient(configuration: fixtureConfiguration()),
                                  defaults: try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent)),
                                  tempDirectory: root, queueFile: queueFile, historyFile: root.appendingPathComponent("history.json"))
        XCTAssertTrue(model.queue.isEmpty)
        XCTAssertEqual(Set(model.history.map { $0.url.standardizedFileURL }), Set([coverFile, danmaku].map(\.standardizedFileURL)))
        XCTAssertEqual(try Data(contentsOf: coverFile), Data("cover".utf8))
        XCTAssertEqual(try Data(contentsOf: danmaku), Data("comments".utf8))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: output.path).count, 2)
        XCTAssertFalse(files.fileExists(atPath: work.path))
    }

    @MainActor
    func testChangingDestinationReusesPreparedMixWithoutFFmpeg() async throws {
        let files = FileManager.default
        let root = testTemp.appendingPathComponent("test-change-output-\(UUID().uuidString)")
        let first = root.appendingPathComponent("original")
        let second = root.appendingPathComponent("replacement", isDirectory: true)
        let id = UUID()
        let work = Workspace.downloadDirectory(for: id, in: root)
        for directory in [first, second, work] { try files.createDirectory(at: directory, withIntermediateDirectories: true) }
        defer { try? files.removeItem(at: root) }
        let client = BilibiliClient(configuration: fixtureConfiguration())
        let item = try await client.search("BV17x411w7KC")
        let part = try XCTUnwrap(item.parts.first)
        var options = DownloadPreferences()
        options.saveCover = false
        options.subtitleFormat = .none
        options.danmakuFormat = .none
        options.ffmpegPath = root.appendingPathComponent("unavailable-ffmpeg").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        defaults.register(defaults: [DownloadPreferences.storageKey: try JSONEncoder().encode(options)])
        let key = DownloadKey(kind: part.kind.rawValue, cid: part.cid, folder: first.path, quality: nil, codec: nil,
                              audio: nil, content: .both, cover: false, subtitle: false, danmaku: false, convertFLV: true)
        var job = DownloadJob(id: id, key: key, item: item, part: part, options: options, folder: first)
        job.retryError = "模拟同名成品抢占"
        let name = options.fileName(for: item, part: part)
        let plan = MuxPlan(input: .segments(count: 1, video: true, audio: true), fileExtension: "mkv", textTracks: [])
        try plan.save(in: work)
        let pending = try MediaPublication.prepareDirectOutput(in: work, to: first)
        let media = Data("verified fixture output".utf8)
        try media.write(to: pending)
        try MediaPublication.recordDirectOutput(in: work, to: first, name: name, fileExtension: plan.fileExtension)
        let original = first.appendingPathComponent(MediaDownloader.safeOutputName(name) + ".mkv")
        let occupant = Data("other file".utf8)
        try occupant.write(to: original)
        let queueFile = root.appendingPathComponent("queue.json")
        try JSONEncoder().encode([job]).write(to: queueFile)

        let model = DownloadModel(client: client, defaults: defaults, tempDirectory: root, queueFile: queueFile)
        XCTAssertTrue(model.canChooseRetryFolder(id))
        await model.retryMix(id, to: second)
        for _ in 0..<150 where model.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        let result = try XCTUnwrap(model.history.first?.url)
        XCTAssertEqual(result.deletingLastPathComponent().path, second.path)
        XCTAssertEqual(try Data(contentsOf: result), media)
        XCTAssertEqual(try Data(contentsOf: original), occupant)
        XCTAssertFalse(files.fileExists(atPath: pending.path))
        XCTAssertFalse(files.fileExists(atPath: work.path))
    }

    @MainActor
    func testNewDownloadsWaitForFirstQueueSave() async throws {
        let root = testTemp.appendingPathComponent("test-admission-\(UUID().uuidString)")
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        let client = BilibiliClient(configuration: fixtureConfiguration())
        let queueFile = root.appendingPathComponent("queue.json")
        let historyFile = root.appendingPathComponent("history.json")
        func openQueue() -> DownloadModel {
            DownloadModel(client: client, defaults: defaults, tempDirectory: root, queueFile: queueFile,
                          historyFile: historyFile)
        }
        let model = openQueue()
        try files.createDirectory(at: queueFile, withIntermediateDirectories: false)
        model.downloadFolderPath = root.path
        model.preferences.content = .attachmentsOnly
        model.preferences.danmakuFormat = .ass
        model.preferences.parseScope = .selected
        model.input = "BV17x411w7KC"
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        await model.startDownload()
        let job = try XCTUnwrap(model.queue.first)
        XCTAssertEqual(job.state, .waitingForSave)
        XCTAssertTrue(model.status.contains("无法保存新任务"))
        XCTAssertFalse(model.isDownloading)
        XCTAssertFalse(model.retrySavingNewJobs())
        model.resumeAll()
        await model.startDownload()
        XCTAssertEqual(model.queue.map(\.id), [job.id])
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path), ["queue.json"])

        try files.removeItem(at: queueFile)
        model.clearFinishedJobs()
        XCTAssertTrue(openQueue().queue.isEmpty, "Unrelated checkpoints leave unsaved submissions in memory")
        XCTAssertTrue(model.retrySavingNewJobs())
        let saved = try JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: queueFile))
        XCTAssertEqual(saved.map(\.id), [job.id], "The job is written before its worker can start")
        for _ in 0..<150 where model.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.history.map(\.jobID), [job.id])
        XCTAssertTrue(model.queue.isEmpty)
        XCTAssertFalse(model.retrySavingNewJobs())
    }

    @MainActor
    func testUnreadableQueueBlocksSubmissionAndPreservesOriginalFile() async throws {
        let root = testTemp.appendingPathComponent("test-unreadable-admission-\(UUID().uuidString)")
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let queueFile = root.appendingPathComponent("queue.json")
        let unavailable = Data("invalid queue fixture".utf8)
        try unavailable.write(to: queueFile)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        let model = DownloadModel(client: BilibiliClient(configuration: fixtureConfiguration()), defaults: defaults,
                                  tempDirectory: root, queueFile: queueFile)
        model.downloadFolderPath = root.path
        model.preferences.content = .attachmentsOnly
        model.preferences.danmakuFormat = .ass
        model.input = "BV17x411w7KC"
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        await model.startDownload()
        XCTAssertTrue(model.status.contains("无法读取上次的下载队列"))
        XCTAssertTrue(model.queue.isEmpty)
        XCTAssertFalse(model.isDownloading)
        XCTAssertFalse(model.retrySavingNewJobs())
        XCTAssertEqual(try Data(contentsOf: queueFile), unavailable)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path), ["queue.json"])
    }

    @MainActor
    func testQuitRetainsPausedQueueAfterWriteFailureAndCanRetry() async throws {
        let folder = testTemp.appendingPathComponent("test-quit-save-\(UUID().uuidString)", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let queueFile = folder.appendingPathComponent("queue.json")
        let model = DownloadModel(client: BilibiliClient(configuration: fixtureConfiguration()), defaults: defaults,
                                  tempDirectory: folder, queueFile: queueFile)
        model.preferences.network.userAgent = "DownKyiQueueFixture"
        model.downloadFolderPath = folder.path
        model.input = "BV17x411w7KC"
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        await model.startDownload()
        let ids = model.queue.map(\.id)
        XCTAssertFalse(ids.isEmpty)
        XCTAssertTrue(model.isDownloading)
        try files.removeItem(at: queueFile)
        try files.createDirectory(at: queueFile, withIntermediateDirectories: false)

        let firstSave = await model.prepareToQuit()
        XCTAssertFalse(firstSave)
        XCTAssertNotNil(model.queuePersistenceError)
        XCTAssertEqual(model.queue.first?.state, .paused)
        model.resumeAll()
        XCTAssertFalse(model.isDownloading, "The queue remains paused while quit is pending")

        model.cancelQuit()
        model.resumeAll()
        XCTAssertTrue(model.isDownloading)
        try files.removeItem(at: queueFile)
        let retry = await model.prepareToQuit()
        XCTAssertTrue(retry)
        XCTAssertNil(model.queuePersistenceError)
        let restored = DownloadModel(defaults: defaults, tempDirectory: folder, queueFile: queueFile)
        XCTAssertEqual(restored.queue.map(\.id), ids)
        XCTAssertTrue(restored.queue.allSatisfy { $0.state == .paused })

        let unreadable = Data("invalid queue fixture".utf8)
        try unreadable.write(to: queueFile)
        let damaged = DownloadModel(defaults: defaults, tempDirectory: folder, queueFile: queueFile)
        let damagedSave = await damaged.prepareToQuit()
        XCTAssertFalse(damagedSave)
        XCTAssertEqual(try Data(contentsOf: queueFile), unreadable)
    }

    @MainActor
    func testQuitStopsUnresponsiveMuxAndKeepsItsCheckpoint() async throws {
        let root = testTemp.appendingPathComponent("test-quit-mux-\(UUID().uuidString)")
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let client = BilibiliClient(configuration: fixtureConfiguration())
        let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        let item = try await client.search("BV17x411w7KC")
        let part = try XCTUnwrap(item.parts.first)
        let id = UUID()
        let work = Workspace.downloadDirectory(for: id, in: root)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        let ffmpeg = root.appendingPathComponent("ffmpeg-fixture")
        try """
        #!/bin/sh
        trap '' TERM
        printf 'partial' > output.mkv
        printf '%s' "$$" > process.pid
        exec /bin/sleep 60
        """.write(to: ffmpeg, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ffmpeg.path)
        var options = DownloadPreferences()
        options.ffmpegPath = ffmpeg.path
        defaults.register(defaults: [DownloadPreferences.storageKey: try JSONEncoder().encode(options)])
        let key = DownloadKey(kind: part.kind.rawValue, cid: part.cid, folder: root.path, quality: nil, codec: nil,
                              audio: nil, content: .both, cover: false, subtitle: false, danmaku: false, convertFLV: true)
        let job = DownloadJob(id: id, key: key, item: item, part: part, options: options, folder: root)
        let queueFile = root.appendingPathComponent("queue.json")
        try JSONEncoder().encode([job]).write(to: queueFile)
        let input = work.appendingPathComponent("video.m4s")
        let source = Data([1, 2, 3])
        try source.write(to: input)
        try MuxPlan(input: .dash(video: true, audio: false, hevc: false), fileExtension: "mkv", textTracks: []).save(in: work)
        let model = DownloadModel(client: client, defaults: defaults, tempDirectory: root, queueFile: queueFile)
        model.resume(id)
        let pidFile = work.appendingPathComponent("process.pid")
        for _ in 0..<200 where (try? Data(contentsOf: pidFile).isEmpty) != false {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pid = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8)))
        var quitFinished = false
        let quit = Task {
            let saved = await model.prepareToQuit()
            quitFinished = true
            return saved
        }
        for _ in 0..<400 where !quitFinished { try await Task.sleep(for: .milliseconds(10)) }
        if !quitFinished {
            XCTFail("The unresponsive FFmpeg child blocked queue shutdown")
            _ = kill(pid, SIGKILL)
        }
        let saved = await quit.value
        XCTAssertTrue(saved)
        XCTAssertEqual(try Data(contentsOf: input), source)
        XCTAssertNotNil(MuxPlan.load(in: work))
        XCTAssertFalse(files.fileExists(atPath: work.appendingPathComponent("output.mkv").path))
        let reopened = DownloadModel(client: client, defaults: defaults, tempDirectory: root, queueFile: queueFile)
        XCTAssertEqual(reopened.queue.first?.id, id)
        XCTAssertEqual(reopened.queue.first?.state, .paused)
        XCTAssertEqual(kill(pid, 0), -1)
    }

    @MainActor
    func testFailedQueueEntryKeepsItsProgressAndAllowsAnotherCopy() async throws {
        let files = FileManager.default
        let folder = testTemp.appendingPathComponent("test-failed-queue-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let queueFile = folder.appendingPathComponent("queue.json")
        let client = BilibiliClient(configuration: fixtureConfiguration())
        let initial = DownloadModel(client: client, defaults: defaults, tempDirectory: folder, queueFile: queueFile)
        initial.downloadFolderPath = folder.path
        initial.preferences.stagingDirectory = folder
        initial.preferences.content = .attachmentsOnly
        initial.preferences.danmakuFormat = .ass
        initial.preferences.network.userAgent = "DownKyiBadgeFixture"
        initial.input = "BV17x411w7KC"
        initial.search()
        for _ in 0..<100 where initial.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        initial.selected = [try XCTUnwrap(initial.item?.parts.first?.id)]
        await initial.startDownload()
        await initial.prepareToQuit()

        var failed = try XCTUnwrap(JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: queueFile)).first)
        failed.terminalFailure = true
        failed.progressFraction = 0.41
        failed.retryError = "fixture connection error"
        let work = Workspace.downloadDirectory(for: failed.id, in: folder)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        try Data("intermediate".utf8).write(to: work.appendingPathComponent("video.m4s"))
        let savedAttachment = folder.appendingPathComponent("saved.ass")
        let savedBytes = Data("saved attachment".utf8)
        try savedBytes.write(to: savedAttachment)
        failed.outputs = [savedAttachment]
        try JSONEncoder().encode([failed]).write(to: queueFile)

        let historyFile = folder.appendingPathComponent("history.json")
        let partial = SavedDownload(path: savedAttachment.path, date: .now, jobID: failed.id, jobCompleted: false)
        try JSONEncoder().encode([partial]).write(to: historyFile)
        let restored = DownloadModel(client: client, defaults: defaults, tempDirectory: folder,
                                     queueFile: queueFile, historyFile: historyFile)
        XCTAssertEqual(restored.queue.first?.fraction, 0.41)
        XCTAssertEqual(restored.queue.first?.state, .failed)
        restored.input = "BV17x411w7KC"
        restored.search()
        for _ in 0..<100 where restored.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        restored.selected = [failed.part.id]
        await restored.startDownload()
        XCTAssertEqual(restored.queue.count, 2)
        let queued = try JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: queueFile))
        XCTAssertEqual(queued.map(\.key), [failed.key, failed.key])
        XCTAssertEqual(Set(queued.map(\.id)).count, 2)

        restored.removeTerminalJob(queued[1].id)
        XCTAssertEqual(restored.queue.count, 2, "An active task cannot be removed as failed")
        restored.removeTerminalJob(failed.id)
        XCTAssertEqual(restored.queue.map(\.id), [queued[1].id])
        XCTAssertTrue(restored.history.isEmpty)
        await restored.prepareToQuit()
        for _ in 0..<100 where files.fileExists(atPath: work.path) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(files.fileExists(atPath: work.path))
        XCTAssertEqual(try Data(contentsOf: savedAttachment), savedBytes)
        let persisted = try JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: queueFile))
        XCTAssertEqual(persisted.map(\.id), [queued[1].id])
        XCTAssertTrue(try JSONDecoder().decode([SavedDownload].self, from: Data(contentsOf: historyFile)).isEmpty)
    }

    @MainActor
    func testLogoutKeepsSessionWhileQueueIsRunning() async throws {
        let folder = testTemp.appendingPathComponent("test-logout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let store = LoginStore(file: folder.appendingPathComponent("session.json"))
        let client = BilibiliClient(configuration: fixtureConfiguration(), accountStore: store)
        let qr = try await client.loginQR()
        _ = try await client.pollLogin(qr.qrcodeKey)
        let model = DownloadModel(client: client, defaults: defaults, tempDirectory: folder)
        model.downloadFolderPath = folder.path
        model.preferences.content = .attachmentsOnly
        model.preferences.danmakuFormat = .ass
        model.preferences.network.userAgent = "DownKyiBadgeFixture"
        model.input = "BV17x411w7KC"
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        await model.startDownload()

        XCTAssertFalse(model.canChangeLogin)
        model.logout()
        XCTAssertTrue(model.isLoggedIn)
        XCTAssertFalse(store.restore().isEmpty)

        model.pauseAll()
        for _ in 0..<100 where model.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.canChangeLogin)
        model.logout()
        XCTAssertFalse(model.isLoggedIn)
        XCTAssertTrue(store.restore().isEmpty)
    }

    @MainActor
    func testQueueBadgeCountsTransfersOnPauseAndCancel() async throws {
        let folder = testTemp.appendingPathComponent("test-badge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let model = DownloadModel(client: BilibiliClient(configuration: fixtureConfiguration()),
                                  defaults: defaults, tempDirectory: folder)
        model.downloadFolderPath = folder.path
        model.preferences.content = .attachmentsOnly
        model.preferences.danmakuFormat = .ass
        model.preferences.network.userAgent = "DownKyiBadgeFixture"
        model.preferences.parseScope = .all
        model.preferences.concurrentDownloads = 1
        model.input = "BV17x411w7KC"
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        await model.startDownload()
        XCTAssertEqual(model.transferringCount, 0)
        for _ in 0..<100 where model.transferringCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.queue.map(\.state), [.running, .waiting, .waiting])
        XCTAssertEqual(model.transferringCount, 1)
        model.pause(try XCTUnwrap(model.queue.first).id)
        XCTAssertEqual(model.transferringCount, 0)
        for _ in 0..<100 where model.transferringCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.queue.map(\.state), [.paused, .running, .waiting])
        XCTAssertEqual(model.transferringCount, 1)

        model.cancelAll()
        XCTAssertEqual(model.transferringCount, 0)
        for _ in 0..<100 where model.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.isDownloading)
    }

    @MainActor
    func testLoginFileRestoresSessionAndRestrictsPermissions() async throws {
        let folder = testTemp.appendingPathComponent("test-account-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LoginStore(file: folder.appendingPathComponent("session.json"))
        let client = BilibiliClient(configuration: fixtureConfiguration(), accountStore: store)
        let qr = try await client.loginQR()
        _ = try await client.pollLogin(qr.qrcodeKey)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertTrue(BilibiliClient(configuration: fixtureConfiguration(), accountStore: store).isLoggedIn)
        try client.clearSavedLogin()
        client.logout()
        XCTAssertTrue(store.restore().isEmpty)
    }

    @MainActor
    func testAccountLibraryPagingAndToolboxIdentifiers() async throws {
        let client = BilibiliClient(configuration: fixtureConfiguration())
        client.configure(NetworkPreferences(userAgent: "DownKyiLibraryFixture"))
        let folders = try await client.favoriteFolders()
        XCTAssertEqual(folders.map(\.id), [70, 71])
        let page = try await client.library(.favorites, id: 70)
        XCTAssertEqual(page.entries.first?.input, "BV17x411w7KC")
        XCTAssertEqual(page.next, .page(2))
        let history = try await client.library(.history)
        XCTAssertEqual(history.entries.first?.input, "ep99")
        XCTAssertEqual(history.next, .cursor(99, 120, "pgc"))
        let follows = try await client.library(.follows)
        XCTAssertEqual(follows.entries.first?.input, "ss66")
        let later = try await client.library(.later)
        XCTAssertEqual(later.entries.first?.input, "av170001")
        let space = try await client.library(.space, id: 29)
        XCTAssertEqual(space.entries.first?.input, "BV17x411w7KC")
        XCTAssertEqual(try BilibiliIdentifiers.convert("av170001"), "BV17x411w7KC")
        XCTAssertEqual(try BilibiliIdentifiers.convert("BV17x411w7KC"), "av170001")
        XCTAssertTrue(try DanmakuSenderLookup.candidates("373d3ac5").contains(170001))
    }

    func testRangeResumeAndFullResponseRestart() async throws {
        let folder = testTemp.appendingPathComponent("test-range-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for leaf in ["range-supported", "range-ignored"] {
            let target = folder.appendingPathComponent(leaf)
            try Data("ABCD".utf8).write(to: target)
            try TransferCheckpoint(identity: "/\(leaf)", validator: "\"first\"").save(for: target)
            let url = try XCTUnwrap(URL(string: "https://media.invalid/\(leaf)"))
            try await FileTransfer.run(URLRequest(url: url), to: target, configuration: fixtureConfiguration()) { _ in }
            XCTAssertEqual(String(decoding: try Data(contentsOf: target), as: UTF8.self),
                           leaf == "range-supported" ? "ABCDEFGH" : "12345678")
            XCTAssertEqual(TransferCheckpoint.load(for: target)?.completed, 8)
        }
    }

    @MainActor
    func testInterruptedTransferRetainsBytesForRetry() async throws {
        let folder = testTemp.appendingPathComponent("test-interrupted-\(UUID().uuidString)", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let ffmpeg = try XCTUnwrap(Workspace.ffmpeg())
        try ffmpegRun(ffmpeg, in: folder, ["-f", "lavfi", "-i", "color=s=128x96:d=1", "-c:v", "libx264", "interrupt.mp4"])
        let source = try XCTUnwrap(URL(string: "https://media.invalid/\(folder.lastPathComponent)/interrupt.mp4"))
        let input = MediaStreams.segments([[source]])
        let downloader = MediaDownloader(ffmpeg: ffmpeg, tempDirectory: folder, transferConfiguration: fixtureConfiguration())
        let id = UUID()
        do {
            _ = try await downloader.save(input, as: "resume", to: folder, jobID: id) { _ in }
            XCTFail("The server should disconnect during the transfer")
        } catch {
            let work = downloader.workDirectory(for: id)
            let partial = work.appendingPathComponent("segment-0.media")
            XCTAssertTrue(MediaDownloader.hasTransferProgress(in: work))
            XCTAssertGreaterThan(TransferCheckpoint.size(of: partial), 0)
            XCTAssertNil(TransferCheckpoint.load(for: partial)?.completed)
        }
        let result = try await downloader.save(input, as: "resume", to: folder, jobID: id) { _ in }
        XCTAssertFalse(manager.fileExists(atPath: downloader.workDirectory(for: id).path))
        try ffmpegRun(ffmpeg, in: folder, ["-i", result.path, "-map", "0:v:0", "-f", "null", "-"])
    }

    @MainActor
    func testSubtitleRetrySkipsSavedOrCachedLanguages() async throws {
        let folder = testTemp.appendingPathComponent("test-subtitle-retry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = BilibiliClient(configuration: fixtureConfiguration())
        client.configure(NetworkPreferences(userAgent: "DownKyiMultiSubtitle-initial"))
        let item = try await client.search("BV17x411w7KC")
        let part = try XCTUnwrap(item.parts.first)
        let first = try await client.subtitleBatch(for: part, format: .srt, cachedIn: folder)
        XCTAssertEqual(first.attachments.map(\.language), ["zh-CN"])
        XCTAssertEqual(first.errors.count, 1)
        XCTAssertTrue(first.errors.first?.hasPrefix("en-US") == true)

        client.configure(NetworkPreferences(userAgent: "DownKyiMultiSubtitle-retry"))
        let skip = Set(first.attachments.compactMap(\.subtitleID))
        let sidecars = try await client.subtitleBatch(for: part, format: .srt, skipping: skip)
        XCTAssertEqual(sidecars.attachments.map(\.language), ["en-US"])
        XCTAssertTrue(sidecars.errors.isEmpty)

        let recovered = try await client.subtitles(for: part, format: .srt, cachedIn: folder)
        XCTAssertEqual(recovered.map(\.language), ["zh-CN", "en-US"])
    }

    func testFFmpegPathOverridesAutomaticDetectionAndPersists() throws {
        let automatic = try XCTUnwrap(Workspace.ffmpeg())
        let files = FileManager.default
        let work = testTemp.appendingPathComponent("test-ffmpeg-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        let custom = work.appendingPathComponent("custom ffmpeg")
        try files.createSymbolicLink(at: custom, withDestinationURL: automatic)
        let notExecutable = work.appendingPathComponent("not executable")
        try Data().write(to: notExecutable)

        var settings = DownloadPreferences()
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let previous = try encoder.encode(settings)
        XCTAssertEqual(try decoder.decode(DownloadPreferences.self, from: previous).ffmpegPath, "")
        XCTAssertNil(Workspace.ffmpeg(path: "  "))
        settings.ffmpegPath = custom.path
        let restored = try decoder.decode(DownloadPreferences.self, from: encoder.encode(settings))
        XCTAssertEqual(Workspace.ffmpeg(path: restored.ffmpegPath)?.path, custom.path)
        XCTAssertNil(Workspace.ffmpeg(path: work.path))
        XCTAssertNil(Workspace.ffmpeg(path: notExecutable.path))
        try files.removeItem(at: custom)
        XCTAssertNil(Workspace.ffmpeg(path: restored.ffmpegPath))
        settings.ffmpegPath = ""
        XCTAssertEqual(Workspace.ffmpeg(path: settings.ffmpegPath), automatic)
    }

    @MainActor
    func testQueueRecoversPublishedAndStagedMedia() async throws {
        let root = testTemp.appendingPathComponent("test-publication-\(UUID().uuidString)", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let client = BilibiliClient(configuration: fixtureConfiguration())
        let item = try await client.search("BV17x411w7KC")
        let part = try XCTUnwrap(item.parts.first)
        let fixtures = try MediaPublicationFixtures.load()
        let contents = Data(fixtures.mediaContents.utf8)

        for scenario in fixtures.scenarios where scenario.occupyingContents == nil {
            let hasPendingSubtitle = scenario.stage == .prepared
            let folder = root.appendingPathComponent(scenario.name, isDirectory: true)
            let id = UUID()
            let work = Workspace.downloadDirectory(for: id, in: folder)
            try files.createDirectory(at: work, withIntermediateDirectories: true)
            let video = folder.appendingPathComponent("video.mkv")
            let output = work.appendingPathComponent("output.mkv")
            try contents.write(to: output)
            _ = try MediaPublication.stage(output, in: work, to: video)
            if hasPendingSubtitle {
                XCTAssertFalse(files.fileExists(atPath: video.path))
            } else {
                XCTAssertEqual(try MediaPublication.publish(output, as: "video", in: work, to: folder), video)
            }

            var options = DownloadPreferences()
            options.prepareForEnqueue()
            if hasPendingSubtitle { options.subtitleFormat = .srt }
            let key = DownloadKey(kind: part.kind.rawValue, cid: part.cid, folder: folder.path,
                                  quality: nil, codec: nil, audio: nil, content: .both, cover: false,
                                  subtitle: hasPendingSubtitle, danmaku: false, convertFLV: true, videoContainer: .mkv)
            var job = DownloadJob(id: id, key: key, item: item, part: part, options: options, folder: folder)
            if scenario.stage == .recorded {
                job.mediaOutput = video
                job.outputs = [video]
                MediaPublication.cleanUp(in: work, to: folder)
            }
            let queueFile = folder.appendingPathComponent("queue.json")
            try JSONEncoder().encode([job]).write(to: queueFile)
            let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
            let model = DownloadModel(client: client, defaults: defaults, tempDirectory: folder, queueFile: queueFile)
            XCTAssertEqual(model.queue.first?.state, hasPendingSubtitle ? .paused : nil)
            let expected = folder.appendingPathComponent("video\(scenario.expectedSuffix).mkv")
            XCTAssertEqual(try Data(contentsOf: expected), contents)
            if hasPendingSubtitle {
                XCTAssertTrue(files.fileExists(atPath: work.path))
                model.resume(id)
                for _ in 0..<200 where model.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertTrue(files.fileExists(atPath: folder.appendingPathComponent("video.zh-CN.srt").path))
            }
            XCTAssertTrue(model.queue.isEmpty)
            XCTAssertFalse(files.fileExists(atPath: work.path))
            XCTAssertEqual(model.history.first(where: { $0.url.path == expected.path })?.completedKey, key)
            XCTAssertEqual(try JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: queueFile)).count, 0)
        }
    }

    @MainActor
    func testRecoveredPublicationDoesNotAdoptUnrelatedSameName() async throws {
        let root = testTemp.appendingPathComponent("test-publication-collision-\(UUID().uuidString)", isDirectory: true)
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        let fixtures = try MediaPublicationFixtures.load()
        let media = Data(fixtures.mediaContents.utf8)

        for scenario in fixtures.scenarios {
            guard let occupyingContents = scenario.occupyingContents else { continue }
            XCTAssertEqual(scenario.stage, .prepared)
            let folder = root.appendingPathComponent(scenario.name, isDirectory: true)
            let work = Workspace.downloadDirectory(for: UUID(), in: folder)
            try files.createDirectory(at: work, withIntermediateDirectories: true)
            let original = folder.appendingPathComponent("video.mkv")
            let plan = MuxPlan(input: .segments(count: 1, video: true, audio: false), fileExtension: "mkv", outputReady: true)
            let output = plan.output(in: work)
            let occupyingFile = Data(occupyingContents.utf8)
            try media.write(to: output)
            _ = try MediaPublication.stage(output, in: work, to: original)
            try occupyingFile.write(to: original)
            try files.removeItem(at: output)
            XCTAssertNil(MediaPublication.recover(in: work, to: folder))
            let saved = try await MediaDownloader.finishMix(plan, ffmpeg: nil, in: work, name: "video", folder: folder)
            XCTAssertEqual(saved.lastPathComponent, "video\(scenario.expectedSuffix).mkv")
            XCTAssertEqual(try Data(contentsOf: original), occupyingFile)
            XCTAssertEqual(try Data(contentsOf: saved), media)
            XCTAssertFalse(files.fileExists(atPath: work.path))
        }
    }

    @MainActor
    func testRestoredAttachmentRetryKeepsFinishedVideo() async throws {
        let folder = testTemp.appendingPathComponent("test-attachment-retry-\(UUID().uuidString)", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let client = BilibiliClient(configuration: fixtureConfiguration())
        let item = try await client.search("BV17x411w7KC")
        let part = try XCTUnwrap(item.parts.first)
        let video = folder.appendingPathComponent("finished.mkv")
        let contents = Data("already downloaded".utf8)
        try contents.write(to: video)
        var options = DownloadPreferences()
        options.subtitleFormat = .srt
        options.danmakuFormat = .ass
        options.prepareForEnqueue()
        let key = DownloadKey(kind: part.kind.rawValue, cid: part.cid, folder: folder.path,
                              quality: nil, codec: nil, audio: nil, content: .both, cover: false,
                              subtitle: true, danmaku: true, convertFLV: true, videoContainer: .mkv)
        let job = DownloadJob(id: UUID(), key: key, item: item, part: part, options: options, folder: folder,
                              outputs: [video], completedAttachments: ["弹幕"], mediaOutput: video,
                              retryError: "字幕下载失败", retryAttachments: true)
        let queueFile = folder.appendingPathComponent("queue.json")
        try JSONEncoder().encode([job]).write(to: queueFile)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let model = DownloadModel(client: client, defaults: defaults, tempDirectory: folder, queueFile: queueFile)
        XCTAssertTrue(model.queue.first?.canRetryAttachments == true)
        model.retryAttachments(job.id)
        for _ in 0..<200 where model.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.queue.isEmpty)
        XCTAssertEqual(try Data(contentsOf: video), contents)
        XCTAssertTrue(files.fileExists(atPath: folder.appendingPathComponent("finished.zh-CN.srt").path))
        XCTAssertFalse(files.fileExists(atPath: folder.appendingPathComponent("finished.弹幕.ass").path))
    }

    @MainActor
    func testToolboxProcessesLocalMedia() async throws {
        let ffmpeg = try XCTUnwrap(Workspace.ffmpeg())
        let work = testTemp.appendingPathComponent("test-toolbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let version = try await MediaCommand.version(of: ffmpeg, in: work)
        XCTAssertTrue(version.hasPrefix("ffmpeg version "))
        do {
            _ = try await MediaCommand.version(of: URL(fileURLWithPath: "/usr/bin/true"), in: work)
            XCTFail("An unrelated executable is not FFmpeg")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("未返回 FFmpeg 版本"))
        }
        try ffmpegRun(ffmpeg, in: work, ["-f", "lavfi", "-i", "color=s=128x96:d=1",
                                        "-f", "lavfi", "-i", "sine=duration=1",
                                        "-c:v", "libx264", "-c:a", "aac", "source.mp4"])
        let source = work.appendingPathComponent("source.mp4")
        for action in [ToolboxMediaAction.audio, .video, .delogo] {
            let subdirectory = work.appendingPathComponent(String(describing: action), isDirectory: true)
            try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
            let result = try await action.export(source, ffmpeg: ffmpeg, in: subdirectory,
                                                 region: .init(x: 10, y: 10, width: 20, height: 20))
            let stream = action == .audio ? "0:a:0" : "0:v:0"
            try ffmpegRun(ffmpeg, in: work, ["-i", result.path, "-map", stream, "-f", "null", "-"])
        }
        let caption = work.appendingPathComponent("caption.srt")
        try "1\n00:00:00,100 --> 00:00:00,800\n工具箱字幕\n\n".write(to: caption, atomically: true, encoding: .utf8)
        var mixSource = source
        var sourceTracks: [SubtitleStream] = []
        for container in [VideoContainer.mp4, .mkv] {
            let directory = work.appendingPathComponent(container.rawValue, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let result = try await ToolboxMediaAction.mux.export(mixSource, ffmpeg: ffmpeg, in: directory,
                mix: .init(container: container, audio: nil, subtitles: sourceTracks.isEmpty ? [caption] : [],
                           sourceSubtitles: sourceTracks))
            XCTAssertEqual(result.pathExtension, container.rawValue)
            sourceTracks = try await SubtitleStream.read(from: result, ffmpeg: ffmpeg, in: work)
            XCTAssertEqual(sourceTracks.count, 1)
            let track = try XCTUnwrap(sourceTracks.first)
            let extracted = try await ToolboxMediaAction.subtitle.export(result, ffmpeg: ffmpeg, in: directory,
                subtitle: .init(streamIndex: track.index, format: .srt))
            XCTAssertTrue(try String(contentsOf: extracted, encoding: .utf8).contains("工具箱字幕"))
            mixSource = result
        }
    }

    func testStagingDirectoryForWorkspaceAndInstalledApp() {
        let appSupport = testTemp.appendingPathComponent("Application Support")
        let build = testTemp.appendingPathComponent("DownKyi.app")
        let release = testTemp.deletingLastPathComponent().appendingPathComponent("release/DownKyi.app")
        let installed = testTemp.appendingPathComponent("Applications/DownKyi.app")
        XCTAssertEqual(Workspace.stagingDirectory(for: build, applicationSupport: appSupport).path, testTemp.path)
        XCTAssertEqual(Workspace.stagingDirectory(for: release, applicationSupport: appSupport).path, testTemp.path)
        XCTAssertEqual(Workspace.stagingDirectory(for: installed, applicationSupport: appSupport).path,
                       appSupport.appendingPathComponent("DownKyi/Transfers").path)
    }

    func testInputAndWBISign() throws {
        XCTAssertNil(BiliInput.recognize("  "))
        XCTAssertNil(BiliInput.recognize("不是链接"))
        XCTAssertNil(BiliInput.recognize("https://example.com/video/BV17x411w7KC"))
        XCTAssertEqual(BiliInput.recognize("BV17x411w7KC"), .video(key: "bvid", value: "BV17x411w7KC", page: nil))
        XCTAssertEqual(try BiliInput.parse("分享 https://m.bilibili.com/video/BV17x411w7KC?p=2。"),
                       .video(key: "bvid", value: "BV17x411w7KC", page: 2))
        XCTAssertEqual(try BiliInput.parse("AV170001"), .video(key: "aid", value: "170001", page: nil))
        XCTAssertEqual(try BiliInput.parse("https://www.bilibili.com/cheese/play/ep3489"),
                       .season(kind: .cheese, key: "ep_id", value: "3489"))
        XCTAssertThrowsError(try BiliInput.parse("https://bilibili.com.example/video/BV17x411w7KC"))
        XCTAssertThrowsError(try BiliInput.parse("https://b23.tv/"))
        XCTAssertThrowsError(try BiliInput.parse("https://bilibili.com@other.example/video/BV17x411w7KC"))
        XCTAssertEqual(try BiliInput.parse("示例 https://example.com，分享（www.bilibili.com/video/bv17x411w7KC?p=2）。"),
                       .video(key: "bvid", value: "BV17x411w7KC", page: 2))
        XCTAssertEqual(try BiliInput.parse("链接:https://www.bilibili.com/video/BV17x411w7KC"),
                       .video(key: "bvid", value: "BV17x411w7KC", page: nil))
        XCTAssertEqual(try BiliInput.parse("(b23.tv/test)."), .short(try XCTUnwrap(URL(string: "https://b23.tv/test"))))

        let signed = try WBISign.parameters(
            ["foo": "114", "bar": "514", "baz": "1919810"],
            imageURL: "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png",
            subURL: "https://i0.hdslb.com/bfs/wbi/9392db7c331e4d0b50ce9d8c48d5b168.png",
            time: 1702204169
        )
        XCTAssertEqual(signed["w_rid"], "dec3c784d374f1ef5f7a6ff633c23dde")
    }

    @MainActor
    func testClearLookupResetsResultsAndCancelsInFlightParsing() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let model = DownloadModel(client: BilibiliClient(configuration: fixtureConfiguration()), defaults: defaults)
        model.preferences.autoDownload = false
        model.preferences.autoParseStreams = false
        model.preferences.parseScope = .selected
        XCTAssertFalse(model.canClearLookup)
        model.input = "不是链接"
        XCTAssertFalse(model.canSearch)
        XCTAssertTrue(model.canClearLookup)
        model.input = "www.bilibili.com/video/bv17x411w7KC?p=2"
        XCTAssertTrue(model.canSearch)
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.selected, [102])
        model.parseSelectedStreams()
        for _ in 0..<100 where model.isParsingStreams { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(model.playback[102])
        model.clearLookup()
        XCTAssertEqual(model.input, "")
        XCTAssertNil(model.item)
        XCTAssertNil(model.searchError)
        XCTAssertTrue(model.selected.isEmpty)
        XCTAssertTrue(model.playback.isEmpty)
        XCTAssertTrue(model.playbackErrors.isEmpty)
        XCTAssertTrue(model.status.isEmpty)
        XCTAssertFalse(model.canDownload)

        model.input = "av1"
        model.search()
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertTrue(model.isSearching)
        model.clearLookup()
        XCTAssertFalse(model.isSearching)

        model.input = "BV17x411w7KC"
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.item?.title, "示例视频")
        XCTAssertNil(model.searchError)
        model.preferences.network.userAgent = "DownKyiQueueFixture"
        model.parseSelectedStreams()
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertTrue(model.isParsingStreams)
        model.clearLookup()
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertFalse(model.canClearLookup)
        XCTAssertFalse(model.isParsingStreams)
        XCTAssertTrue(model.playbackErrors.isEmpty)
    }

    @MainActor
    func testSearchLoginAndStreamSelection() async throws {
        let client = BilibiliClient(configuration: fixtureConfiguration())
        let item = try await client.search("https://www.bilibili.com/video/BV17x411w7KC?p=2")
        XCTAssertEqual(item.title, "示例视频")
        XCTAssertEqual(item.parts.map(\.number), [1, 2])
        XCTAssertEqual(item.initialSelection, [102])
        XCTAssertEqual(item.parts(matching: " 继续 ").map(\.id), [102])
        XCTAssertTrue(item.parts(matching: "不存在").isEmpty)
        XCTAssertEqual(item.category, "游戏")
        XCTAssertEqual(item.summary, "示例简介")
        XCTAssertEqual(item.uploaderID, 23)
        XCTAssertEqual(item.uploaderAvatar?.scheme, "https")
        XCTAssertEqual(item.statistics?.entries.map(\.count), [123, 45])
        let part = try XCTUnwrap(item.parts.last)

        let qr = try await client.loginQR()
        XCTAssertEqual(qr.qrcodeKey, "fixture")
        let login = try await client.pollLogin(qr.qrcodeKey)
        XCTAssertEqual(login.code, 0)
        XCTAssertTrue(client.isLoggedIn)
        client.logout()
        XCTAssertFalse(client.isLoggedIn)

        let streams = try await client.streams(for: part, choice: .init(quality: .fullHD, codec: .hevc))
        guard case let .dash(video, audio, codec) = streams else { return XCTFail("Expected DASH tracks") }
        XCTAssertEqual(video.map(\.lastPathComponent), ["720p.m4s"])
        XCTAssertEqual(audio.map(\.lastPathComponent), ["audio.m4s"])
        XCTAssertEqual(codec, 7)
    }

    @MainActor
    func testWBIReusesNavigationForThreePartsAndRefreshesOnSignInOutAndRejection() async throws {
        let agent = "DownKyiWBI-\(UUID().uuidString)"
        defer { WBIProbe.shared.remove(agent) }
        let client = BilibiliClient(configuration: fixtureConfiguration())
        client.configure(NetworkPreferences(userAgent: agent))
        func part(_ cid: Int64) -> MediaPart {
            MediaPart(id: cid, title: "分集", number: 1, duration: 10, aid: 170001,
                      bvid: "BV17x411w7KC", cid: cid, kind: .video)
        }
        let choice = QualityChoice(quality: .hd, codec: .avc)
        let firstPart = part(201)
        let secondPart = part(202)
        let thirdPart = part(203)
        async let first = client.playbackOptions(for: firstPart, defaults: choice)
        async let second = client.playbackOptions(for: secondPart, defaults: choice)
        async let third = client.playbackOptions(for: thirdPart, defaults: choice)
        _ = try await (first, second, third)
        var recorded = WBIProbe.shared.urls(for: agent)
        XCTAssertEqual(recorded.filter { $0.path == "/x/web-interface/nav" }.count, 1)
        let signatures = recorded.compactMap { url in
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "w_rid" }?.value
        }
        XCTAssertEqual(Set(signatures).count, 3)

        _ = try await client.playbackOptions(for: part(204), defaults: choice)
        recorded = WBIProbe.shared.urls(for: agent)
        XCTAssertEqual(recorded.filter { $0.path == "/x/web-interface/nav" }.count, 2)
        let retrySignatures = recorded.filter { $0.query?.contains("cid=204") == true }.map(\.query)
        XCTAssertEqual(retrySignatures.count, 2)
        XCTAssertEqual(Set(retrySignatures).count, 2)

        _ = try await client.pollLogin("fixture")
        XCTAssertTrue(client.isLoggedIn)
        _ = try await client.playbackOptions(for: part(201), defaults: choice)
        recorded = WBIProbe.shared.urls(for: agent)
        XCTAssertEqual(recorded.filter { $0.path == "/x/web-interface/nav" }.count, 3)
        XCTAssertTrue(recorded.last?.query?.contains("qn=127") == true, "Refresh includes the signed-in playback allowance")
        client.logout()
        _ = try await client.playbackOptions(for: part(201), defaults: choice)
        XCTAssertEqual(WBIProbe.shared.urls(for: agent).filter { $0.path == "/x/web-interface/nav" }.count, 4)

        let expiredAgent = "DownKyiWBI-\(UUID().uuidString)"
        defer { WBIProbe.shared.remove(expiredAgent) }
        let expired = BilibiliClient(configuration: fixtureConfiguration(), navigationLifetime: .zero)
        expired.configure(NetworkPreferences(userAgent: expiredAgent))
        _ = try await expired.playbackOptions(for: part(201), defaults: choice)
        _ = try await expired.playbackOptions(for: part(202), defaults: choice)
        XCTAssertEqual(WBIProbe.shared.urls(for: expiredAgent).filter { $0.path == "/x/web-interface/nav" }.count, 2)
    }

    @MainActor
    func testEpisodeSearchAndSelection() async throws {
        let client = BilibiliClient(configuration: fixtureConfiguration())
        let episode = try await client.search("https://www.bilibili.com/bangumi/play/ep17")
        XCTAssertEqual(episode.initialSelection, [17])
        XCTAssertEqual(episode.parts.last?.duration, 100)
        let course = try await client.search("https://www.bilibili.com/cheese/play/ep25")
        XCTAssertEqual(course.initialSelection, [25])
        XCTAssertEqual(course.parts.first?.duration, 100)
    }

    func testQualitySelectionMatchesOriginalOrder() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let samples = #"""
        {"dash":{"video":[
            {"id":120,"codecid":13,"base_url":"https://media.invalid/av1"},
            {"id":120,"codecid":12,"base_url":"https://media.invalid/hevc"},
            {"id":125,"codecid":12,"base_url":"https://media.invalid/hdr"},
            {"id":74,"codecid":7,"base_url":"https://media.invalid/720p60"},
            {"id":64,"codecid":7,"base_url":"https://media.invalid/720p"}],
            "audio":[{"id":30280,"base_url":"https://media.invalid/high"}],
            "dolby":{"audio":[{"id":30250,"base_url":"https://media.invalid/dolby"}]}}}
        """#
        let info = try decoder.decode(PlayURL.self, from: Data(samples.utf8))
        let choice = DownloadPreferences().qualityChoice
        guard case let .dash(vipVideo, vipAudio, _) = try info.streams(choice: choice, access: .vip),
              case let .dash(memberVideo, memberAudio, _) = try info.streams(
                  choice: .init(quality: .best, codec: .avc, audio: .lossless), access: .member),
              case let .dash(_, lowAudio, _) = try info.streams(
                  choice: .init(quality: .best, codec: .avc, audio: .standard), access: .guest) else {
            return XCTFail("Expected DASH media")
        }
        XCTAssertEqual(vipVideo.first?.lastPathComponent, "av1")
        XCTAssertEqual(vipAudio.first?.lastPathComponent, "high")
        XCTAssertEqual(memberVideo.first?.lastPathComponent, "720p")
        XCTAssertEqual(memberAudio.first?.lastPathComponent, "dolby")
        XCTAssertTrue(lowAudio.isEmpty)
    }

    func testPlaybackOptionsReflectActualTracksAndDownloadExactSelection() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = #"""
        {"dash":{"video":[
            {"id":120,"codecid":12,"base_url":"https://media.invalid/4k"},
            {"id":64,"codecid":7,"base_url":""},
            {"id":32,"codecid":7,"base_url":"https://media.invalid/480-avc"},
            {"id":32,"codecid":12,"base_url":"https://media.invalid/480-hevc"},
            {"id":16,"codecid":13,"base_url":"https://media.invalid/360-av1"}],
            "audio":[{"id":30280,"base_url":"https://media.invalid/high"},
                     {"id":30216,"base_url":"https://media.invalid/low"}]}}
        """#
        let defaults = DownloadPreferences().qualityChoice
        let info = try decoder.decode(PlayURL.self, from: Data(response.utf8))
        var options = try PlaybackOptions(info: info, access: .guest, defaults: defaults)
        XCTAssertEqual(options.qualities, [32, 16])
        XCTAssertEqual(options.quality, 32)
        XCTAssertEqual(options.codec, 7)
        XCTAssertEqual(options.audioQualities, [.high, .standard])
        options.selectQuality(16)
        XCTAssertEqual(options.codecs, [13])
        XCTAssertEqual(options.codec, 13)
        options.selectQuality(32)
        options.codec = 12
        options.audio = .standard
        XCTAssertEqual(options.selection.details(for: .both), "480P 清晰 · H.265/HEVC · 低质量")
        XCTAssertEqual(options.selection.details(for: .audioOnly), "低质量")
        XCTAssertNil(options.selection.details(for: .attachmentsOnly))

        let refreshedResponse = response.replacingOccurrences(of: "480-hevc", with: "480-hevc-refreshed")
        let updated = try decoder.decode(PlayURL.self, from: Data(refreshedResponse.utf8))
        let refresh = try PlaybackOptions(info: updated, access: .guest, defaults: defaults)
        guard case let .dash(video, audio, codec) = try refresh.streams(matching: options) else {
            return XCTFail("Expected DASH")
        }
        XCTAssertEqual(video.first?.lastPathComponent, "480-hevc-refreshed")
        XCTAssertEqual(audio.first?.lastPathComponent, "low")
        XCTAssertEqual(codec, 12)
        options.codec = 13
        XCTAssertThrowsError(try refresh.streams(matching: options))

        let progressive = #"{"quality":32,"durl":[{"url":"https://media.invalid/source.flv"}]}"#
        let single = try PlaybackOptions(info: decoder.decode(PlayURL.self, from: Data(progressive.utf8)),
                                         access: .guest, defaults: defaults)
        XCTAssertTrue(single.isProgressive)
        XCTAssertEqual(single.quality, 32)
    }

    @MainActor
    func testAria2RPCDownloadsAndCancelsOwnedTransfer() async throws {
        let ffmpeg = try XCTUnwrap(Workspace.ffmpeg())
        let root = testTemp.appendingPathComponent("test-aria-\(UUID().uuidString)", isDirectory: true)
        let output = root.appendingPathComponent("finished", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try ffmpegRun(ffmpeg, in: root, ["-f", "lavfi", "-i", "color=s=128x96:d=1",
                                        "-c:v", "libx264", "sample.mp4"])
        var settings = Aria2Preferences()
        settings.enabled = true
        settings.address = "http://127.0.0.1:6800/\(root.lastPathComponent)"
        settings.secret = "fixture"
        settings.downloadLimit = 256
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AriaFixture.self]
        let client = try Aria2Client(settings, configuration: configuration, pollInterval: .milliseconds(20))
        let version = try await client.version()
        XCTAssertEqual(version, "1.37.0")
        let downloader = MediaDownloader(ffmpeg: ffmpeg, tempDirectory: root, aria2: client)
        let media = try XCTUnwrap(URL(string: "https://media.invalid/sample.mp4"))
        let mirror = try XCTUnwrap(URL(string: "https://backup.invalid/sample.mp4"))
        let (samples, updates) = AsyncStream<TransferMetrics>.makeStream()
        let saved = try await downloader.save(.segments([[media, mirror]]), as: "aria2", to: output) { progress in
            if case .receiving(_, _, let metrics, _) = progress { updates.yield(metrics) }
        }
        updates.finish()
        var finished: TransferMetrics?
        for await sample in samples where sample.fraction == 1 { finished = sample }
        let mediaSize = Int64(try Data(contentsOf: root.appendingPathComponent("sample.mp4")).count)
        XCTAssertEqual(finished?.receivedBytes, mediaSize)
        XCTAssertEqual(finished?.totalBytes, mediaSize)
        XCTAssertEqual(finished?.bytesPerSecond, 1_250_000)
        try ffmpegRun(ffmpeg, in: root, ["-i", saved.path, "-map", "0:v:0", "-f", "null", "-"])

        let slowURL = try XCTUnwrap(URL(string: "https://media.invalid/slow"))
        let jobID = UUID()
        let interruption = DownloadInterruption()
        let (states, stateUpdates) = AsyncStream<AriaTransferState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            stateUpdates.finish()
        }
        defer { deadline.cancel(); stateUpdates.finish() }
        let transfer = Task {
            try await downloader.save(.segments([[slowURL]]), as: "cancelled", to: output,
                                      jobID: jobID, interruption: interruption) { update in
                if case .receiving(_, _, let metrics, _) = update, let state = metrics.ariaState {
                    stateUpdates.yield(state)
                }
            }
        }
        let submitted = root.appendingPathComponent("submitted")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: submitted.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: submitted.path))
        let gid = try Data(contentsOf: submitted)
        let work = downloader.workDirectory(for: jobID)
        let wireState = root.appendingPathComponent("state-" + String(decoding: gid, as: UTF8.self))
        var observed = states.makeAsyncIterator()
        func observe(_ expected: AriaTransferState) async -> Bool {
            while let state = await observed.next() {
                if state == expected { return true }
            }
            return false
        }
        try Data("paused".utf8).write(to: wireState, options: .atomic)
        let remotePause = await observe(.paused)
        XCTAssertTrue(remotePause)
        try await client.resumeWork(in: work)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("unpaused")), gid)
        let remoteResume = await observe(.waiting)
        XCTAssertTrue(remoteResume)
        try FileManager.default.removeItem(at: root.appendingPathComponent("unpaused"))
        interruption.setPaused(true)
        transfer.cancel()
        do {
            _ = try await transfer.value
            XCTFail("Paused download should stop the local operation")
        } catch is CancellationError {}
        XCTAssertNil(interruption.pauseError)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("paused")), gid)
        let marker = work.appendingPathComponent("segment-0.media.aria2-gid")
        XCTAssertEqual(try Data(contentsOf: marker), gid)
        let freshClient = try Aria2Client(settings, configuration: configuration, pollInterval: .milliseconds(20))
        let restarted = MediaDownloader(ffmpeg: ffmpeg, tempDirectory: root, aria2: freshClient)
        let freshURL = try XCTUnwrap(URL(string: "https://media.invalid/slow?fresh=1"))
        let offline = root.appendingPathComponent("rpc-offline")
        try Data().write(to: offline)
        interruption.setPaused(false)
        do {
            _ = try await restarted.save(.segments([[freshURL]]), as: "cancelled", to: output,
                                          jobID: jobID, interruption: interruption) { _ in }
            XCTFail("Disconnected RPC should report a failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("无法连接 Aria2 RPC"))
        }
        XCTAssertEqual(try Data(contentsOf: marker), gid)
        try FileManager.default.removeItem(at: offline)
        let resumed = Task {
            try await restarted.save(.segments([[freshURL]]), as: "cancelled", to: output, jobID: jobID) { _ in }
        }
        let unpaused = root.appendingPathComponent("unpaused")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: unpaused.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(try Data(contentsOf: unpaused), gid)
        XCTAssertEqual(try Data(contentsOf: marker), gid)
        resumed.cancel()
        do {
            _ = try await resumed.value
            XCTFail("Cancelled download should throw")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("stopped")),
                       try Data(contentsOf: submitted))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path)
            .contains { $0.hasPrefix("download-") || $0.hasPrefix("state-") })

        settings.address = "https://server.invalid/rpc"
        let mapped = root.appendingPathComponent("download-x/video.m4s")
        XCTAssertThrowsError(try settings.serverDirectory(for: mapped, tempRoot: root))
        settings.sharedDirectory = #"D:\Shared\DownKyi\tmp"#
        XCTAssertEqual(try settings.serverDirectory(for: mapped, tempRoot: root), "D:/Shared/DownKyi/tmp/download-x")
    }

    @MainActor
    func testAria2CancellationPreservesWorkUntilEngineConfirmsAfterRestart() async throws {
        let root = testTemp.appendingPathComponent("DownKyiAriaCancel-\(UUID().uuidString)")
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        var options = DownloadPreferences()
        options.parseScope = .selected
        options.network.userAgent = root.lastPathComponent
        options.aria2.enabled = true
        options.aria2.address = "http://127.0.0.1:6800/\(root.lastPathComponent)"
        options.aria2.secret = "fixture"
        options.aria2.downloadLimit = 256
        defaults.register(defaults: ["downloadFolder": root.path,
                                     DownloadPreferences.storageKey: try JSONEncoder().encode(options)])
        let queueFile = root.appendingPathComponent("queue.json")
        func openQueue() -> DownloadModel {
            DownloadModel(client: BilibiliClient(configuration: fixtureConfiguration()), defaults: defaults,
                          tempDirectory: root, queueFile: queueFile, ariaConfiguration: {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [AriaFixture.self]
                return configuration
            })
        }

        let model = openQueue()
        model.input = "BV17x411w7KC"
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        await model.startDownload()
        let id = try XCTUnwrap(model.queue.first?.id)
        let submitted = root.appendingPathComponent("submitted")
        for _ in 0..<150 where !files.fileExists(atPath: submitted.path) { try await Task.sleep(for: .milliseconds(10)) }
        let gid = try String(contentsOf: submitted, encoding: .utf8)
        let work = Workspace.downloadDirectory(for: id, in: root)
        let marker = work.appendingPathComponent("segment-0.media.aria2-gid")
        let partial = work.appendingPathComponent("segment-0.media")
        try Data([1, 2, 3]).write(to: partial)
        let offline = root.appendingPathComponent("rpc-offline")
        try Data().write(to: offline)
        model.cancel(id)
        for _ in 0..<200 where model.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.queue.first?.state, .cancellationPending)
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), gid)
        XCTAssertEqual(try Data(contentsOf: partial), Data([1, 2, 3]))

        let reopened = openQueue()
        XCTAssertEqual(reopened.queue.first?.state, .cancellationPending)
        XCTAssertEqual(reopened.queue.first?.canResume, false)
        XCTAssertEqual(reopened.queue.first?.canRemove, false)
        XCTAssertEqual(reopened.queue.first?.canCancel, true)
        try files.removeItem(at: offline)
        let keepRunning = root.appendingPathComponent("defer-removal")
        try Data().write(to: keepRunning)
        reopened.cancel(id)
        for _ in 0..<350 where reopened.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(reopened.queue.first?.state, .cancellationPending, "An RPC acknowledgement is not proof of removal")
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), gid)

        try files.removeItem(at: keepRunning)
        reopened.cancel(id)
        for _ in 0..<150 where reopened.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(reopened.queue.first?.state, .cancelled)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("stopped"), encoding: .utf8), gid)
        XCTAssertFalse(files.fileExists(atPath: work.path))
        XCTAssertTrue(openQueue().queue.isEmpty)
    }

    func testAria2RequeuesExpiredSourceWithoutRewritingExistingTask() async throws {
        let root = testTemp.appendingPathComponent("test-aria-expired-\(UUID().uuidString)", isDirectory: true)
        let work = Workspace.downloadDirectory(for: UUID(), in: root)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = work.appendingPathComponent("video.m4s")
        let oldGID = "f123456789abcdef"
        try Data(oldGID.utf8).write(to: file.appendingPathExtension("aria2-gid"))
        try Data("paused-expired".utf8).write(to: root.appendingPathComponent("state-" + oldGID))
        let payload = Data("verified media".utf8)
        try payload.write(to: root.appendingPathComponent("sample.mp4"))
        var settings = Aria2Preferences()
        settings.address = "http://127.0.0.1:6800/\(root.lastPathComponent)"
        settings.secret = "fixture"
        settings.downloadLimit = 256
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AriaFixture.self]
        let client = try Aria2Client(settings, configuration: configuration, pollInterval: .milliseconds(20))
        let urls = ["https://media.invalid/sample.mp4", "https://backup.invalid/sample.mp4"].compactMap(URL.init(string:))

        try await client.download(urls, to: file, tempRoot: root, userAgent: BilibiliClient.userAgent) { _ in }

        XCTAssertEqual(try Data(contentsOf: file), payload)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("unpaused"), encoding: .utf8), oldGID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("state-" + oldGID).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.appendingPathExtension("aria2-gid").path))
    }

    @MainActor
    func testAria2ShowsCombinedSizeDuringFirstTrack() async throws {
        let root = testTemp.appendingPathComponent("test-aria-dash-size-\(UUID().uuidString)", isDirectory: true)
        let output = root.appendingPathComponent("output", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ffmpeg = try XCTUnwrap(Workspace.ffmpeg())
        try ffmpegRun(ffmpeg, in: root, ["-f", "lavfi", "-i", "color=s=128x96:d=1", "-c:v", "libx264", "video.mp4"])
        try ffmpegRun(ffmpeg, in: root, ["-f", "lavfi", "-i", "sine=duration=1", "-c:a", "aac", "audio.m4a"])
        let videoBytes = TransferCheckpoint.size(of: root.appendingPathComponent("video.mp4"))
        let audioBytes = TransferCheckpoint.size(of: root.appendingPathComponent("audio.m4a"))
        let base = try XCTUnwrap(URL(string: "https://media.invalid/\(root.lastPathComponent)/"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AriaFixture.self]
        var options = Aria2Preferences()
        options.address = "http://127.0.0.1:6800/\(root.lastPathComponent)"
        options.secret = "fixture"
        options.downloadLimit = 256
        let aria = try Aria2Client(options, configuration: configuration, pollInterval: .milliseconds(20))
        let downloader = MediaDownloader(ffmpeg: ffmpeg, tempDirectory: root,
                                         transferConfiguration: configuration, aria2: aria)

        for probeAvailable in [true, false] {
            let early = root.appendingPathComponent("early-size")
            let blocked = root.appendingPathComponent("probe-unavailable")
            try? FileManager.default.removeItem(at: early)
            if !probeAvailable { try Data().write(to: blocked) }
            let (samples, updates) = AsyncStream<TransferMetrics>.makeStream()
            let file = try await downloader.save(.dash(video: [base.appendingPathComponent("video.mp4")],
                                                     audio: [base.appendingPathComponent("audio.m4a")], codec: 7),
                                                 as: "aria2-dash", to: output) { progress in
                guard case .receiving(let current, _, let metrics, _) = progress else { return }
                if current == 1 && metrics.ariaState == .active && metrics.receivedBytes < videoBytes
                    && metrics.totalBytes == (probeAvailable ? videoBytes + audioBytes : nil)
                    && metrics.totalIsEstimated == probeAvailable {
                    try? Data().write(to: early, options: .atomic)
                }
                updates.yield(metrics)
            }
            updates.finish()
            XCTAssertTrue(FileManager.default.fileExists(atPath: early.path))
            var final: TransferMetrics?
            for await sample in samples { final = sample }
            XCTAssertEqual(final?.receivedBytes, videoBytes + audioBytes)
            XCTAssertEqual(final?.totalBytes, videoBytes + audioBytes)
            XCTAssertEqual(final?.totalIsEstimated, false)
            try ffmpegRun(ffmpeg, in: root, ["-i", file.path, "-map", "0:v:0", "-map", "0:a:0", "-f", "null", "-"])
        }
    }

    func testTransferSamplesPreferMeasuredTotalsAndAllowCorrections() {
        let before = TransferMetrics(receivedBytes: 70, totalBytes: 100, bytesPerSecond: 12, ariaState: .active)
        let starting = TransferMetrics(ariaState: .waiting).preservingKnownSize(from: before)
        XCTAssertEqual(starting.receivedBytes, 70)
        XCTAssertEqual(starting.totalBytes, 100)
        XCTAssertNil(starting.bytesPerSecond)
        XCTAssertEqual(starting.ariaState, .waiting)
        let probed = TransferMetrics(receivedBytes: 62, totalBytes: 115, totalIsEstimated: true, ariaState: .active)
        XCTAssertEqual(probed.preservingKnownSize(from: starting).totalBytes, 100)
        XCTAssertFalse(probed.preservingKnownSize(from: starting).totalIsEstimated)
        let resumed = TransferMetrics(receivedBytes: 60, totalBytes: 90, ariaState: .active)
            .preservingKnownSize(from: starting)
        XCTAssertEqual(resumed.receivedBytes, 60, "A new authoritative sample may report less saved data")
        XCTAssertEqual(resumed.totalBytes, 90)
        XCTAssertEqual(TransferMetrics(receivedBytes: 65, totalBytes: 110).preservingKnownSize(from: probed).totalBytes, 110)
        XCTAssertEqual(TransferMetrics(receivedBytes: 50).preservingKnownSize(from: before).totalBytes, 100)
        XCTAssertNil(TransferMetrics(receivedBytes: 110).preservingKnownSize(from: before).totalBytes)
    }

    @MainActor
    func testQueueRestoresKnownSizeAndPersistsCorrectedResumeTotal() async throws {
        let root = testTemp.appendingPathComponent("DownKyiSize-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        let queueFile = root.appendingPathComponent("queue.json")
        func newModel() -> DownloadModel {
            DownloadModel(client: BilibiliClient(configuration: fixtureConfiguration()), defaults: defaults,
                          tempDirectory: root, queueFile: queueFile,
                          transferConfiguration: { _ in fixtureConfiguration() })
        }
        let model = newModel()
        model.downloadFolderPath = root.path
        model.preferences.network.userAgent = root.lastPathComponent
        model.preferences.parseScope = .selected
        model.input = "BV17x411w7KC"
        model.search()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        await model.startDownload()
        let id = try XCTUnwrap(model.queue.first?.id)
        for _ in 0..<100 where model.queue.first?.metrics?.receivedBytes != 1024 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.queue.first?.metrics?.totalBytes, 4096)
        XCTAssertEqual(model.queue.first?.metrics?.receivedBytes, 1024)
        let liveData = try Data(contentsOf: queueFile)
        let live = try XCTUnwrap(JSONDecoder().decode([DownloadJob].self, from: liveData).first)
        XCTAssertEqual(live.transferSize?.totalBytes, 4096, "The known total is saved before pause")
        let initialSave = await model.prepareToQuit()
        XCTAssertTrue(initialSave)

        let reopened = newModel()
        XCTAssertEqual(reopened.queue.first?.id, id)
        XCTAssertEqual(reopened.queue.first?.state, .paused)
        XCTAssertEqual(reopened.queue.first?.metrics?.receivedBytes, 1024)
        XCTAssertEqual(reopened.queue.first?.metrics?.totalBytes, 4096)
        XCTAssertNil(reopened.queue.first?.metrics?.bytesPerSecond)
        reopened.resume(id)
        XCTAssertEqual(reopened.queue.first?.metrics?.totalBytes, 4096)
        for _ in 0..<100 where reopened.queue.first?.metrics?.totalBytes != 6144 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(reopened.queue.first?.metrics?.totalBytes, 6144)
        let correctedData = try Data(contentsOf: queueFile)
        let corrected = try XCTUnwrap(JSONDecoder().decode([DownloadJob].self, from: correctedData).first)
        XCTAssertEqual(corrected.transferSize?.totalBytes, 6144)
        let finalSave = await reopened.prepareToQuit()
        XCTAssertTrue(finalSave)
        XCTAssertEqual(newModel().queue.first?.metrics?.totalBytes, 6144)
    }

    func testAria2RecoversCompletedFileAfterMissingRPCResult() async throws {
        let source = Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0) })
        for scenario in ["submitted", "reopened", "wrong-tail", "reopened-wrong", "checkpoint"] {
            let root = testTemp.appendingPathComponent("test-aria-result-\(UUID().uuidString)", isDirectory: true)
            let work = root.appendingPathComponent("download-fixture", isDirectory: true)
            let local = work.appendingPathComponent("video.m4s")
            let marker = local.appendingPathExtension("aria2-gid")
            let submitted = root.appendingPathComponent("submitted")
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            try source.write(to: root.appendingPathComponent("source"))
            try Data(scenario.utf8).write(to: root.appendingPathComponent("scenario"))
            if scenario.hasPrefix("reopened") {
                var saved = source
                if scenario == "reopened-wrong" { saved[saved.count - 1] ^= 1 }
                try saved.write(to: local)
                try "12ab34cd56ef7890".write(to: marker, atomically: true, encoding: .utf8)
            }

            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [AriaResultFixture.self]
            var settings = Aria2Preferences()
            settings.address = "http://127.0.0.1:6800/\(root.lastPathComponent)"
            let aria = try Aria2Client(settings, configuration: configuration)
            let url = try XCTUnwrap(URL(string: "https://media.invalid/\(root.lastPathComponent)"))
            do {
                try await aria.download([url], to: local, tempRoot: root, userAgent: BilibiliClient.userAgent,
                                        validationConfiguration: configuration,
                                        interruption: DownloadInterruption()) { _ in }
                XCTAssertTrue(scenario == "submitted" || scenario == "reopened", scenario)
                XCTAssertEqual(try Data(contentsOf: local), source)
                XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
                XCTAssertEqual(FileManager.default.fileExists(atPath: submitted.path), scenario == "submitted")
                XCTAssertEqual(TransferCheckpoint.load(for: local)?.completed, Int64(source.count))
            } catch {
                XCTAssertTrue(["wrong-tail", "reopened-wrong", "checkpoint"].contains(scenario), error.localizedDescription)
                XCTAssertTrue(error.localizedDescription.contains("无法确认本地文件完整"))
                XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
                if scenario == "reopened-wrong" {
                    XCTAssertFalse(FileManager.default.fileExists(atPath: submitted.path))
                }
            }
        }
    }

    func testPreferencesRoundTripAndNaming() throws {
        var options = DownloadPreferences()
        XCTAssertEqual(options.quality, .ultraHD)
        XCTAssertEqual(options.codec, .avc)
        XCTAssertEqual(options.audioQuality, .high)
        XCTAssertEqual(options.videoContainer, .mkv)
        XCTAssertEqual(options.appearance, .system)
        options.appearance = .dark
        XCTAssertTrue(options.network.resolvedUserAgent.contains("Chrome/108.0.0.0"))
        options.quality = .best
        options.network = NetworkPreferences(userAgent: "DownKyi Test", usesProxy: true,
                                             proxyHost: "127.0.0.1", proxyPort: 8080)
        options.audioQuality = .lossless
        options.danmakuFormat = .srt
        options.subtitleFormat = .ass
        options.videoContainer = .mkv
        options.embedSubtitles = true
        options.embedDanmaku = false
        options.padPartNumber = true
        options.danmaku.hideTop = true
        options.namePattern = "{number} {title} · {part}"
        let restored = try JSONDecoder().decode(DownloadPreferences.self, from: JSONEncoder().encode(options))
        XCTAssertEqual(restored, options)
        XCTAssertEqual(restored.quality, .best)
        XCTAssertEqual(restored.appearance, .dark)
        XCTAssertTrue(restored.embedsMKVSubtitles)
        XCTAssertFalse(restored.embedsMKVDanmaku)
        var mp4 = restored
        mp4.videoContainer = .mp4
        XCTAssertFalse(mp4.embedsTextTracks)
        XCTAssertTrue(mp4.hasAttachments)
        mp4.prepareForEnqueue()
        XCTAssertFalse(mp4.embedsMP4Subtitle)

        var newTask = DownloadPreferences()
        XCTAssertEqual(newTask.jobVideoContainer, .mp4)
        newTask.prepareForEnqueue()
        XCTAssertEqual(newTask.jobVideoContainer, .mkv)

        let original = try JSONEncoder().encode(DownloadPreferences())
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        legacy["saveSubtitle"] = true
        legacy["saveDanmaku"] = true
        legacy["configuredTextTrackDestination"] = "mkv"
        var migrated = try JSONDecoder().decode(DownloadPreferences.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(migrated.appearance, .system)
        XCTAssertEqual(migrated.subtitleFormat, .srt)
        XCTAssertEqual(migrated.danmakuFormat, .ass)
        XCTAssertTrue(migrated.embedsMKVSubtitles)
        XCTAssertTrue(migrated.embedsMKVDanmaku)
        migrated.embedSubtitles = false
        XCTAssertTrue(migrated.embedsMKVDanmaku)
        migrated.embedDanmaku = false
        XCTAssertEqual(migrated.videoContainer, .mkv)
        XCTAssertFalse(migrated.embedsTextTracks)
        legacy["configuredVideoContainer"] = "mp4"
        legacy["configuredMP4Subtitle"] = true
        var oldMP4Job = try JSONDecoder().decode(DownloadPreferences.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertTrue(oldMP4Job.embedsMP4Subtitle)
        oldMP4Job.prepareForEnqueue()
        XCTAssertFalse(oldMP4Job.embedsMP4Subtitle)
        XCTAssertFalse(restored.aria2.enabled)
        options.resetQuality()
        XCTAssertEqual(options.quality, .ultraHD)
        XCTAssertEqual(options.audioQuality, .high)
        XCTAssertEqual(restored.network.configuration().connectionProxyDictionary?["HTTPSPort"] as? Int, 8080)
        XCTAssertEqual(restored.network.resolvedUserAgent, "DownKyi Test")

        let parts = (1...12).map { number in
            MediaPart(id: Int64(number), title: "第\(number)集", number: number, duration: nil,
                      aid: nil, bvid: nil, cid: Int64(number), kind: .bangumi, section: number <= 3 ? 0 : 1)
        }
        let item = MediaItem(title: "{part} 标题", cover: nil, parts: parts, initialSelection: [2])
        XCTAssertEqual(restored.fileName(for: item, part: parts[1]), "02 {part} 标题 · 第2集")
        XCTAssertEqual(ParseScope.currentSection.selection(in: item), [1, 2, 3])
        XCTAssertEqual(ParseScope.all.selection(in: item).count, 12)
    }

    @MainActor
    func testSubtitleAndDanmakuExport() async throws {
        let client = BilibiliClient(configuration: fixtureConfiguration())
        let item = try await client.search("BV17x411w7KC")
        let part = try XCTUnwrap(item.parts.first)
        let subtitle = try await client.subtitles(for: part)
        XCTAssertEqual(subtitle.first?.extensionName, "srt")
        XCTAssertEqual(subtitle.first?.suffix, ".zh-CN")
        XCTAssertEqual(String(decoding: try XCTUnwrap(subtitle.first?.data), as: UTF8.self),
                       "1\n00:00:01,250 --> 00:00:02,000\n字幕示例\n\n")

        var settings = DanmakuPreferences()
        settings.customResolution = true
        settings.width = 1280
        settings.height = 720
        let danmaku = try await client.danmaku(for: part, settings: settings)
        let rendered = String(decoding: try XCTUnwrap(danmaku.first?.data), as: UTF8.self)
        XCTAssertTrue(rendered.contains("PlayResX: 1280"))
        XCTAssertTrue(rendered.contains("0:00:01.00,0:00:05.00"))
        XCTAssertTrue(rendered.contains("Hello"))
        settings.hideTop = true
        let filtered = try await client.danmaku(for: part, settings: settings)
        XCTAssertFalse(String(decoding: try XCTUnwrap(filtered.first?.data), as: UTF8.self).contains("Hello"))
        XCTAssertThrowsError(try DanmakuComment.decodeSegment(Data([0x0a, 0x81])))
    }

    @MainActor
    func testMKVTextTracksAreRetainedAndRemuxedInOrder() async throws {
        let files = FileManager.default
        let ffmpeg = try XCTUnwrap(Workspace.ffmpeg())
        let work = testTemp.appendingPathComponent("test-mkv-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        try ffmpegRun(ffmpeg, in: work, ["-f", "lavfi", "-i", "color=s=128x96:d=2", "-c:v", "libx264", "source.mp4"])
        let endpoint = try XCTUnwrap(URL(string: "https://media.invalid/\(work.lastPathComponent)/source.mp4"))
        let client = BilibiliClient(configuration: fixtureConfiguration())
        let item = try await client.search("BV17x411w7KC")
        let part = try XCTUnwrap(item.parts.first)
        let subtitles = try await client.subtitles(for: part, format: .ass)
        let danmaku = try await client.danmaku(for: part, settings: DanmakuPreferences(), format: .srt)

        let id = UUID()
        let downloader = MediaDownloader(ffmpeg: nil, tempDirectory: work, transferConfiguration: fixtureConfiguration())
        do {
            _ = try await downloader.save(.segments([[endpoint]]), as: "字幕", to: work, videoContainer: .mkv,
                                          jobID: id,
                                          fetchTextTracks: { subtitles + danmaku }) { _ in }
            XCTFail("Missing FFmpeg should leave a complete MKV checkpoint")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("找不到 FFmpeg"))
        }

        let retained = downloader.workDirectory(for: id)
        let plan = try XCTUnwrap(MuxPlan.load(in: retained))
        XCTAssertEqual(plan.fileExtension, "mkv")
        XCTAssertEqual(plan.textTracks?.map(\.format), [.ass, .srt])
        XCTAssertEqual(plan.textTracks?.map(\.isDanmaku), [false, true])
        let result = try await MediaDownloader.finishMix(plan, ffmpeg: ffmpeg, in: retained, name: "字幕", folder: work)
        XCTAssertEqual(result.pathExtension, "mkv")
        try ffmpegRun(ffmpeg, in: work, ["-i", result.path, "-map", "0:s:0", "-c", "copy", "caption.ass"])
        try ffmpegRun(ffmpeg, in: work, ["-i", result.path, "-map", "0:s:1", "-c", "copy", "danmaku.srt"])
        XCTAssertTrue(try String(contentsOf: work.appendingPathComponent("caption.ass"), encoding: .utf8).contains("字幕示例"))
        XCTAssertTrue(try String(contentsOf: work.appendingPathComponent("danmaku.srt"), encoding: .utf8).contains("Hello"))
        XCTAssertFalse(files.fileExists(atPath: retained.path))

        let healthy = MediaDownloader(ffmpeg: ffmpeg, tempDirectory: work, transferConfiguration: fixtureConfiguration())
        let videoOnly = try await healthy.save(.segments([[endpoint]]), as: "无字幕", to: work, videoContainer: .mkv) { _ in }
        XCTAssertEqual(videoOnly.pathExtension, "mkv")
        try ffmpegRun(ffmpeg, in: work, ["-i", videoOnly.path, "-map", "0:v:0", "-f", "null", "-"])
    }

    @MainActor
    func testMP4EmbedsOneSRTTrackWithoutReencodingVideo() async throws {
        let files = FileManager.default
        let ffmpeg = try XCTUnwrap(Workspace.ffmpeg())
        let work = testTemp.appendingPathComponent("test-mp4-text-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        try ffmpegRun(ffmpeg, in: work, ["-f", "lavfi", "-i", "color=s=128x96:d=2", "-c:v", "libx264", "source.mp4"])
        let endpoint = try XCTUnwrap(URL(string: "https://media.invalid/\(work.lastPathComponent)/source.mp4"))
        let caption = "1\n00:00:00,100 --> 00:00:01,000\n内嵌字幕\n\n"
        let subtitle = Attachment(data: Data(caption.utf8), suffix: ".zh-CN", extensionName: "srt", language: "zh-CN")
        let downloader = MediaDownloader(ffmpeg: ffmpeg, tempDirectory: work, transferConfiguration: fixtureConfiguration())
        let result = try await downloader.save(.segments([[endpoint]]), as: "字幕", to: work,
                                               fetchTextTracks: { [subtitle] }) { _ in }
        XCTAssertEqual(result.pathExtension, "mp4")
        try ffmpegRun(ffmpeg, in: work, ["-i", result.path, "-map", "0:s", "-c:s", "srt", "caption.srt"])
        XCTAssertTrue(try String(contentsOf: work.appendingPathComponent("caption.srt"), encoding: .utf8).contains("内嵌字幕"))
        for (input, output) in [("source.mp4", "source.h264"), (result.path, "result.h264")] {
            try ffmpegRun(ffmpeg, in: work, ["-i", input, "-map", "0:v", "-c", "copy", "-f", "h264", output])
        }
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("source.h264")),
                       try Data(contentsOf: work.appendingPathComponent("result.h264")))
    }

    @MainActor
    func testMixRetryUsesLocalStreamsOrAlreadyMixedOutput() async throws {
        let manager = FileManager.default
        let ffmpeg = try XCTUnwrap(Workspace.ffmpeg())
        let work = testTemp.appendingPathComponent("test-remix-\(UUID().uuidString)", isDirectory: true)
        let destination = work.appendingPathComponent("output-folder", isDirectory: true)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: work) }
        try ffmpegRun(ffmpeg, in: work, ["-f", "lavfi", "-i", "color=s=128x96:d=1",
                                        "-c:v", "libx264", "movie.mp4"])
        let endpoint = try XCTUnwrap(URL(string: "https://media.invalid/\(work.lastPathComponent)/movie.mp4"))
        let config = fixtureConfiguration()
        let failing = MediaDownloader(ffmpeg: URL(fileURLWithPath: "/usr/bin/false"), tempDirectory: work,
                                      transferConfiguration: config)
        let healthy = MediaDownloader(ffmpeg: ffmpeg, tempDirectory: work, transferConfiguration: config)
        let firstID = UUID()
        let secondID = UUID()
        let missingID = UUID()
        let missing = MediaDownloader(ffmpeg: nil, tempDirectory: work, transferConfiguration: config)
        do {
            _ = try await failing.save(.segments([[endpoint]]), as: "mixed", to: work, jobID: firstID) { _ in }
            XCTFail("A failed FFmpeg process should preserve a checkpoint")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("FFmpeg 混流失败"))
        }
        do {
            _ = try await healthy.save(.segments([[endpoint]]), as: "moved", to: destination, jobID: secondID) { _ in }
            XCTFail("A missing destination should preserve the mixed output")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("无法保存成品"))
        }
        do {
            _ = try await missing.save(.segments([[endpoint]]), as: "missing", to: work, jobID: missingID) { _ in }
            XCTFail("Missing FFmpeg should keep the downloaded inputs for a retry")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("找不到 FFmpeg"))
        }

        try manager.removeItem(at: work.appendingPathComponent("movie.mp4"))
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        let first = failing.workDirectory(for: firstID)
        let second = healthy.workDirectory(for: secondID)
        let retained = missing.workDirectory(for: missingID)
        let remix = try XCTUnwrap(MuxPlan.load(in: first))
        let moveOnly = try XCTUnwrap(MuxPlan.load(in: second))
        let downloadedWithoutFFmpeg = try XCTUnwrap(MuxPlan.load(in: retained))
        XCTAssertFalse(remix.outputReady)
        XCTAssertFalse(downloadedWithoutFFmpeg.outputReady)
        XCTAssertTrue(moveOnly.outputReady)
        let saved = try await MediaDownloader.finishMix(remix, ffmpeg: ffmpeg, in: first, name: "mixed", folder: destination)
        let moved = try await MediaDownloader.finishMix(moveOnly, ffmpeg: nil, in: second, name: "moved", folder: destination)
        let recovered = try await MediaDownloader.finishMix(downloadedWithoutFFmpeg, ffmpeg: ffmpeg, in: retained,
                                                            name: "recovered", folder: destination)
        for result in [saved, moved, recovered] {
            try ffmpegRun(ffmpeg, in: work, ["-i", result.path, "-map", "0:v:0", "-f", "null", "-"])
        }
        XCTAssertFalse(manager.fileExists(atPath: first.path))
        XCTAssertFalse(manager.fileExists(atPath: second.path))
        XCTAssertFalse(manager.fileExists(atPath: retained.path))
    }

    @MainActor
    func testMuxPublicationSelectsOutputVolumeAndRecoversPreparedResult() async throws {
        let files = FileManager.default
        let ffmpeg = try XCTUnwrap(Workspace.ffmpeg())
        let root = testTemp.appendingPathComponent("test-mux-volume-\(UUID().uuidString)")
        let work = root.appendingPathComponent("work")
        let sameVolume = root.appendingPathComponent("same-volume")
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        try files.createDirectory(at: sameVolume, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try ffmpegRun(ffmpeg, in: work, ["-f", "lavfi", "-i", "color=s=128x96:d=1", "-c:v", "libx264",
                                         "-f", "mp4", "segment-0.media"])
        let plan = MuxPlan(input: .segments(count: 1, video: true, audio: false), fileExtension: "mkv", textTracks: [])
        let storedOutput = plan.output(in: work)
        var phases: [String] = []
        let linked = try await MediaDownloader.finishMix(plan, ffmpeg: ffmpeg, in: work, name: "linked", folder: sameVolume,
                                                          retainPublication: true, progress: { progress in
            switch progress {
            case .muxing: phases.append("mix")
            case .saving: phases.append("save")
            case .receiving: break
            }
        })
        XCTAssertEqual(phases, ["mix", "save"])
        var source = stat()
        var target = stat()
        XCTAssertEqual(stat(storedOutput.path, &source), 0)
        XCTAssertEqual(stat(linked.path, &target), 0)
        XCTAssertEqual(source.st_ino, target.st_ino)

        guard let mounted = ProcessInfo.processInfo.environment["DOWNKYI_TEST_OTHER_VOLUME"] else { return }
        let otherWork = root.appendingPathComponent("cross-work")
        let folder = URL(fileURLWithPath: mounted).appendingPathComponent(root.lastPathComponent)
        try files.createDirectory(at: otherWork, withIntermediateDirectories: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        XCTAssertFalse(MediaPublication.mixesInWorkDirectory(otherWork, to: folder))
        try files.copyItem(at: work.appendingPathComponent("segment-0.media"),
                           to: otherWork.appendingPathComponent("segment-0.media"))
        let existing = folder.appendingPathComponent("movie.mkv")
        let original = Data("existing file".utf8)
        try original.write(to: existing)
        let pending = try MediaPublication.prepareDirectOutput(in: otherWork, to: folder)
        try Data("incomplete mix".utf8).write(to: pending)
        do {
            _ = try await MediaDownloader.finishMix(plan, ffmpeg: URL(fileURLWithPath: "/usr/bin/false"),
                in: otherWork, name: "movie", folder: folder, retainPublication: true)
            XCTFail("The interrupted mux should retain the source stream for retry")
        } catch {
            XCTAssertTrue(files.fileExists(atPath: otherWork.appendingPathComponent("segment-0.media").path))
            XCTAssertFalse(files.fileExists(atPath: pending.path))
        }
        let saved = try await MediaDownloader.finishMix(plan, ffmpeg: ffmpeg, in: otherWork, name: "movie",
                                                         folder: folder, retainPublication: true)
        XCTAssertFalse(files.fileExists(atPath: plan.output(in: otherWork).path))
        XCTAssertEqual(saved.lastPathComponent, "movie (2).mkv")
        XCTAssertEqual(try Data(contentsOf: existing), original)
        try files.moveItem(at: saved, to: pending)
        let recovered = try await MediaDownloader.finishMix(plan, ffmpeg: nil, in: otherWork, name: "movie", folder: folder)
        XCTAssertEqual(recovered, saved)
        XCTAssertFalse(files.fileExists(atPath: otherWork.path))
        try ffmpegRun(ffmpeg, in: work, ["-i", recovered.path, "-f", "null", "-"])
    }

    @MainActor
    func testDownloadAndMuxWithoutOverwriting() async throws {
        let ffmpeg = try XCTUnwrap(Workspace.ffmpeg(), "Install FFmpeg to run the media integration test")
        let work = testTemp.appendingPathComponent("test-\(UUID().uuidString)", isDirectory: true)
        let destination = work.appendingPathComponent("finished", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        try ffmpegRun(ffmpeg, in: work, ["-f", "lavfi", "-i", "color=s=128x96:d=1",
                                         "-c:v", "libx264", "video.mp4"])
        try ffmpegRun(ffmpeg, in: work, ["-f", "lavfi", "-i", "sine=duration=1",
                                         "-c:a", "aac", "audio.m4a"])
        try ffmpegRun(ffmpeg, in: work, ["-i", "video.mp4", "-c", "copy", "input.flv"])
        let original = destination.appendingPathComponent("示例.mp4")
        try Data("existing".utf8).write(to: original)
        let base = try XCTUnwrap(URL(string: "https://media.invalid/\(work.lastPathComponent)/"))
        let downloader = MediaDownloader(ffmpeg: ffmpeg, tempDirectory: work,
                                         transferConfiguration: fixtureConfiguration())
        let (samples, updates) = AsyncStream<TransferMetrics>.makeStream()
        let muxed = try await downloader.save(.dash(
            video: [base.appendingPathComponent("unavailable"), base.appendingPathComponent("video.mp4")],
            audio: [base.appendingPathComponent("audio.m4a")], codec: 7
        ), as: "示例", to: destination) { progress in
            if case .receiving(_, _, let metrics, _) = progress { updates.yield(metrics) }
        }
        updates.finish()
        let videoBytes = try Int64(Data(contentsOf: work.appendingPathComponent("video.mp4")).count)
        let audioBytes = try Int64(Data(contentsOf: work.appendingPathComponent("audio.m4a")).count)
        var captured: [TransferMetrics] = []
        for await sample in samples { captured.append(sample) }
        XCTAssertTrue(captured.contains {
            $0.receivedBytes < videoBytes + audioBytes && $0.totalBytes == videoBytes + audioBytes
        }, "The combined size must be available before both streams finish.")
        let finished = try XCTUnwrap(captured.last)
        XCTAssertEqual(finished.receivedBytes, videoBytes + audioBytes)
        XCTAssertEqual(finished.totalBytes, videoBytes + audioBytes)
        XCTAssertGreaterThan(finished.bytesPerSecond ?? 0, 0)
        for (previous, next) in zip(captured, captured.dropFirst()) {
            XCTAssertLessThanOrEqual(previous.receivedBytes, next.receivedBytes)
        }
        XCTAssertEqual(muxed.lastPathComponent, "示例 (2).mp4")
        XCTAssertEqual(try Data(contentsOf: original), Data("existing".utf8))
        try ffmpegRun(ffmpeg, in: work, ["-i", muxed.path, "-map", "0:v:0", "-map", "0:a:0", "-f", "null", "-"])

        let joined = try await downloader.save(.segments([
            [base.appendingPathComponent("video.mp4")], [base.appendingPathComponent("video.mp4")]
        ]), as: "拼接", to: destination) { _ in }
        try ffmpegRun(ffmpeg, in: work, ["-i", joined.path, "-map", "0:v:0", "-f", "null", "-"])

        let audio = try await downloader.save(.dash(
            video: [base.appendingPathComponent("unavailable")],
            audio: [base.appendingPathComponent("audio.m4a")], codec: nil
        ), as: "仅音频", to: destination, content: .audioOnly) { _ in }
        XCTAssertEqual(audio.pathExtension, "m4a")
        try ffmpegRun(ffmpeg, in: work, ["-i", audio.path, "-map", "0:a:0", "-f", "null", "-"])

        let retainedFLV = try await downloader.save(.segments([[base.appendingPathComponent("input.flv")]]),
                                                   as: "仅视频", to: destination, content: .videoOnly,
                                                   keepLegacyFLV: true) { _ in }
        XCTAssertEqual(retainedFLV.pathExtension, "flv")
        XCTAssertEqual(try Data(contentsOf: retainedFLV).prefix(3), Data("FLV".utf8))

        let slow = Task {
            try await downloader.save(.segments([[base.appendingPathComponent("slow")]]),
                                      as: "取消", to: destination) { _ in }
        }
        try await Task.sleep(for: .milliseconds(150))
        slow.cancel()
        do {
            _ = try await slow.value
            XCTFail("Cancelled download should throw")
        } catch is CancellationError {
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("取消.mp4").path))
        }

        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: work.path)
            .contains { $0.hasPrefix("download-") })

        let invalidMedia = Data("not a media stream".utf8)
        try invalidMedia.write(to: work.appendingPathComponent("invalid.media"))
        do {
            _ = try await downloader.save(
                .segments([[base.appendingPathComponent("invalid.media")]]),
                as: "失败", to: destination
            ) { _ in }
            XCTFail("FFmpeg should fail on an invalid input")
        } catch {
            let directories = try FileManager.default.contentsOfDirectory(atPath: work.path)
                .filter { $0.hasPrefix("download-") }
            XCTAssertEqual(directories.count, 1)
            let retained = work.appendingPathComponent(try XCTUnwrap(directories.first))
            XCTAssertTrue(error.localizedDescription.contains("FFmpeg 混流失败"))
            XCTAssertTrue(error.localizedDescription.contains(retained.path))
            XCTAssertEqual(try Data(contentsOf: retained.appendingPathComponent("segment-0.media")), invalidMedia)
            XCTAssertTrue(FileManager.default.fileExists(atPath: retained.appendingPathComponent("ffmpeg.log").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: retained.appendingPathComponent("output.mp4").path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("失败.mp4").path))
        }
    }

    @MainActor
    func testParallelDashPausesAndResumesBothTracks() async throws {
        let ffmpeg = try XCTUnwrap(Workspace.ffmpeg())
        let files = FileManager.default
        let work = testTemp.appendingPathComponent("test-parallel-pause-\(UUID().uuidString)", isDirectory: true)
        let output = work.appendingPathComponent("finished", isDirectory: true)
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        try ffmpegRun(ffmpeg, in: work, ["-f", "lavfi", "-i", "color=s=128x96:d=1",
                                         "-c:v", "libx264", "pause-video.mp4"])
        try ffmpegRun(ffmpeg, in: work, ["-f", "lavfi", "-i", "sine=duration=1", "-c:a", "aac", "pause-audio.m4a"])
        let base = try XCTUnwrap(URL(string: "https://media.invalid/\(work.lastPathComponent)/"))
        let streams = MediaStreams.dash(video: [base.appendingPathComponent("pause-video.mp4")],
                                        audio: [base.appendingPathComponent("pause-audio.m4a")], codec: 7)
        let downloader = MediaDownloader(ffmpeg: ffmpeg, tempDirectory: work, transferConfiguration: fixtureConfiguration())
        let id = UUID()
        let interruption = DownloadInterruption()
        let directory = downloader.workDirectory(for: id)
        let video = directory.appendingPathComponent("video.m4s")
        let audio = directory.appendingPathComponent("audio.m4s")
        let (samples, updates) = AsyncStream<TransferMetrics>.makeStream()
        let initial = Task {
            try await downloader.save(streams, as: "续传", to: output, jobID: id, interruption: interruption) {
                if case .receiving(_, _, let metrics, _) = $0 { updates.yield(metrics) }
            }
        }
        defer { initial.cancel() }
        for _ in 0..<100 where TransferCheckpoint.size(of: video) == 0 || TransferCheckpoint.size(of: audio) == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        interruption.setPaused(true)
        initial.cancel()
        do {
            _ = try await initial.value
            XCTFail("Both transfers should stop on pause")
        } catch is CancellationError {}
        updates.finish()
        var expectedTotal: Int64 = 0
        for (partial, name) in [(video, "pause-video.mp4"), (audio, "pause-audio.m4a")] {
            let source = try Data(contentsOf: work.appendingPathComponent(name))
            expectedTotal += Int64(source.count)
            guard TransferCheckpoint.size(of: partial) == source.count / 2 else {
                return XCTFail("Expected a partial file for \(name)")
            }
            XCTAssertEqual(try Data(contentsOf: partial), source.prefix(source.count / 2))
            XCTAssertNotNil(TransferCheckpoint.load(for: partial)?.validator)
        }
        var reportedTotal: Int64?
        for await sample in samples {
            if let total = sample.totalBytes { reportedTotal = total }
        }
        XCTAssertEqual(reportedTotal, expectedTotal, "The combined length is known while both tracks are still incomplete.")

        interruption.setPaused(false)
        let saved = try await downloader.save(streams, as: "续传", to: output, jobID: id, interruption: interruption) { _ in }
        try ffmpegRun(ffmpeg, in: work, ["-i", saved.path, "-map", "0:v:0", "-map", "0:a:0", "-f", "null", "-"])
        XCTAssertFalse(files.fileExists(atPath: directory.path))
    }

    private func ffmpegRun(_ executable: URL, in directory: URL, _ args: [String]) throws {
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = directory
        process.arguments = ["-hide_banner", "-loglevel", "error", "-nostdin"] + args
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}

private func fixtureConfiguration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [BiliFixture.self]
    return configuration
}

private var testRepository: URL {
    let source = URL(fileURLWithPath: #filePath)
    let package = source.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return package.deletingLastPathComponent().deletingLastPathComponent()
}

private var testTemp: URL { testRepository.appendingPathComponent("tmp", isDirectory: true) }

private struct MediaPublicationFixtures: Decodable {
    enum Stage: String, Decodable { case prepared, moved, recorded }

    struct Scenario: Decodable {
        let name: String
        let stage: Stage
        let occupyingContents: String?
        let expectedSuffix: String
    }

    let mediaContents: String
    let scenarios: [Scenario]

    static func load() throws -> Self {
        let url = testRepository.appendingPathComponent("tests/fixtures/media-publication.json")
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

private final class WBIProbe: @unchecked Sendable {
    static let shared = WBIProbe()
    private let lock = NSLock()
    private var requests: [String: [URL]] = [:]

    func record(_ url: URL, agent: String) { lock.withLock { requests[agent, default: []].append(url) } }
    func urls(for agent: String) -> [URL] { lock.withLock { requests[agent] ?? [] } }
    func remove(_ agent: String) { lock.withLock { requests[agent] = nil } }
}

private final class BiliFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let userAgent = request.value(forHTTPHeaderField: "User-Agent") ?? ""
        let tracksWBI = userAgent.hasPrefix("DownKyiWBI-")
        if tracksWBI { WBIProbe.shared.record(url, agent: userAgent) }
        switch url.path {
        case "/range-supported":
            XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=4-")
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Range"), "\"first\"")
            respond(Data("EFGH".utf8), type: "application/octet-stream", status: 206,
                    extra: ["Content-Range": "bytes 4-7/8", "ETag": "\"first\""])
        case "/range-ignored":
            XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=4-")
            respond(Data("12345678".utf8), type: "application/octet-stream", status: 200, extra: ["ETag": "\"second\""])
        case "/x/web-interface/nav" where request.value(forHTTPHeaderField: "User-Agent") == "DownKyiLibraryFixture":
            json(#"{"code":0,"data":{"mid":29,"isLogin":true,"wbi_img":{"img_url":"https://i0.hdslb.com/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/9392db7c331e4d0b50ce9d8c48d5b168.png"}}}"#)
        case "/x/v3/fav/folder/created/list":
            json(#"{"code":0,"data":{"list":[{"id":70,"title":"已创建"}]}}"#)
        case "/x/v3/fav/folder/collected/list":
            json(#"{"code":0,"data":{"list":[{"id":71,"title":"已收藏"}]}}"#)
        case "/x/v3/fav/resource/list":
            json(#"{"code":0,"data":{"has_more":true,"medias":[{"title":"收藏","bvid":"BV17x411w7KC"}]}}"#)
        case "/x/space/bangumi/follow/list":
            json(#"{"code":0,"data":{"total":1,"list":[{"title":"追番","season_id":66}]}}"#)
        case "/x/v2/history/toview":
            json(#"{"code":0,"data":{"list":[{"title":"稍后","aid":170001}]}}"#)
        case "/x/web-interface/history/cursor":
            json(#"{"code":0,"data":{"cursor":{"max":99,"view_at":120,"business":"pgc"},"list":[{"title":"历史","history":{"epid":99}}]}}"#)
        case "/x/space/wbi/arc/search" where query.contains(where: { $0.name == "w_rid" }):
            json(#"{"code":0,"data":{"page":{"count":1},"list":{"vlist":[{"title":"投稿","bvid":"BV17x411w7KC"}]}}}"#)
        case "/x/web-interface/nav" where tracksWBI:
            let trace = WBIProbe.shared.urls(for: userAgent)
            let generation = trace.filter { $0.path == url.path }.count
            let loggedIn = trace.contains { $0.path == "/x/passport-login/web/qrcode/poll" }
            let key = generation == 1 ? "7cd084941338484aae1ad9425b84077c" : "0123456789abcdef0123456789abcdef"
            Thread.sleep(forTimeInterval: 0.05)
            json(#"{"code":0,"data":{"is_login":\#(loggedIn),"vip_status":1,"wbi_img":{"img_url":"https://i0.hdslb.com/\#(key).png","sub_url":"https://i0.hdslb.com/9392db7c331e4d0b50ce9d8c48d5b168.png"}}}"#)
        case "/x/player/wbi/playurl" where tracksWBI:
            XCTAssertTrue(query.contains { $0.name == "w_rid" })
            if query.contains(URLQueryItem(name: "cid", value: "204")),
               WBIProbe.shared.urls(for: userAgent).filter({ $0.path == "/x/web-interface/nav" }).count == 1 {
                json(#"{"code":-403,"message":"WBI 签名已失效"}"#)
            } else {
                json(#"{"code":0,"data":{"quality":32,"durl":[{"url":"https://media.invalid/sample.mp4"}]}}"#)
            }
        case "/x/web-interface/nav":
            json(#"{"code":-101,"data":{"wbi_img":{"img_url":"https://i0.hdslb.com/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/9392db7c331e4d0b50ce9d8c48d5b168.png"}}}"#)
        case "/x/web-interface/wbi/view" where query.contains(URLQueryItem(name: "aid", value: "1")):
            return
        case "/x/web-interface/wbi/view" where userAgent == "DownKyiQueueFixture"
            || userAgent == "DownKyiBadgeFixture" || userAgent.hasPrefix("DownKyiDirect-"):
            json(#"{"code":0,"data":{"aid":170001,"bvid":"BV17x411w7KC","title":"队列视频","pages":[{"cid":101,"page":1,"part":"一"},{"cid":202,"page":2,"part":"二"},{"cid":203,"page":3,"part":"三"}]}}"#)
        case "/x/player/wbi/playurl" where request.value(forHTTPHeaderField: "User-Agent") == "DownKyiQueueFixture":
            // Keep the job in flight until its request is cancelled.
            return
        case "/x/player/wbi/playurl" where userAgent.hasPrefix("DownKyiDirect-"):
            json(#"{"code":0,"data":{"quality":32,"durl":[{"url":"https://media.invalid/\#(userAgent)/sample.mp4"}]}}"#)
        case "/x/player/wbi/playurl" where userAgent.hasPrefix("DownKyiSize-"):
            json(#"{"code":0,"data":{"quality":32,"durl":[{"url":"https://media.invalid/queue-size.mp4"}]}}"#)
        case "/x/player/wbi/playurl" where userAgent.hasPrefix("DownKyiAriaCancel-"):
            json(#"{"code":0,"data":{"quality":32,"durl":[{"url":"https://media.invalid/slow"}]}}"#)
        case "/x/web-interface/wbi/view" where query.contains(where: { $0.name == "w_rid" }):
            json(#"{"code":0,"data":{"aid":170001,"bvid":"BV17x411w7KC","title":"示例视频","tname":"游戏","desc":"示例简介","owner":{"name":"作者","mid":23,"face":"//media.invalid/avatar.png"},"stat":{"view":123,"like":45},"pages":[{"cid":101,"page":1,"part":"开头","duration":60},{"cid":102,"page":2,"part":"继续","duration":90}]}}"#)
        case "/x/player/wbi/playurl" where query.contains(URLQueryItem(name: "cid", value: "102"))
            && query.contains(URLQueryItem(name: "qn", value: "64")):
            json(#"{"code":0,"data":{"dash":{"video":[{"id":64,"codecid":7,"base_url":"https://media.invalid/720p.m4s"},{"id":120,"codecid":12,"baseUrl":"https://media.invalid/4k.m4s"},{"id":80,"codecid":7,"base_url":"https://media.invalid/avc.m4s"},{"id":80,"codecid":12,"base_url":"https://media.invalid/hevc.m4s","backup_url":["https://media.invalid/backup.m4s"]}],"audio":[{"id":30280,"base_url":"https://media.invalid/audio.m4s"}]}}}"#)
        case "/x/player/wbi/v2" where query.contains(URLQueryItem(name: "cid", value: "101")):
            if request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("DownKyiMultiSubtitle") == true {
                json(#"{"code":0,"data":{"subtitle":{"subtitles":[{"id":1,"lan":"zh-CN","subtitle_url":"//media.invalid/caption-zh.json"},{"id":2,"lan":"en-US","subtitle_url":"//media.invalid/caption-en.json"}]}}}"#)
            } else {
                json(#"{"code":0,"data":{"subtitle":{"subtitles":[{"lan":"zh-CN","subtitle_url":"//media.invalid/subtitles.json"}]}}}"#)
            }
        case "/x/player/wbi/v2" where userAgent.hasPrefix("DownKyiDirect-"):
            json(#"{"code":0,"data":{"subtitle":{"subtitles":[]}}}"#)
        case "/caption-zh.json", "/caption-en.json":
            let initial = request.value(forHTTPHeaderField: "User-Agent") == "DownKyiMultiSubtitle-initial"
            if (url.path == "/caption-zh.json") == initial {
                json(#"{"body":[{"from":1.25,"to":2,"content":"Subtitle"}]}"#)
            } else {
                respond(Data("unavailable".utf8), type: "text/plain", status: 503)
            }
        case "/subtitles.json":
            json(#"{"body":[{"from":1.25,"to":2,"content":"字幕示例"}]}"#)
        case "/x/v2/dm/web/seg.so" where userAgent == "DownKyiBadgeFixture":
            return
        case "/x/v2/dm/web/seg.so":
            // One element, progress 1000 ms, mode 5 (top), content "Hello".
            respond(Data([0x0a, 12, 0x10, 0xe8, 0x07, 0x18, 5, 0x3a, 5, 72, 101, 108, 108, 111]),
                    type: "application/octet-stream", status: 200)
        case "/x/passport-login/web/qrcode/generate":
            json(#"{"code":0,"data":{"url":"https://www.bilibili.com","qrcode_key":"fixture"}}"#)
        case "/x/passport-login/web/qrcode/poll" where query.contains(URLQueryItem(name: "qrcode_key", value: "fixture")):
            json(#"{"code":0,"data":{"code":0,"message":"","url":"https://www.bilibili.com/?SESSDATA=fixture%2Cdata&DedeUserID=1"}}"#)
        case "/pgc/view/web/season":
            json(#"{"code":0,"result":{"title":"示例番剧","episodes":[{"id":16,"aid":1,"cid":1,"title":"1","duration":100000},{"id":17,"aid":2,"cid":2,"title":"2","long_title":"第二集","duration":100000}],"section":[{"episodes":[{"id":17,"cid":2}]}]}}"#)
        case "/pugv/view/web/season":
            json(#"{"code":0,"data":{"title":"示例课程","episodes":[{"id":25,"aid":3,"cid":3,"title":"第一课","duration":100}]}}"#)
        case "/queue-size.mp4" where url.host == "media.invalid":
            let etag = "\"queue-size\""
            if let range = request.value(forHTTPHeaderField: "Range") {
                XCTAssertEqual(range, "bytes=1024-")
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-Range"), etag)
                respond(Data(repeating: 0, count: 1024), type: "video/mp4", status: 206,
                        extra: ["Content-Length": "5120", "Content-Range": "bytes 1024-6143/6144", "ETag": etag],
                        finish: false)
            } else {
                respond(Data(repeating: 0, count: 1024), type: "video/mp4", status: 200,
                        extra: ["Content-Length": "4096", "ETag": etag], finish: false)
            }
        default:
            if url.host == "media.invalid" {
                if url.lastPathComponent == "slow" { return }
                let fixture = testTemp.appendingPathComponent(url.path)
                if let data = try? Data(contentsOf: fixture) {
                    let holdAfterPrefix = url.lastPathComponent.hasPrefix("pause-")
                    if url.lastPathComponent == "interrupt.mp4" || holdAfterPrefix {
                        let split = data.count / 2
                        let etag = "\"interrupted\""
                        if let range = request.value(forHTTPHeaderField: "Range") {
                            XCTAssertEqual(range, "bytes=\(split)-")
                            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Range"), etag)
                            respond(data.dropFirst(split), type: "video/mp4", status: 206,
                                    extra: ["Content-Range": "bytes \(split)-\(data.count - 1)/\(data.count)", "ETag": etag])
                        } else {
                            respond(data.prefix(split), type: "video/mp4", status: 200,
                                    extra: ["Content-Length": String(data.count), "ETag": etag],
                                    finish: !holdAfterPrefix)
                        }
                        return
                    }
                    respond(data, type: "application/octet-stream", status: 200)
                    return
                }
            }
            respond(Data("missing".utf8), type: "text/plain", status: 404)
        }
    }

    override func stopLoading() {}

    private func json(_ text: String) {
        respond(Data(text.utf8), type: "application/json", status: 200)
    }

    private func respond(_ data: Data, type: String, status: Int, extra: [String: String] = [:], finish: Bool = true) {
        let headers = ["Content-Type": type, "Content-Length": String(data.count)]
            .merging(extra) { _, replacement in replacement }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        if finish { client?.urlProtocolDidFinishLoading(self) }
    }
}

private final class AriaFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            if url.scheme == "https" {
                try respondToSizeProbe(at: url)
                return
            }
            let root = testTemp.appendingPathComponent(url.lastPathComponent, isDirectory: true)
            let body = try rpcRequest()
            let id = try XCTUnwrap(body["id"] as? String)
            let method = try XCTUnwrap(body["method"] as? String)
            let parameters = try XCTUnwrap(body["params"] as? [Any])
            XCTAssertEqual(parameters.first as? String, "token:fixture")
            let result = try handle(method, arguments: Array(parameters.dropFirst()), in: root)
            let data = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                        headerFields: ["Content-Type": "application/json"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private func rpcRequest() throws -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func respondToSizeProbe(at url: URL) throws {
        XCTAssertEqual(url.lastPathComponent, "audio.m4a")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), BilibiliClient.referer)
        let root = testTemp.appendingPathComponent(url.deletingLastPathComponent().lastPathComponent, isDirectory: true)
        let size = TransferCheckpoint.size(of: root.appendingPathComponent("audio.m4a"))
        let blocked = FileManager.default.fileExists(atPath: root.appendingPathComponent("probe-unavailable").path)
        let isHead = request.httpMethod == "HEAD"
        if !isHead { XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=0-0") }
        let status = isHead ? 405 : blocked ? 403 : 206
        let headers = status == 206 ? ["Content-Range": "bytes 0-0/\(size)", "Content-Length": "1"] : [:]
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                    headerFields: headers))
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if status == 206 { client?.urlProtocol(self, didLoad: Data([0])) }
        client?.urlProtocolDidFinishLoading(self)
    }

    private func handle(_ method: String, arguments: [Any], in root: URL) throws -> Any {
        switch method {
        case "aria2.getVersion":
            return ["version": "1.37.0"]
        case "aria2.addUri":
            let urls = try XCTUnwrap(arguments.first as? [String])
            let options = try XCTUnwrap(arguments.last as? [String: String])
            let gid = try XCTUnwrap(options["gid"])
            let directory = URL(fileURLWithPath: try XCTUnwrap(options["dir"]), isDirectory: true)
            let file = directory.appendingPathComponent(try XCTUnwrap(options["out"]))
            let state = root.appendingPathComponent("state-" + gid)
            XCTAssertEqual(directory.deletingLastPathComponent().path, root.resolvingSymlinksInPath().path)
            XCTAssertEqual(options["referer"], BilibiliClient.referer)
            let userAgent = root.lastPathComponent.hasPrefix("DownKyiAriaCancel-") ? root.lastPathComponent : BilibiliClient.userAgent
            XCTAssertEqual(options["user-agent"], userAgent)
            XCTAssertEqual(options["max-download-limit"], "256K")
            if urls == ["https://media.invalid/slow"] {
                try Data("waiting".utf8).write(to: state)
                try Data(gid.utf8).write(to: root.appendingPathComponent("submitted"))
            } else if let source = urls.first.flatMap(URL.init(string:)),
                      source.deletingLastPathComponent().lastPathComponent == root.lastPathComponent {
                if source.lastPathComponent == "audio.m4a" {
                    XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("early-size").path))
                }
                let data = try Data(contentsOf: root.appendingPathComponent(source.lastPathComponent))
                try data.write(to: file)
                let value = source.lastPathComponent == "video.mp4" ? "video-progress" : String(data.count)
                try Data(value.utf8).write(to: state)
            } else {
                XCTAssertEqual(urls, ["https://media.invalid/sample.mp4", "https://backup.invalid/sample.mp4"])
                let data = try Data(contentsOf: root.appendingPathComponent("sample.mp4"))
                try data.write(to: file)
                try Data(String(data.count).utf8).write(to: state)
            }
            return gid
        case "aria2.tellStatus":
            let gid = try XCTUnwrap(arguments.first as? String)
            if FileManager.default.fileExists(atPath: root.appendingPathComponent("rpc-offline").path) {
                throw URLError(.cannotConnectToHost)
            }
            let state = root.appendingPathComponent("state-" + gid)
            let text = String(decoding: try Data(contentsOf: state), as: UTF8.self)
            if text == "video-progress" {
                let size = TransferCheckpoint.size(of: root.appendingPathComponent("video.mp4"))
                let early = root.appendingPathComponent("early-size")
                let time = try XCTUnwrap(state.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                if !FileManager.default.fileExists(atPath: early.path) {
                    guard Date().timeIntervalSince(time) < 3 else {
                        XCTFail("Expected first-track size sample was never published")
                        throw URLError(.badServerResponse)
                    }
                    return ["status": "active", "totalLength": String(size), "completedLength": "1", "downloadSpeed": "100"]
                }
                return ["status": "complete", "totalLength": String(size), "completedLength": String(size)]
            }
            if text == "paused-expired" { return ["status": "paused"] }
            if text == "expired" {
                return ["status": "error", "errorCode": "22", "errorMessage": "HTTP 403"]
            }
            return ["waiting", "paused", "removed"].contains(text) ? ["status": text]
                : ["status": "complete", "totalLength": text, "completedLength": text, "downloadSpeed": "1250000"]
        case "aria2.forcePause":
            let gid = try XCTUnwrap(arguments.first as? String)
            try Data("paused".utf8).write(to: root.appendingPathComponent("state-" + gid))
            try Data(gid.utf8).write(to: root.appendingPathComponent("paused"))
            return gid
        case "aria2.changeUri":
            XCTFail("An existing aria2 task must not have its URLs rewritten")
            throw URLError(.badServerResponse)
        case "aria2.unpause":
            let gid = try XCTUnwrap(arguments.first as? String)
            let state = root.appendingPathComponent("state-" + gid)
            let old = try String(contentsOf: state, encoding: .utf8)
            try Data((old == "paused-expired" ? "expired" : "waiting").utf8).write(to: state)
            try Data(gid.utf8).write(to: root.appendingPathComponent("unpaused"))
            return gid
        case "aria2.forceRemove":
            let gid = try XCTUnwrap(arguments.first as? String)
            if FileManager.default.fileExists(atPath: root.appendingPathComponent("rpc-offline").path) {
                throw URLError(.cannotConnectToHost)
            }
            if FileManager.default.fileExists(atPath: root.appendingPathComponent("defer-removal").path) { return gid }
            try Data("removed".utf8).write(to: root.appendingPathComponent("state-" + gid))
            try Data(gid.utf8).write(to: root.appendingPathComponent("stopped"))
            return gid
        case "aria2.removeDownloadResult":
            let gid = try XCTUnwrap(arguments.first as? String)
            try FileManager.default.removeItem(at: root.appendingPathComponent("state-" + gid))
            return "OK"
        default:
            throw URLError(.badServerResponse)
        }
    }
}

private final class AriaResultFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let root = testTemp.appendingPathComponent(url.lastPathComponent)
            let source = try Data(contentsOf: root.appendingPathComponent("source"))
            let scenario = try String(contentsOf: root.appendingPathComponent("scenario"), encoding: .utf8)
            if url.scheme == "https" {
                let start = source.count - 16 * 1024
                XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=\(start)-\(source.count - 1)")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), BilibiliClient.referer)
                XCTAssertNotEqual(scenario, "checkpoint")
                try respond(Data(source.suffix(16 * 1024)), url: url, status: 206, headers: [
                    "Content-Range": "bytes \(start)-\(source.count - 1)/\(source.count)",
                    "Content-Length": "16384"
                ])
                return
            }

            let body: Data
            if let data = request.httpBody {
                body = data
            } else {
                let stream = try XCTUnwrap(request.httpBodyStream)
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while true {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count == 0 { break }
                    guard count > 0 else { throw URLError(.badServerResponse) }
                    data.append(contentsOf: buffer.prefix(count))
                }
                body = data
            }
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let arguments = try XCTUnwrap(payload["params"] as? [Any])
            var reply: [String: Any] = ["jsonrpc": "2.0", "id": try XCTUnwrap(payload["id"])]
            switch payload["method"] as? String {
            case "aria2.addUri":
                let settings = try XCTUnwrap(arguments.last as? [String: String])
                let dir = try XCTUnwrap(settings["dir"])
                let name = try XCTUnwrap(settings["out"])
                var media = source
                if scenario == "wrong-tail" { media[media.count - 1] ^= 1 }
                try media.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
                try Data().write(to: root.appendingPathComponent("submitted"))
                reply["result"] = try XCTUnwrap(settings["gid"])
            case "aria2.tellStatus":
                let gid = try XCTUnwrap(arguments.first as? String)
                reply["error"] = ["code": 1, "message": "GID \(gid) is not found"]
            case "aria2.getCheckpointStatus":
                reply["result"] = ["exists": scenario == "checkpoint" ? "true" : "false", "store": "sqlite3"]
            case "aria2.removeDownloadResult", "aria2.forcePause":
                reply["result"] = "OK"
            default:
                throw URLError(.badServerResponse)
            }
            try respond(JSONSerialization.data(withJSONObject: reply), url: url)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private func respond(_ data: Data, url: URL, status: Int = 200, headers: [String: String] = [:]) throws {
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
