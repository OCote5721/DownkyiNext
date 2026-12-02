import Foundation
import XCTest
@testable import DownKyiMac

final class DownKyiMacTests: XCTestCase {
    @MainActor
    func testDownloadQueueConcurrencyDeduplicationAndCancellation() async throws {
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
        model.startDownload()
        XCTAssertNotNil(model.ffmpegWarning)
        XCTAssertTrue(model.queue.isEmpty)
        model.ffmpegWarning = nil
        XCTAssertTrue(model.queue.isEmpty)
        model.startDownload()
        let warning = try XCTUnwrap(model.ffmpegWarning)
        model.ffmpegWarning = nil
        warning.proceed()
        model.preferences.ffmpegPath = ""
        model.startDownload()
        XCTAssertEqual(model.queue.map(\.state), [.running, .running, .waiting])
        XCTAssertTrue(model.status.contains("跳过 3 个重复任务"))
        let first = try XCTUnwrap(model.queue.first)
        model.pause(first.id)
        for _ in 0..<100 where model.queue.last?.state == .waiting { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.queue.map(\.state), [.paused, .running, .running])
        await model.prepareToQuit()
        let oldWork = Workspace.downloadDirectory(for: first.id, in: firstStaging)
        let newWork = Workspace.downloadDirectory(for: first.id, in: secondStaging)
        try FileManager.default.createDirectory(at: oldWork, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newWork, withIntermediateDirectories: true)
        model.preferences.stagingDirectory = secondStaging
        let restored = DownloadModel(client: BilibiliClient(configuration: fixtureConfiguration()),
                                     defaults: defaults, tempDirectory: folder, queueFile: queueFile)
        XCTAssertEqual(restored.stagingDirectory, secondStaging)
        XCTAssertEqual(restored.queue.map(\.id), model.queue.map(\.id))
        XCTAssertEqual(restored.queue.map(\.state), [.paused, .paused, .paused])
        restored.resumeAll()
        XCTAssertEqual(restored.queue.map(\.state), [.running, .running, .waiting])
        restored.cancelAll()
        for _ in 0..<100 where restored.queue.contains(where: { $0.state.isActive }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(restored.isDownloading)
        XCTAssertEqual(restored.queue.map(\.state), [.cancelled, .cancelled, .cancelled])
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldWork.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newWork.path))
        restored.clearFinishedJobs()
        XCTAssertTrue(restored.queue.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: queueFile)).count, 0)
    }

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
        let contents = Data("finished media".utf8)

        for phase in ["published", "pending", "checkpointed"] {
            let hasPendingSubtitle = phase == "pending"
            let folder = root.appendingPathComponent(phase, isDirectory: true)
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
            if phase == "checkpointed" {
                job.mediaOutput = video
                job.outputs = [video]
                MediaPublication.cleanUp(in: work, to: folder)
            }
            let queueFile = folder.appendingPathComponent("queue.json")
            try JSONEncoder().encode([job]).write(to: queueFile)
            let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
            let model = DownloadModel(client: client, defaults: defaults, tempDirectory: folder, queueFile: queueFile)
            XCTAssertEqual(model.queue.first?.state, hasPendingSubtitle ? .paused : .completed)
            XCTAssertEqual(try Data(contentsOf: video), contents)
            XCTAssertFalse(files.fileExists(atPath: work.path))
            if hasPendingSubtitle {
                model.resume(id)
                for _ in 0..<200 where model.isDownloading { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertTrue(files.fileExists(atPath: folder.appendingPathComponent("video.zh-CN.srt").path))
            }
            XCTAssertEqual(model.queue.first?.state, .completed)
            XCTAssertEqual(model.history.first(where: { $0.url.path == video.path })?.completedKey, key)
            XCTAssertEqual(try JSONDecoder().decode([DownloadJob].self, from: Data(contentsOf: queueFile)).count, 0)
        }
    }

    @MainActor
    func testRecoveredPublicationDoesNotAdoptUnrelatedSameName() async throws {
        let folder = testTemp.appendingPathComponent("test-publication-collision-\(UUID().uuidString)", isDirectory: true)
        let files = FileManager.default
        let work = Workspace.downloadDirectory(for: UUID(), in: folder)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let original = folder.appendingPathComponent("video.mkv")
        let plan = MuxPlan(input: .segments(count: 1, video: true, audio: false), fileExtension: "mkv", outputReady: true)
        let output = plan.output(in: work)
        let media = Data("finished media".utf8)
        try media.write(to: output)
        _ = try MediaPublication.stage(output, in: work, to: original)
        try media.write(to: original)
        try files.removeItem(at: output)
        XCTAssertNil(MediaPublication.recover(in: work, to: folder))
        let saved = try await MediaDownloader.finishMix(plan, ffmpeg: nil, in: work, name: "video", folder: folder)
        XCTAssertEqual(saved.lastPathComponent, "video (2).mkv")
        XCTAssertEqual(try Data(contentsOf: original), media)
        XCTAssertEqual(try Data(contentsOf: saved), media)
        XCTAssertFalse(files.fileExists(atPath: work.path))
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
        XCTAssertEqual(model.queue.first?.state, .completed)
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

        let signed = try WBISign.parameters(
            ["foo": "114", "bar": "514", "baz": "1919810"],
            imageURL: "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png",
            subURL: "https://i0.hdslb.com/bfs/wbi/9392db7c331e4d0b50ce9d8c48d5b168.png",
            time: 1702204169
        )
        XCTAssertEqual(signed["w_rid"], "dec3c784d374f1ef5f7a6ff633c23dde")
    }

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
            if case .receiving(_, _, let metrics) = progress { updates.yield(metrics) }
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
        let transfer = Task {
            try await downloader.save(.segments([[slowURL]]), as: "cancelled", to: output,
                                      jobID: jobID, interruption: interruption) { _ in }
        }
        let submitted = root.appendingPathComponent("submitted")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: submitted.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: submitted.path))
        interruption.setPaused(true)
        transfer.cancel()
        do {
            _ = try await transfer.value
            XCTFail("Paused download should stop the local operation")
        } catch is CancellationError {}
        let gid = try Data(contentsOf: submitted)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("paused")), gid)
        let work = downloader.workDirectory(for: jobID)
        XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent("segment-0.media.aria2-gid")), gid)
        let freshClient = try Aria2Client(settings, configuration: configuration, pollInterval: .milliseconds(20))
        let restarted = MediaDownloader(ffmpeg: ffmpeg, tempDirectory: root, aria2: freshClient)
        let freshURL = try XCTUnwrap(URL(string: "https://media.invalid/slow?fresh=1"))
        let resumed = Task {
            try await restarted.save(.segments([[freshURL]]), as: "cancelled", to: output, jobID: jobID) { _ in }
        }
        let unpaused = root.appendingPathComponent("unpaused")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: unpaused.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(try Data(contentsOf: unpaused), gid)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("changed")), gid)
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

    func testPreferencesRoundTripAndNaming() throws {
        var options = DownloadPreferences()
        XCTAssertEqual(options.quality, .ultraHD)
        XCTAssertEqual(options.codec, .avc)
        XCTAssertEqual(options.audioQuality, .high)
        XCTAssertEqual(options.videoContainer, .mkv)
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
            if case .receiving(_, _, let metrics) = progress { updates.yield(metrics) }
        }
        updates.finish()
        var completedStreams = Set<Int64>()
        for await sample in samples where sample.fraction == 1 {
            XCTAssertGreaterThan(sample.bytesPerSecond ?? 0, 0)
            completedStreams.insert(sample.receivedBytes)
        }
        for file in ["video.mp4", "audio.m4a"] {
            let count = try Data(contentsOf: work.appendingPathComponent(file)).count
            XCTAssertTrue(completedStreams.contains(Int64(count)))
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

private var testTemp: URL {
    let source = URL(fileURLWithPath: #filePath)
    let package = source.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let root = package.deletingLastPathComponent().deletingLastPathComponent()
    return root.appendingPathComponent("tmp", isDirectory: true)
}

private final class BiliFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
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
        case "/x/web-interface/nav":
            json(#"{"code":-101,"data":{"wbi_img":{"img_url":"https://i0.hdslb.com/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/9392db7c331e4d0b50ce9d8c48d5b168.png"}}}"#)
        case "/x/web-interface/wbi/view" where request.value(forHTTPHeaderField: "User-Agent") == "DownKyiQueueFixture":
            json(#"{"code":0,"data":{"aid":170001,"bvid":"BV17x411w7KC","title":"队列视频","pages":[{"cid":201,"page":1,"part":"一"},{"cid":202,"page":2,"part":"二"},{"cid":203,"page":3,"part":"三"}]}}"#)
        case "/x/player/wbi/playurl" where request.value(forHTTPHeaderField: "User-Agent") == "DownKyiQueueFixture":
            // Keep the job in flight until its request is cancelled.
            return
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
        case "/caption-zh.json", "/caption-en.json":
            let initial = request.value(forHTTPHeaderField: "User-Agent") == "DownKyiMultiSubtitle-initial"
            if (url.path == "/caption-zh.json") == initial {
                json(#"{"body":[{"from":1.25,"to":2,"content":"Subtitle"}]}"#)
            } else {
                respond(Data("unavailable".utf8), type: "text/plain", status: 503)
            }
        case "/subtitles.json":
            json(#"{"body":[{"from":1.25,"to":2,"content":"字幕示例"}]}"#)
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
        default:
            if url.host == "media.invalid" {
                if url.lastPathComponent == "slow" { return }
                let fixture = testTemp.appendingPathComponent(url.path)
                if let data = try? Data(contentsOf: fixture) {
                    if url.lastPathComponent == "interrupt.mp4" {
                        let split = data.count / 2
                        let etag = "\"interrupted\""
                        if let range = request.value(forHTTPHeaderField: "Range") {
                            XCTAssertEqual(range, "bytes=\(split)-")
                            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Range"), etag)
                            respond(data.dropFirst(split), type: "video/mp4", status: 206,
                                    extra: ["Content-Range": "bytes \(split)-\(data.count - 1)/\(data.count)", "ETag": etag])
                        } else {
                            respond(data.prefix(split), type: "video/mp4", status: 200,
                                    extra: ["Content-Length": String(data.count), "ETag": etag])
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

    private func respond(_ data: Data, type: String, status: Int, extra: [String: String] = [:]) {
        let headers = ["Content-Type": type, "Content-Length": String(data.count)]
            .merging(extra) { _, replacement in replacement }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class AriaFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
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
            XCTAssertEqual(options["user-agent"], BilibiliClient.userAgent)
            XCTAssertEqual(options["max-download-limit"], "256K")
            if urls == ["https://media.invalid/slow"] {
                try Data("waiting".utf8).write(to: state)
                try Data(gid.utf8).write(to: root.appendingPathComponent("submitted"))
            } else {
                XCTAssertEqual(urls, ["https://media.invalid/sample.mp4", "https://backup.invalid/sample.mp4"])
                let data = try Data(contentsOf: root.appendingPathComponent("sample.mp4"))
                try data.write(to: file)
                try Data(String(data.count).utf8).write(to: state)
            }
            return gid
        case "aria2.tellStatus":
            let gid = try XCTUnwrap(arguments.first as? String)
            let state = root.appendingPathComponent("state-" + gid)
            let text = String(decoding: try Data(contentsOf: state), as: UTF8.self)
            return text == "waiting" || text == "paused" ? ["status": text]
                : ["status": "complete", "totalLength": text, "completedLength": text, "downloadSpeed": "1250000"]
        case "aria2.forcePause":
            let gid = try XCTUnwrap(arguments.first as? String)
            try Data("paused".utf8).write(to: root.appendingPathComponent("state-" + gid))
            try Data(gid.utf8).write(to: root.appendingPathComponent("paused"))
            return gid
        case "aria2.getUris":
            return [["uri": "https://media.invalid/slow"]]
        case "aria2.changeUri":
            let gid = try XCTUnwrap(arguments.first as? String)
            XCTAssertEqual(arguments.last as? [String], ["https://media.invalid/slow?fresh=1"])
            try Data(gid.utf8).write(to: root.appendingPathComponent("changed"))
            return [1, 1]
        case "aria2.unpause":
            let gid = try XCTUnwrap(arguments.first as? String)
            try Data("waiting".utf8).write(to: root.appendingPathComponent("state-" + gid))
            try Data(gid.utf8).write(to: root.appendingPathComponent("unpaused"))
            return gid
        case "aria2.forceRemove":
            let gid = try XCTUnwrap(arguments.first as? String)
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
