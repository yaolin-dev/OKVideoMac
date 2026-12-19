import AppKit
import SwiftUI
import QuartzCore
import XCTest
import OKVideoCore
import OKVideoPersistence
@testable import OKVideoMac

/// Uses the real resolver, AppState, libmpv/render surface and isolated SQLite.
/// Only the content provider and HTTP server are deterministic local fixtures.
@MainActor final class PlaybackMediaJourneyTests: XCTestCase {
    private lazy var visualRoot: URL = {
        let base = ProcessInfo.processInfo.environment["OKVIDEO_SUBTITLE_VISUAL_OUTPUT"]
            .map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("journey-\(UUID())", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return root
    }()
    private struct Surface: View {
        @ObservedObject var state: AppState
        var body: some View {
            ZStack {
                Color.black
                if state.isPlayerPresented, state.isPlayerRenderSurfaceMountEnabled, let player = state.embeddedPlayer {
                    MPVRenderView(player: player, onError: { state.reportPlayerRenderError($0) },
                        onSurfaceReady: { state.playerRenderSurfaceDidBecomeReady($0) },
                        onSurfaceUnavailable: { state.playerRenderSurfaceDidBecomeUnavailable($0) },
                        pictureInPicture: state.pictureInPicture).id(player.renderOwnerID)
                }
                PlayerView(playerSnapshotState: state.playerSnapshotState, onWindowChromeRestored: {}).environmentObject(state)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                // The isolated window does not own the app scene's menu bar.
                // Mount its production command to test the same Space binding.
                PlaybackPlayPauseCommand(state: state)
                    .frame(width: 0, height: 0).clipped().accessibilityHidden(true)
            }
        }
    }
    private struct Provider: SiteProvider {
        let site = SiteConfiguration(key: "media-journey", name: "Local media fixture", type: 1, api: "http://127.0.0.1")
        var capability: SiteCapability = .standardJSON
        func home() async throws -> SiteHome { SiteHome(categories: [], recommendations: []) }
        func category(id: String, page: Int, filters: [String: String]) async throws -> VideoPage { VideoPage(items: [], pagination: Pagination(page: 1, pageCount: 1)) }
        func search(keyword: String, page: Int, quick: Bool) async throws -> VideoPage { try await category(id: keyword, page: page, filters: [:]) }
        func detail(id: String) async throws -> VideoDetail { throw AppError.site("unused fixture detail") }
        func player(flag: String, episodeURL: String) async throws -> SitePlaybackResult {
            SitePlaybackResult(url: episodeURL, needsParsing: false, flag: flag,
                format: capability == .javaDexSpider ? "video/mp4" : nil,
                validationPolicy: .playerAuthoritative)
        }
    }
    private func wait(_ label: String, seconds: TimeInterval = 15, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        throw NSError(domain: "MediaJourney", code: 1, userInfo: [NSLocalizedDescriptionKey: label])
    }
    private func fixture(provider: Provider = Provider()) async throws -> (AppState, AppEnvironment, NSWindow, String) {
        let base = try XCTUnwrap(ProcessInfo.processInfo.environment["OKVIDEO_JOURNEY_HTTP"])
        XCTAssertTrue(base.hasPrefix("http://127.0.0.1:"))
        let environment = try AppEnvironment.live(), state = AppState(environment: environment)
        let record = StoredConfiguration(name: "Media journey", sourceKind: .pasted, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: record, provider: provider, home: SiteHome(categories: [], recommendations: []))
        state.startPlaybackEventsForTesting()
        await state.setPlayerVolume(0)
        let host = NSHostingView(rootView: Surface(state: state))
        let window = NSWindow(contentRect: .init(x: 100, y: 100, width: 900, height: 540), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        NSApp.setActivationPolicy(.regular); NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        state.setPlayerWindowKey(true)
        for _ in 0..<300 where !window.isKeyWindow {
            NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(nanoseconds: 180_000_000)
        }
        guard window.isKeyWindow else {
            let detail = "Native window prerequisite: active=\(NSApp.isActive), hidden=\(NSApp.isHidden), visible=\(window.isVisible), canKey=\(window.canBecomeKey), modal=\(NSApp.modalWindow != nil)"
            await state.shutdown(); window.contentView = nil; window.close()
            throw NSError(domain: "MediaJourneyDesktop", code: 1, userInfo: [NSLocalizedDescriptionKey: detail])
        }
        return (state, environment, window, base)
    }
    /// Synthetic mouseMoved events do not reliably enter AppKit tracking areas.
    /// Use the same first click on the video that a person can use to reveal
    /// controls, and wait for the fade before targeting a button or timeline.
    private func revealForPointerInteraction(_ window: NSWindow) async throws {
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        let host = try XCTUnwrap(window.contentView)
        let point = host.convert(.init(x: host.bounds.midX, y: host.bounds.midY), to: nil)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
        try await Task.sleep(nanoseconds: 250_000_000)
        print("JOURNEY_POINTER_READY active=\(NSApp.isActive) key=\(window.isKeyWindow)")
    }

    private func content(_ base: String, prefix: String = "") -> (VideoDetail, PlaySource) {
        let source = PlaySource(name: "Fixture", episodes: (1...3).map {
            PlayEpisode(name: "E\($0).mp3", url: base + prefix + "/seek/manifest.mpd?episode=\($0)")
        })
        return (VideoDetail(summary: VideoSummary(siteKey: "media-journey", siteName: "Fixture", videoID: "journey", title: "Journey", categoryName: "电视剧"), playSources: [source]), source)
    }
    private func cleanup(_ state: AppState, _ environment: AppEnvironment, _ window: NSWindow) async {
        await state.closePlayer(); await state.shutdown()
        window.contentView = nil; window.close()
    }


    func testSeekReopensTheVerifiedMediaSessionAndPreservesPause() async throws {
        guard let address = ProcessInfo.processInfo.environment["OKVIDEO_DEFERRED_SEEK_FIXTURE"] else {
            throw XCTSkip("Requires the deferred-range media fixture")
        }
        let provider = Provider(capability: .javaDexSpider)
        let (state, environment, window, _) = try await fixture(provider: provider)
        do {
            let source = PlaySource(name: "Fixture", episodes: [.init(name: "Movie", url: address)])
            let detail = VideoDetail(summary: .init(siteKey: provider.site.key, siteName: provider.site.name,
                videoID: "deferred", title: "Fixture"), playSources: [source])
            await state.startPlayback(detail: detail, source: source, episode: source.episodes[0])
            try await wait("Sequential playback is eligible for a range recheck", seconds: 40) {
                state.hasCurrentPlaybackStarted && state.playerSnapshot.canVerifySeekRange
                    && state.playerSnapshot.isSeekable == false && state.playerSnapshot.position > 0
            }
            let prepared = try XCTUnwrap(state.preparedMediaForRecoveryForTesting?.url)
            await state.togglePlayPause()
            try await wait("Paused before verifying the range") { state.playerSnapshot.status == .paused }
            await state.seek(to: 14)
            try await wait("Same media is seekable at the paused target", seconds: 30) {
                state.playerSnapshot.isSeekable == true && state.playerSnapshot.status == .paused
                    && abs(state.playerSnapshot.position - 14) < 2
            }
            XCTAssertEqual(state.preparedMediaForRecoveryForTesting?.url, prepared)
            let pausedPosition = state.playerSnapshot.position
            try await Task.sleep(nanoseconds: 1_500_000_000)
            XCTAssertEqual(state.playerSnapshot.status, .paused)
            XCTAssertEqual(state.playerSnapshot.position, pausedPosition, accuracy: 0.1,
                "Range reopening must not autoplay while the host restores tracks")
            await state.togglePlayPause()
            try await wait("Video continues after the verified seek") { state.playerSnapshot.position > 15 }
            await state.closePlayer()
            let history = try await environment.database.history()
            let saved = try XCTUnwrap(history.first { $0.position >= 15 })
            // The next load gets a fresh, unverified bridge session. Resume
            // must request range capability before libmpv opens that session.
            await state.startPlayback(detail: detail, source: source, episode: source.episodes[0],
                origin: .history(saved), selectionRequest: .restoredEpisode)
            try await wait("Fresh bridge session resumes the actual saved position", seconds: 40) {
                state.hasCurrentPlaybackStarted && state.playerSnapshot.isSeekable == true
                    && state.playerSnapshot.position >= saved.position - 1
                    && state.playerSnapshot.position < saved.position + 8
            }
            await state.seek(to: 6)
            try await wait("Resumed session can seek backwards") {
                !state.playerSnapshot.isSeeking && state.playerSnapshot.position >= 5
                    && state.playerSnapshot.position < 10
            }
        } catch {
            await cleanup(state, environment, window)
            throw error
        }
        await cleanup(state, environment, window)
    }

    func testEmptyAddressRetryUsesOriginalFileAndSwitchRejectsStaleSelection() async throws {
        let env = try AppEnvironment.live(), state = AppState(environment: env)
        let provider = EmptyAddressProvider()
        let config = StoredConfiguration(name: "Stream fixture", sourceKind: .pasted, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: config, provider: provider, home: SiteHome(categories: [], recommendations: []))
        let first = PlaySource(name: "First", episodes: [.init(name: "Edition A", url: "ref-a")])
        let second = PlaySource(name: "Second", episodes: [.init(name: "Edition B", url: "ref-b"), .init(name: "Edition C", url: "ref-c")])
        let detail = VideoDetail(summary: .init(siteKey: provider.site.key, siteName: provider.site.name,
            videoID: "fixture", title: "Fixture"), playSources: [first, second])
        await state.startPlayback(detail: detail, source: first, episode: first.episodes[0])
        XCTAssertTrue(state.hasEmptyPlaybackAddress)
        XCTAssertTrue(state.canRetryCurrentPlayback)
        XCTAssertEqual(state.emptyAddressAlternateSources, [second])
        let initial = state.playbackPresentationID
        await state.retryCurrentPlayback()
        XCTAssertEqual(provider.calls, ["First/ref-a", "First/ref-a"])
        let retry = state.playbackPresentationID
        XCTAssertNotEqual(initial, retry)
        await state.switchEmptyAddressSource(second, episode: second.episodes[1], requestID: initial)
        XCTAssertEqual(provider.calls.count, 2)
        await state.switchEmptyAddressSource(second, episode: second.episodes[1], requestID: retry)
        XCTAssertEqual(provider.calls, ["First/ref-a", "First/ref-a", "Second/ref-c"])
        await state.closePlayer(); XCTAssertFalse(state.hasEmptyPlaybackAddress)
        await state.shutdown()
    }

    func testManualBridgeRetryRefreshesOnlyTheOriginalFileAndRejectsAnAmbiguousEdition() async throws {
        let env = try AppEnvironment.live(), state = AppState(environment: env)
        let provider = EmptyAddressProvider(capability: .javaDexSpider)
        let config = StoredConfiguration(name: "Retry fixture", sourceKind: .pasted, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: config, provider: provider, home: SiteHome(categories: [], recommendations: []))
        let old = PlaySource(name: "Original", episodes: [.init(name: "Edition", url: "expired-locator")])
        let detail = VideoDetail(summary: .init(siteKey: provider.site.key, siteName: provider.site.name,
            videoID: "returned-id", title: "Fixture"), playSources: [old], detailRequestID: "requested-id")
        var fresh = detail
        fresh.playSources = [.init(name: old.name, episodes: [.init(name: "Edition", url: "fresh-locator")])]
        provider.currentDetail = fresh
        await state.startPlayback(detail: detail, source: old, episode: old.episodes[0])
        XCTAssertTrue(provider.detailRequests.isEmpty)
        await state.retryCurrentPlayback()
        XCTAssertEqual(provider.detailRequests, ["requested-id"])
        XCTAssertEqual(provider.calls, ["Original/expired-locator", "Original/fresh-locator"])
        fresh.playSources[0].episodes = [.init(name: "Edition", url: "next-a"), .init(name: "Edition", url: "next-b")]
        provider.currentDetail = fresh
        await state.retryCurrentPlayback()
        XCTAssertEqual(provider.calls.count, 2)
        XCTAssertEqual(provider.detailRequests, ["requested-id", "requested-id"])
        await state.closePlayer()
        await state.shutdown()
    }

    func testRetryIdentifiedFileWhenItDisappearsFromTheCatalog() async throws {
        let env = try AppEnvironment.live(), state = AppState(environment: env)
        let provider = EmptyAddressProvider(capability: .javaDexSpider)
        let config = StoredConfiguration(name: "Selection fixture", sourceKind: .pasted, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: config, provider: provider, home: SiteHome(categories: [], recommendations: []))
        let file = OriginalMediaResource(provider: "quark", shareID: "fixture", fileID: "original", provenance: "provider-metadata")
        let original = PlayEpisode(name: "Feature", url: "selected-episode", originalResource: file)
        let route = PlaySource(name: "Original", episodes: [original])
        let detail = VideoDetail(summary: .init(siteKey: provider.site.key, siteName: provider.site.name,
            videoID: "feature", title: "Fixture"), playSources: [route])
        var otherFile = file
        otherFile.fileID = "another-edition"
        let replacement = PlayEpisode(name: original.name, url: "different-episode", originalResource: otherFile)
        var latest = detail
        latest.playSources = [PlaySource(name: route.name, episodes: [replacement])]
        provider.currentDetail = latest
        await state.startPlayback(detail: detail, source: route, episode: original)
        await state.retryCurrentPlayback()
        XCTAssertEqual(provider.calls, ["Original/selected-episode", "Original/selected-episode"])
        XCTAssertTrue(provider.detailRequests.isEmpty)
        XCTAssertTrue(state.hasEmptyPlaybackAddress)
        await state.retryCurrentPlayback()
        XCTAssertEqual(provider.detailRequests, ["feature"])
        XCTAssertEqual(provider.calls.count, 2)
        latest.playSources[0].episodes = [PlayEpisode(name: original.name, url: "rotated-episode", originalResource: file)]
        provider.currentDetail = latest
        await state.retryCurrentPlayback()
        XCTAssertEqual(provider.calls.last, "Original/rotated-episode")
        await state.retryCurrentPlayback()
        XCTAssertEqual(Array(provider.calls.suffix(2)), ["Original/rotated-episode", "Original/rotated-episode"])
        XCTAssertEqual(provider.detailRequests.count, 2)
        await state.closePlayer()
        await state.shutdown()
    }

    func testRetryAfterEmptyAddressStartsTheSelectedMedia() async throws {
        let (state, environment, window, base) = try await fixture()
        do {
            let provider = EmptyAddressProvider(capability: .javaDexSpider)
            provider.recoveredMedia = base + "/legacy.mp4"
            let config = StoredConfiguration(name: "Retry fixture", sourceKind: .pasted, rawData: Data("{}".utf8))
            state.seedCategoryHomeForTesting(record: config, provider: provider, home: SiteHome(categories: [], recommendations: []))
            let file = OriginalMediaResource(provider: "quark", shareID: "fixture", fileID: "original", provenance: "provider-metadata")
            let episode = PlayEpisode(name: "Feature", url: "selected-episode", originalResource: file)
            let route = PlaySource(name: "Original", episodes: [episode])
            let detail = VideoDetail(summary: .init(siteKey: provider.site.key, siteName: provider.site.name,
                videoID: "feature", title: "Fixture"), playSources: [route])
            await state.startPlayback(detail: detail, source: route, episode: episode)
            XCTAssertTrue(state.hasEmptyPlaybackAddress)
            await state.retryCurrentPlayback()
            try await wait("The selected media starts after retry") {
                state.hasCurrentPlaybackStarted && state.playerSnapshot.position > 0.3
            }
            XCTAssertEqual(provider.calls, ["Original/selected-episode", "Original/selected-episode"])
            XCTAssertTrue(provider.detailRequests.isEmpty)
            XCTAssertFalse(state.hasEmptyPlaybackAddress)
            await cleanup(state, environment, window)
        } catch {
            await cleanup(state, environment, window)
            throw error
        }
    }

    func testReopenOriginalFileUsesTheLocatorFromTheFreshDetailOnce() async throws {
        let environment = try AppEnvironment.live(), state = AppState(environment: environment)
        let provider = EmptyAddressProvider(capability: .javaDexSpider)
        let config = StoredConfiguration(name: "History fixture", sourceKind: .pasted, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: config, provider: provider, home: try await provider.home())
        let file = OriginalMediaResource(provider: "quark", shareID: "fixture", fileID: "original", provenance: "provider-metadata")
        let episode = PlayEpisode(name: "Feature", url: "fresh-episode", originalResource: file)
        let route = PlaySource(name: "Original", episodes: [episode])
        provider.currentDetail = VideoDetail(summary: .init(siteKey: provider.site.key, siteName: provider.site.name,
            videoID: "feature", title: "Fixture"), playSources: [route])
        let saved = HistoryRecord(configurationID: config.id, siteKey: provider.site.key, videoID: "feature",
            title: "Fixture", sourceName: route.name, episodeName: episode.name,
            playbackReference: .init(sourceIdentity: "line", resourceIdentity: "file", originalResource: file),
            position: 0, duration: 0)
        state.requestHistoryPlayback(saved)
        try await wait("Restore completes") { state.historyPlaybackLoadingID == nil }
        XCTAssertEqual(provider.detailRequests, ["feature"])
        XCTAssertEqual(provider.calls, ["Original/fresh-episode"])
        XCTAssertTrue(state.hasEmptyPlaybackAddress)
        await state.retryCurrentPlayback()
        XCTAssertEqual(provider.detailRequests, ["feature"])
        XCTAssertEqual(provider.calls, ["Original/fresh-episode", "Original/fresh-episode"])
        await state.closePlayer()
        await state.shutdown()
    }

    func testFailedHistoryChoiceCanRetryAndDeduplicatesOnlyWhileLoading() async throws {
        let environment = try AppEnvironment.live(), state = AppState(environment: environment)
        let provider = EmptyAddressProvider(capability: .javaDexSpider)
        provider.playerFailure = AppError.site("Synthetic media gateway failure")
        let config = StoredConfiguration(name: "History retry fixture", sourceKind: .pasted, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: config, provider: provider, home: try await provider.home())
        let episode = PlayEpisode(name: "Feature.mp4", url: "selected-file")
        let source = PlaySource(name: "Original", episodes: [episode])
        provider.currentDetail = VideoDetail(summary: .init(siteKey: provider.site.key, siteName: provider.site.name,
            videoID: "feature", title: "Fixture"), playSources: [source])
        let saved = HistoryRecord(configurationID: config.id, siteKey: provider.site.key, videoID: "feature",
            title: "Fixture", sourceName: source.name, episodeName: episode.name, position: 30, duration: 300)
        state.requestHistoryPlayback(saved)
        try await wait("History offers the unverified file for confirmation") { state.hasHistoryPlaybackChoices }
        let firstRequest = try XCTUnwrap(state.playerWindowCommand?.requestID)
        state.chooseHistoryPlayback(try XCTUnwrap(state.historyPlaybackChoices.first?.id))
        try await wait("Selected file fails") { state.canRetryHistoryPlayback }
        XCTAssertNil(state.historyPlaybackLoadingID, "A completed failed choice must release its loading ownership")
        XCTAssertEqual(provider.calls, ["Original/selected-file"])
        let detailsBeforeRetry = provider.detailRequests
        state.retryHistoryPlayback()
        let retryRequest = try XCTUnwrap(state.playerWindowCommand?.requestID)
        XCTAssertNotEqual(retryRequest, firstRequest, "Retry must start a fresh restore instead of focusing the failed request")
        state.retryHistoryPlayback()
        XCTAssertEqual(state.playerWindowCommand?.requestID, retryRequest, "A repeated click must not create concurrent restores")
        try await wait("Retry refreshes the original detail and offers a choice") { state.hasHistoryPlaybackChoices }
        XCTAssertEqual(provider.detailRequests, detailsBeforeRetry + ["feature"], "Retry must refresh once despite repeated clicks")
        state.chooseHistoryPlayback(try XCTUnwrap(state.historyPlaybackChoices.first?.id))
        try await wait("The same confirmed file is requested again") { provider.calls.count == 2 && state.canRetryHistoryPlayback }
        XCTAssertEqual(provider.calls, ["Original/selected-file", "Original/selected-file"])
        XCTAssertNil(state.historyPlaybackLoadingID)
        await state.closePlayer()
        await state.shutdown()
    }

    private final class EmptyAddressProvider: SiteProvider {
        let site = SiteConfiguration(key: "empty-address", name: "Fixture", type: 1, api: "fixture")
        let capability: SiteCapability
        init(capability: SiteCapability = .standardJSON) { self.capability = capability }
        var currentDetail: VideoDetail?
        var recoveredMedia: String?
        var playerFailure: Error?
        var detailRequests: [String] = []
        var calls: [String] = []
        func home() async throws -> SiteHome { .init(categories: [], recommendations: []) }
        func category(id: String, page: Int, filters: [String: String]) async throws -> VideoPage { .init(items: [], pagination: .init(page: 1, pageCount: 1)) }
        func search(keyword: String, page: Int, quick: Bool) async throws -> VideoPage { try await category(id: keyword, page: page, filters: [:]) }
        func detail(id: String) async throws -> VideoDetail {
            detailRequests.append(id)
            guard let currentDetail else { throw AppError.site("Unexpected detail lookup") }
            return currentDetail
        }
        func player(flag: String, episodeURL: String) async throws -> SitePlaybackResult {
            calls.append("\(flag)/\(episodeURL)")
            if let playerFailure { throw playerFailure }
            if calls.count == 2, let recoveredMedia {
                return SitePlaybackResult(url: recoveredMedia, needsParsing: false, flag: flag, validationPolicy: .playerAuthoritative)
            }
            throw ProviderPlaybackError.emptyAddress
        }
    }

    private final class RecoveryProvider: SiteProvider {
        let site = SiteConfiguration(key: "recovery-fixture", name: "Recovery fixture", type: 1, api: "http://127.0.0.1")
        let capability: SiteCapability = .standardJSON
        let url: String, reference: PlaybackResourceReference
        var refreshes = 0
        init(url: String, configuration: UUID) {
            self.url = url
            reference = .init(configurationIdentity: configuration.uuidString.lowercased(), siteIdentity: site.key,
                providerKind: "synthetic-recovery", providerVersion: 1, stableResourceLocator: "episode-1",
                sourceIdentity: "source-1", episodeIdentity: "episode-1", stability: .providerReplay)
        }
        func home() async throws -> SiteHome { .init(categories: [], recommendations: []) }
        func category(id: String, page: Int, filters: [String: String]) async throws -> VideoPage { .init(items: [], pagination: .init(page: 1, pageCount: 1)) }
        func search(keyword: String, page: Int, quick: Bool) async throws -> VideoPage { try await category(id: keyword, page: page, filters: [:]) }
        func detail(id: String) async throws -> VideoDetail { throw AppError.site("Not needed") }
        func player(flag: String, episodeURL: String) async throws -> SitePlaybackResult {
            .init(url: url, needsParsing: false, flag: flag, validationPolicy: .playerAuthoritative, resourceReference: reference)
        }
        func acceptsPlaybackResourceReference(_ value: PlaybackResourceReference) -> Bool { value == reference }
        func refreshPlayback(_ request: PlaybackRefreshRequest) async throws -> RefreshedSitePlayback {
            guard request.providerResourceReference == reference else { throw AppError.site("Wrong recovery resource") }
            refreshes += 1
            let source = PlaySource(name: "Fixture", episodes: [.init(name: "Episode", url: "episode-1")])
            let detail = VideoDetail(summary: .init(siteKey: site.key, siteName: "Fixture", videoID: "fixture", title: "Fixture"), playSources: [source])
            return .init(detail: detail, source: source, episode: source.episodes[0],
                playbackResult: try await player(flag: source.name, episodeURL: source.episodes[0].url))
        }
    }
    private func recoveryBridgeMedia(_ base: String, file: String) async throws -> String {
        let client = URLSessionHTTPClient.isolatedLoopback()
        func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
            let result = try await client.send(.init(url: URL(string: "http://127.0.0.1:19978" + path)!, method: .post,
                headers: ["Content-Type": "application/json"], body: try JSONSerialization.data(withJSONObject: body), retryPolicy: .none))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: result.body) as? [String: Any])
        }
        let token = try await post("/v1/source-network", ["configurationID": UUID().uuidString,
            "hosts": ["fixture.invalid=10.0.2.2"], "networkPolicy": ["headers": [["host": "fixture.invalid", "header": ["X-Captured": "fixture"]]]]])
        let port = try XCTUnwrap(URL(string: base)?.port)
        let value = try await post("/v1/media-network", ["url": "http://fixture.invalid:\(port)/" + file,
            "headers": [:], "sourceNetworkToken": try XCTUnwrap(token["token"] as? String),
            "policy": Data(#"{"version":1,"enabled":false}"#.utf8).base64EncodedString()])
        return "http://127.0.0.1:19978" + (try XCTUnwrap(value["path"] as? String))
    }
    func testRealBridgeRecoveryRetainsPositionPauseTracksAndSpeed() async throws {
        for code in [503, 403] {
            let (state, environment, window, base) = try await fixture()
            do {
                let url = try await recoveryBridgeMedia(base, file: code == 503 ? "legacy.mp4" : "legacy.mkv")
                let record = StoredConfiguration(name: "Recovery fixture", sourceKind: .pasted, rawData: Data("{}".utf8))
                let provider = RecoveryProvider(url: url, configuration: record.id)
                state.seedCategoryHomeForTesting(record: record, provider: provider, home: try await provider.home())
                let source = PlaySource(name: "Fixture", episodes: [.init(name: "Episode", url: "episode-1")])
                let detail = VideoDetail(summary: .init(siteKey: provider.site.key, siteName: "Fixture", videoID: "fixture", title: "Fixture"), playSources: [source])
                await state.startPlayback(detail: detail, source: source, episode: source.episodes[0])
                try await wait("Decoded original bridge stream") { state.hasCurrentPlaybackStarted && state.playerSnapshot.position > 0.4 }
                await state.seek(to: 4)
                try await wait("Confirmed seek before failure") { abs(state.playerSnapshot.position - 4) < 1 && !state.playerSnapshot.isSeeking }
                await state.togglePlayPause()
                try await wait("Paused checkpoint") { state.playerSnapshot.status == .paused }
                await state.setPlayerSpeed(1.5)
                try await wait("Speed checkpoint") { abs(state.playerSnapshot.speed - 1.5) < 0.01 }
                let position = state.playerSnapshot.position
                let oldAudio = state.playerSnapshot.tracks.first { $0.type == .audio && $0.isSelected }
                let prepared = try XCTUnwrap(state.preparedMediaForRecoveryForTesting)
                var fail = URLRequest(url: URL(string: base + "/control/fail-next/\(code)")!); fail.httpMethod = "POST"
                _ = try await URLSession.shared.data(for: fail)
                var range = URLRequest(url: prepared.url); range.setValue("bytes=0-1", forHTTPHeaderField: "Range")
                let (_, failed) = try await URLSession.shared.data(for: range)
                XCTAssertEqual((failed as? HTTPURLResponse)?.statusCode, code)
                // Inject only the native end-file notification. Failure evidence,
                // recovery decisions, media requests, decoder and render surface
                // are the production paths using the real original engine.
                state.failLongRecoveryForTesting()
                try await wait("Recovery finishes at decoded paused checkpoint", seconds: 35) {
                    !state.longRecoveryPendingForTesting && state.playerSnapshot.status == .paused
                        && abs(state.playerSnapshot.position - position) < 0.5 && state.playerSnapshot.videoWidth > 0
                }
                XCTAssertEqual(state.playbackResolutionState, .playing)
                XCTAssertEqual(provider.refreshes, code == 403 ? 1 : 0)
                XCTAssertEqual(state.playerSnapshot.speed, 1.5, accuracy: 0.01)
                XCTAssertEqual(state.playerSnapshot.tracks.first { $0.type == .audio && $0.isSelected }?.language, oldAudio?.language)
                await state.togglePlayPause()
                try await wait("Restored decoder advances") { state.playerSnapshot.position > position + 0.4 }
                await cleanup(state, environment, window)
            } catch { await cleanup(state, environment, window); throw error }
        }
    }

    private struct PushProvider: SiteProvider {
        let site = SiteConfiguration(key: "push_agent", name: "Synthetic push receiver", type: 1, api: "http://127.0.0.1")
        let capability: SiteCapability = .standardJSON
        let base: String
        func home() async throws -> SiteHome { SiteHome(categories: [], recommendations: []) }
        func category(id: String, page: Int, filters: [String: String]) async throws -> VideoPage { VideoPage(items: [], pagination: Pagination(page: 1, pageCount: 1)) }
        func search(keyword: String, page: Int, quick: Bool) async throws -> VideoPage { try await category(id: keyword, page: page, filters: [:]) }
        func detail(id: String) async throws -> VideoDetail {
            guard id == "https://share.fixture.invalid/opaque" else { throw AppError.site("Unexpected share input") }
            try await Task.sleep(nanoseconds: 80_000_000)
            return VideoDetail(summary: VideoSummary(siteKey: site.key, siteName: site.name, videoID: "resolved", title: "Push journey"),
                playSources: [PlaySource(name: "Fixture", episodes: [PlayEpisode(name: "Episode", url: base + "/legacy.mp4")])])
        }
        func player(flag: String, episodeURL: String) async throws -> SitePlaybackResult {
            SitePlaybackResult(url: episodeURL, needsParsing: false, flag: flag, validationPolicy: .playerAuthoritative)
        }
    }

    func testWebPlayerSDKControlsRealPlaybackAndIsolatesConfigurations() async throws {
        let (state, environment, window, base) = try await fixture()
        do {
            let site = try ConfigurationParser().parse(Data(#"{"sites":[{"key":"home","name":"Synthetic home","type":3,"api":"csp_Arbitrary","homePage":"https://home.fixture.invalid/page"}]}"#.utf8)).sites[0]
            let receiver = PushProvider(base: base)
            let record = StoredConfiguration(name: "SDK journey", sourceKind: .pasted, rawData: Data("{}".utf8))
            state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: site), home: SiteHome(categories: [], recommendations: []), additionalProviders: [receiver.site.key: receiver])
            let session = try state.makeWebHomeSession(XCTUnwrap(state.webHomeDescriptor))
            defer { session.close() }
            _ = try await session.invoke("pan.play", ["url": "https://share.fixture.invalid/opaque"])
            try await wait("SDK real player decodes") { state.hasCurrentPlaybackStarted && state.playerSnapshot.position > 0.6 }
            let status = try await session.invoke("player.status", [:]) as! [String: Any]
            let body = try XCTUnwrap(status["body"] as? [String: Any])
            XCTAssertEqual(body["state"] as? Int, 3)
            XCTAssertGreaterThan(body["position"] as? Int64 ?? 0, 400)
            XCTAssertEqual(body["url"] as? String, base + "/legacy.mp4")
            _ = try await session.invoke("player.control", ["action": "pause"])
            try await wait("SDK pauses native player") { state.playerSnapshot.status == .paused }
            _ = try await session.invoke("player.control", ["action": "pause"])
            XCTAssertEqual(state.playerSnapshot.status, .paused, "Repeated pause must not toggle to play")
            let paused = try await session.invoke("player.status", [:]) as! [String: Any]
            XCTAssertEqual((paused["body"] as? [String: Any])?["state"] as? Int, 2)
            _ = try await session.invoke("player.control", ["action": "play"])
            _ = try await session.invoke("player.control", ["action": "play"])
            try await wait("SDK resumes native player") { state.playerSnapshot.status == .playing }
            try await wait("Native timeline advances before replay") { state.playerSnapshot.position > 2 }
            _ = try await session.invoke("player.control", ["action": "replay"])
            try await wait("SDK replay produces a new decoded stream") { state.hasCurrentPlaybackStarted && state.playerSnapshot.position > 0.1 }
            XCTAssertLessThan(state.playerSnapshot.position, 1.5, "Replay starts at the beginning")
            for action in ["next", "prev"] {
                do { _ = try await session.invoke("player.control", ["action": action]); XCTFail("Single episode has no neighbor") }
                catch { XCTAssertTrue(error is AppError) }
            }
            let foreign = StoredConfiguration(name: "Other configuration", sourceKind: .pasted, rawData: Data("{}".utf8))
            state.seedCategoryHomeForTesting(record: foreign, provider: UnsupportedSiteProvider(site: site), home: SiteHome(categories: [], recommendations: []))
            let other = try state.makeWebHomeSession(XCTUnwrap(state.webHomeDescriptor)); defer { other.close() }
            let hidden = try await other.invoke("player.status", [:]) as! [String: Any]
            XCTAssertTrue((hidden["body"] as? [String: Any])?.isEmpty == true)
            do { _ = try await other.invoke("player.control", ["action": "stop"]); XCTFail("Another configuration cannot control this player") }
            catch { XCTAssertTrue(error is AppError) }
            state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: site), home: SiteHome(categories: [], recommendations: []), additionalProviders: [receiver.site.key: receiver])
            let restored = try state.makeWebHomeSession(XCTUnwrap(state.webHomeDescriptor)); defer { restored.close() }
            _ = try await restored.invoke("player.control", ["action": "stop"])
            let stopped = try await restored.invoke("player.status", [:]) as! [String: Any]
            XCTAssertTrue((stopped["body"] as? [String: Any])?.isEmpty == true)
            await cleanup(state, environment, window)
        } catch { await cleanup(state, environment, window); throw error }
    }

    func testWebPanHandoffDecodesAfterOriginatingSessionCloses() async throws {
        let (state, environment, window, base) = try await fixture()
        do {
            let site = try ConfigurationParser().parse(Data(#"{"sites":[{"key":"home","name":"Synthetic home","type":3,"api":"csp_Arbitrary","homePage":"https://home.fixture.invalid/page"}]}"#.utf8)).sites[0]
            let receiver = PushProvider(base: base)
            let record = StoredConfiguration(name: "Push journey", sourceKind: .pasted, rawData: Data("{}".utf8))
            state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: site), home: SiteHome(categories: [], recommendations: []), additionalProviders: [receiver.site.key: receiver])
            let session = try state.makeWebHomeSession(XCTUnwrap(state.webHomeDescriptor))
            _ = try await session.invoke("pan.play", ["url": "PuSh://https://share.fixture.invalid/opaque", "title": "Push journey"])
            session.close()
            try await wait("Push receiver resolves and the real player decodes after web disposal") {
                state.hasCurrentPlaybackStarted && state.playerSnapshot.position > 0.4
                    && state.playbackDiagnosticRecordsForTesting.last?.events.contains { $0.stage == .firstFrame } == true
            }
            XCTAssertEqual(state.selectedDetail?.summary.siteKey, "push_agent")
            let stages = try XCTUnwrap(state.playbackDiagnosticRecordsForTesting.last).events.map(\.stage)
            XCTAssertTrue(stages.contains(.firstFrame)); XCTAssertTrue(stages.contains(.resolved))
            await state.togglePlayPause()
            try await wait("Pause reaches native player after push handoff") { state.playerSnapshot.status == .paused }
            await state.closePlayer(); state.dismissDetail()
            XCTAssertFalse(state.isDetailPagePresented)
            await cleanup(state, environment, window)
        } catch { await cleanup(state, environment, window); throw error }
    }

    func testCompactPlayerActualRenderPreviews() async throws {
        let (state, environment, window, base) = try await fixture()
        let directory = visualRoot.appendingPathComponent("compact")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let source = PlaySource(name: "演示线路", episodes: (1...3).map {
                PlayEpisode(name: "第 \($0) 集.mp4", url: base + "/seek/manifest.mpd?episode=\($0)")
            })
            let detail = VideoDetail(summary: .init(siteKey: "media-journey", siteName: "Fixture",
                videoID: "compact-preview", title: "播放界面预览", categoryName: "电视剧"), playSources: [source])
            await state.startPlayback(detail: detail, source: source, episode: source.episodes[1])
            try await wait("Preview decodes real video") { state.hasCurrentPlaybackStarted && state.playerSnapshot.position > 0.2 }
            await state.togglePlayPause()
            try await wait("Preview pauses") { state.playerSnapshot.status == .paused }
            let host = try XCTUnwrap(window.contentView)
            func capture(_ name: String) async throws {
                // Capture the settled, visible controls as a user moving the
                // pointer over the player sees them, not an auto-hide frame.
                let move = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved,
                    location: .init(x: host.bounds.midX, y: host.bounds.midY), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
                NSApp.postEvent(move, atStart: false)
                try await Task.sleep(nanoseconds: 300_000_000)
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                CATransaction.flush()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: directory.appendingPathComponent(name + ".png"))
                let height = min(CGFloat(320), host.bounds.height)
                let lower = CGRect(x: 0, y: host.isFlipped ? host.bounds.height - height : 0,
                    width: host.bounds.width, height: height)
                let detail = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: lower))
                host.cacheDisplay(in: lower, to: detail)
                try XCTUnwrap(detail.representation(using: .png, properties: [:]))
                    .write(to: directory.appendingPathComponent(name + "-controls.png"))
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
            }
            for width in [1200.0, 2240.0] {
                window.setContentSize(.init(width: width, height: width * 9 / 16))
                state.seedPlaybackStatusForTesting(live: false,
                    snapshot: .init(status: .paused, position: 15, duration: 45))
                try await Task.sleep(nanoseconds: 200_000_000)
                try await capture("vod-\(Int(width))-normal")
                state.seedPlaybackStatusForTesting(live: false, snapshot: .init(status: .loading),
                    resolution: .restoringHistory, hasStarted: false,
                    choices: [.init(detail: detail, source: source, episode: source.episodes[1], requiresRelink: true)],
                    failure: "请选择原文件；播放及进度恢复成功前，原观看进度会一直保留。")
                try await Task.sleep(nanoseconds: 200_000_000)
                try await capture("vod-\(Int(width))-recovery")
                state.seedPlaybackStatusForTesting(live: true, snapshot: .init(status: .playing, position: 15))
                try await Task.sleep(nanoseconds: 200_000_000)
                try await capture("live-\(Int(width))-normal")
                state.seedPlaybackStatusForTesting(live: true,
                    snapshot: .init(status: .playing, position: 15, isPausedForCache: true))
                try await Task.sleep(nanoseconds: 700_000_000)
                try await capture("live-\(Int(width))-buffering")
                state.seedPlaybackStatusForTesting(live: true, snapshot: .init(status: .failed("Preview failure")),
                    resolution: .failed, failure: "当前线路连接失败，可以重试或切换频道。")
                try await Task.sleep(nanoseconds: 200_000_000)
                try await capture("live-\(Int(width))-failure")
            }
            await cleanup(state, environment, window)
        } catch { await cleanup(state, environment, window); throw error }
    }
    func testVisibleFramesAcrossSeeksAndSustainedPlayback() async throws {
        func footprint() -> UInt64 {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) { p in
                p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return status == KERN_SUCCESS ? info.phys_footprint : 0
        }
        let (state, environment, window, base) = try await fixture()
        do {
            let (detail, source) = content(base)
            let seconds = min(180, max(10, Int(ProcessInfo.processInfo.environment["OKVIDEO_SOAK_SECONDS"] ?? "") ?? 75))
            for round in 0..<6 {
                await state.startPlayback(detail: detail, source: source, episode: source.episodes[round % 3])
                func events() -> [PlaybackDiagnostics.Event] { state.playbackDiagnosticRecordsForTesting.last?.events ?? [] }
                try await wait("Visible frame and separate playback evidence") {
                    let stages = events().map(\.stage)
                    return [.fileLoaded, .playbackStarted, .timelineAdvanced, .firstFrame].allSatisfy(stages.contains)
                }
                let frame = try XCTUnwrap(events().first { $0.stage == .firstFrame })
                for (index, target) in [22.0, 70.0, 14.0].enumerated() {
                    await state.seek(to: target)
                    try await wait("Confirmed seek followed by a visible frame") {
                        events().compactMap(\.seekMilliseconds).count == index + 1 && !state.playerSnapshot.isSeeking
                    }
                    XCTAssertEqual(state.playerSnapshot.position, target, accuracy: 3)
                }
                if round == 5 {
                    window.orderOut(nil)
                    try await wait("Occluded surface consumes frame without presenting") {
                        events().contains { $0.stage == .hiddenVideoFrame }
                    }
                    window.makeKeyAndOrderFront(nil)
                    let before = state.playerSnapshot.position
                    try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
                    XCTAssertGreaterThan(state.playerSnapshot.position - before, Double(seconds) * 0.85)
                    XCTAssertEqual(events().filter { $0.stage == .firstFrame }.count, 1)
                }
                let seeks = events().compactMap(\.seekMilliseconds)
                let drops = await state.embeddedPlayer?.diagnosticPropertyForTesting("frame-drop-count")
                await state.closePlayer()
                XCTAssertNil(state.embeddedPlayer)
                print("FrameSample round=\(round) frame=\(frame.elapsedMilliseconds) seek=\(seeks) drops=\(drops ?? "unknown") footprint=\(footprint())")
            }
            await cleanup(state, environment, window)
        } catch { await cleanup(state, environment, window); throw error }
    }

    func testPlaySeekPauseCloseResumeAndNextEpisode() async throws {
        let (state, environment, window, base) = try await fixture()
        do {
            let (detail, source) = content(base)
            await state.startPlayback(detail: detail, source: source, episode: source.episodes[0])
            try await wait("First frame and decoded video") { state.hasCurrentPlaybackStarted && state.playerSnapshot.position > 0.3 && state.hasNextEpisode }
            await state.seek(to: 30)
            try await wait("Seek reaches requested position") { !state.playerSnapshot.isSeeking && state.playerSnapshot.position >= 29 }
            try await revealForPointerInteraction(window)
            // Exercise the production floating button with a real pointer event.
            // Compact transport remains at the left edge at every viewport size.
            let layout = PlayerOverlayLayout(viewportSize: window.contentView!.bounds.size)
            let point = NSPoint(x: layout.horizontalInset + 18, y: layout.bottomInset + 18)
            for (type, offset) in [(NSEvent.EventType.mouseMoved, 0.0), (.leftMouseDown, 0.01), (.leftMouseUp, 0.06)] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime + offset, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: type == .mouseMoved ? 0 : 1, pressure: 1))
                NSApp.postEvent(event, atStart: false)
            }
            try await wait("Pause is confirmed by the native player") {
                state.playerSnapshot.status == .paused && state.playbackDiagnosticRecordsForTesting.last?.events.last?.stage == .paused
            }
            await state.closePlayer()
            XCTAssertFalse(state.isPlayerPresented)
            let trace = try XCTUnwrap(state.playbackDiagnosticRecordsForTesting.last)
            let stages = trace.events.map(\.stage)
            for stage: PlaybackDiagnostics.Stage in [.requested, .resolving, .resolved, .loading, .fileLoaded, .firstFrame, .paused, .closed] {
                XCTAssertTrue(stages.contains(stage), "Missing actual playback stage: \(stage)")
            }
            XCTAssertTrue(trace.finished)
            let history = try await environment.database.history()
            XCTAssertTrue(history.contains { $0.position >= 29 })
            await state.startPlayback(detail: detail, source: source, episode: source.episodes[0])
            try await wait("Resume uses persisted progress") { state.playerSnapshot.status == .playing && state.playerSnapshot.position >= 29 }
            await state.playAdjacentEpisode(offset: 1)
            try await wait("Next episode decodes") { state.currentPlayerEpisodeID == source.episodes[1].id && state.hasCurrentPlaybackStarted }
            await cleanup(state, environment, window)
        } catch { await cleanup(state, environment, window); throw error }
    }

    func testMixedQualityEightNineAndTwelveThirteenDecodeViaButtonsAutoplayAndResume() async throws {
        let (state, environment, window, base) = try await fixture()
        do {
            let values = MixedSeasonProviderFixture.episodes.enumerated().map { index, item -> PlayEpisode in
                var value = item
                value.url = base + "/seek/manifest.mpd?episode=\(MixedSeasonProviderFixture.order[index])"
                return value
            }
            let source = PlaySource(name: "混合画质验证", episodes: values)
            let detail = VideoDetail(summary: .init(siteKey: "media-journey", siteName: "Fixture",
                videoID: "mixed-quality", title: "混合画质分集验证", categoryName: "嘟嘟"), playSources: [source])
            let byNumber = Dictionary(uniqueKeysWithValues: zip(MixedSeasonProviderFixture.order, values))
            let host = try XCTUnwrap(window.contentView)
            // The native start signal may precede the new duration, episode
            // controls and first visible frame. A seek to zero cannot test EOF.
            func ready(_ number: Int) -> Bool {
                guard state.currentPlayerEpisodeID == byNumber[number]?.id,
                      state.hasCurrentPlaybackStarted, !state.isPlayerEpisodeListPreparing,
                      state.playerSnapshot.duration > 30, state.playerSnapshot.position > 0.1,
                      let trace = state.playbackDiagnosticRecordsForTesting.last else { return false }
                return trace.events.contains { $0.requestID == trace.currentRequestID && $0.stage == .firstFrame }
            }
            func click(_ name: String) async throws {
                if name.hasPrefix("transport-") { try await revealForPointerInteraction(window) }
                let probe = try XCTUnwrap(BrowserKeyboardView.descendants(of: host)
                    .compactMap { $0 as? PlayerPresentationProbeView }.first { $0.title == name })
                let rect = probe.convert(probe.bounds, to: nil)
                for type: NSEvent.EventType in [.mouseMoved, .leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type,
                        location: .init(x: rect.midX, y: rect.midY), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: type == .mouseMoved ? 0 : 1, pressure: 1))
                    window.sendEvent(event)
                    try await Task.sleep(nanoseconds: 70_000_000)
                }
            }
            for number in [8, 10, 11, 12, 21, 23, 25, 27, 29, 31] {
                await state.startPlayback(detail: detail, source: source, episode: byNumber[number]!)
                try await wait("E\(number) decodes") { ready(number) && state.playerSnapshot.position > 0.2 }
                XCTAssertEqual(state.playerPanelEpisodePresentations.compactMap(\.episodeNumber), Array(1...37))
                XCTAssertEqual(PlayerEpisodePagePolicy.pages(state.playerPanelEpisodePresentations).count, 1)
                XCTAssertTrue(state.hasNextEpisode)
                await state.seek(to: 12)
                try await wait("Progress established") { !state.playerSnapshot.isSeeking && state.playerSnapshot.position >= 11 }
                await state.closePlayer()
                let history = try await environment.database.history()
                XCTAssertTrue(history.contains { $0.episodeName == byNumber[number]!.name && $0.position >= 11 })
                await state.startPlayback(detail: detail, source: source, episode: byNumber[number]!)
                try await wait("E\(number) resumes preserved progress") { ready(number) && state.playerSnapshot.position >= 11 }
                try await click("transport-next")
                try await wait("Native next reaches E\(number + 1)") {
                    ready(number + 1)
                }
                if [8, 12].contains(number) {
                    // The first decoded frame can arrive before the async
                    // adjacent-episode action publishes its owned feedback.
                    try await wait("Quality transition feedback is delivered") {
                        state.playerEpisodeTransitionNotice != nil
                    }
                    XCTAssertNotNil(state.playerEpisodeTransitionNotice)
                }
                try await click("transport-previous")
                try await wait("Native previous returns to E\(number)") {
                    ready(number)
                }
                await state.setAutoPlayNextEpisode(true)
                let duration = try XCTUnwrap(state.playerSnapshot.duration)
                await state.seek(to: duration)
                try await wait("Autoplay reaches E\(number + 1)", seconds: 20) {
                    ready(number + 1)
                }
                // Capture the real production episode picker after continuation.
                try await click("utility-episodes")
                try await Task.sleep(nanoseconds: 300_000_000)
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                let output = visualRoot.appendingPathComponent("episodes")
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                try data.write(to: output.appendingPathComponent("episode-\(number + 1)-sorted.png"))
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                attachment.name = "episode-\(number + 1)-sorted"; attachment.lifetime = .keepAlways; add(attachment)
                try await click("utility-episodes")
            }
            XCTAssertEqual(state.playerEpisodes, values)
            await cleanup(state, environment, window)
        } catch { await cleanup(state, environment, window); throw error }
    }

    func testHTTPFailureThenRetryAndSlowReplacement() async throws {
        let (state, environment, window, base) = try await fixture()
        do {
            let (bad, badSource) = content(base, prefix: "/recoverable")
            await state.startPlayback(detail: bad, source: badSource, episode: badSource.episodes[0])
            XCTAssertFalse(state.hasCurrentPlaybackStarted)
            var request = URLRequest(url: URL(string: base + "/control/recover")!); request.httpMethod = "POST"
            _ = try await URLSession.shared.data(for: request)
            await state.retryCurrentPlayback()
            try await wait("Retry starts and submits a visible frame for the new request") {
                guard state.hasCurrentPlaybackStarted,
                      let trace = state.playbackDiagnosticRecordsForTesting.last else { return false }
                let stages = trace.events.filter { $0.requestID == trace.currentRequestID }.map(\.stage)
                return stages.contains(.playbackStarted) && stages.contains(.firstFrame)
            }
            let retryTrace = try XCTUnwrap(state.playbackDiagnosticRecordsForTesting.last)
            XCTAssertTrue(retryTrace.events.contains { $0.stage == .failed })
            XCTAssertTrue(retryTrace.events.contains { $0.stage == .retry && $0.retry == .user })
            XCTAssertTrue(retryTrace.events.contains { $0.stage == .firstFrame })
            let (slow, slowSource) = content(base, prefix: "/slow")
            let old = Task { await state.startPlayback(detail: slow, source: slowSource, episode: slowSource.episodes[0]) }
            try await wait("Slow request entered the player") { state.currentPlayerEpisodeID == slowSource.episodes[0].id }
            var slowRequestReachedServer = false
            for _ in 0..<100 {
                let (data, _) = try await URLSession.shared.data(from: URL(string: base + "/control/status")!)
                let status = try JSONDecoder().decode([String: Int].self, from: data)
                if (status["slowRequests"] ?? 0) > 0 { slowRequestReachedServer = true; break }
                try await Task.sleep(nanoseconds: 30_000_000)
            }
            XCTAssertTrue(slowRequestReachedServer, "Replace only after the old request is blocked in real HTTP")
            let (good, goodSource) = content(base)
            await state.startPlayback(detail: good, source: goodSource, episode: goodSource.episodes[2])
            await old.value
            try await wait("Replacement keeps playing") { state.currentPlayerEpisodeID == goodSource.episodes[2].id && state.hasCurrentPlaybackStarted }
            await cleanup(state, environment, window)
        } catch { await cleanup(state, environment, window); throw error }
    }
    func testRepeatedRealOpenSeekAndCloseReleasesNativePlayer() async throws {
        let (state, environment, window, base) = try await fixture()
        do {
            let (detail, source) = content(base)
            for index in 0..<10 {
                await state.startPlayback(detail: detail, source: source, episode: source.episodes[index % 3])
                try await wait("Round \(index) starts") { state.hasCurrentPlaybackStarted }
                await state.seek(to: TimeInterval(10 + index))
                try await wait("Round \(index) seek") { !state.playerSnapshot.isSeeking && state.playerSnapshot.position >= Double(9 + index) }
                await state.closePlayer()
                XCTAssertNil(state.embeddedPlayer, "Ordinary source must release the native client")
                XCTAssertFalse(state.isPlayerPresented)
            }
            await cleanup(state, environment, window)
        } catch { await cleanup(state, environment, window); throw error }
    }
    func testOrdinaryLiveNativeButtonAndCatchupLayout() async throws {
        let (state, environment, window, base) = try await fixture()
        do {
            let stored = StoredLiveSource(name: "Local live", sourceKind: .pasted, rawData: Data())
            let channel = LiveChannel(groupName: "Fixture", name: "Local channel", streams: [LiveStream(name: "Local",
                url: URL(string: base + "/seek/manifest.mpd")!,
                catchup: .init(mode: "append", template: "?start={utc}&end={utcend}", retentionDays: 7, seekPolicy: .request))])
            state.acceptImportedRoutesForTesting(stored, playlist: .init(format: .m3u, groups: [.init(name: "Fixture", channels: [channel])]))
            let catalog = try XCTUnwrap(state.acceptedImportedCatalogs[stored.id])
            let selection = try XCTUnwrap(catalog.selections(for: channel).first)
            await state.playImportedLive(selection, navigationChannels: [channel])
            try await wait("Live first frame") { state.hasCurrentPlaybackStarted }
            let host = try XCTUnwrap(window.contentView)
            func button() -> NSButton? {
                BrowserKeyboardView.descendants(of: host).compactMap { $0 as? NSButton }
                    .first { $0.accessibilityIdentifier() == "player.live.playPause" }
            }
            for width in [640.0, 900.0, 1400.0] {
                window.setContentSize(.init(width: width, height: width * 9 / 16))
                try await Task.sleep(nanoseconds: 200_000_000)
                host.layoutSubtreeIfNeeded()
                let control = try XCTUnwrap(button())
                let rect = control.convert(control.bounds, to: host)
                XCTAssertGreaterThanOrEqual(rect.width, 36)
                XCTAssertGreaterThanOrEqual(rect.height, 36)
                XCTAssertGreaterThanOrEqual(rect.minX, 0)
                XCTAssertLessThan(rect.maxX, host.bounds.midX)
                // The shared circular hover treatment replaced AppKit's old bezel.
                XCTAssertFalse(control.isBordered)
                let native = try XCTUnwrap(control as? LivePlaybackNSButton)
                for (type, hovered) in [(NSEvent.EventType.mouseEntered, true), (.mouseExited, false)] {
                    let event = try XCTUnwrap(NSEvent.enterExitEvent(with: type,
                        location: control.convert(.init(x: control.bounds.midX, y: control.bounds.midY), to: nil),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                        trackingNumber: 0, userData: nil))
                    if hovered { native.mouseEntered(with: event) } else { native.mouseExited(with: event) }
                    XCTAssertEqual(native.hovering, hovered)
                }
                XCTAssertEqual(control.toolTip, L10n.string("common.pause", fallback: "Pause"))
                if width == 900 {
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
                    attachment.name = "live-controls-left"; attachment.lifetime = .keepAlways; add(attachment)
                    try png.write(to: visualRoot.appendingPathComponent("live-controls.png"))
                }
            }
            let control = try XCTUnwrap(button())
            let point = control.convert(.init(x: control.bounds.midX, y: control.bounds.midY), to: nil)
            let time = ProcessInfo.processInfo.systemUptime
            for (type, offset) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseUp, 0.05)] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: time + offset, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1))
                NSApp.postEvent(event, atStart: false)
            }
            try await wait("Native live button pauses playback") { state.playerSnapshot.status == .paused }
            try await wait("Paused button title updates") { button()?.toolTip == L10n.string("common.play", fallback: "Play") }
            let space = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
            NSApp.postEvent(space, atStart: false)
            try await wait("Space resumes live playback") { state.playerSnapshot.status == .playing }
            let programme = EPGProgramme(channelID: channel.id, title: "Local catchup",
                start: Date().addingTimeInterval(-7200), end: Date().addingTimeInterval(-3600))
            await state.playImportedCatchup(selection, programme: programme, navigationChannels: [channel])
            try await wait("Catchup first frame") { state.hasCurrentPlaybackStarted }
            XCTAssertFalse(state.isLivePlayback)
            try await wait("Catchup keeps the existing transport layout") { button() == nil }
            await cleanup(state, environment, window)
        } catch { await cleanup(state, environment, window); throw error }
    }


    @discardableResult
    private func captureTimeline(_ window: NSWindow, expectedFraction: Double, name: String,
                                 assertPosition: Bool = true) throws -> Bool {
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded(); CATransaction.flush()
        let track = try XCTUnwrap(BrowserKeyboardView.descendants(of: host).first { $0 is ProgressHoverTrackingNSView })
        let rect = track.convert(track.bounds, to: host)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
        host.cacheDisplay(in: rect, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let folder = visualRoot.appendingPathComponent("timeline", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(name + ".png"))
        var blueMaxX: Int?
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                   c.blueComponent > 0.6, c.blueComponent > c.redComponent * 1.5,
                   c.greenComponent > c.redComponent * 1.3 {
                    blueMaxX = max(blueMaxX ?? 0, x)
                }
            }
        }
        let edge = try XCTUnwrap(blueMaxX, "Blue timeline must be visibly rendered")
        let scale = Double(bitmap.pixelsWide) / rect.width
        let expected = (6 + (rect.width - 12) * expectedFraction) * scale
        let matches = abs(Double(edge) - expected) < 10 * scale
        if assertPosition {
            XCTAssertTrue(matches,
                          "Rendered track must stay at released pointer: \(name), edge=\(edge), expected=\(expected)")
        }
        print("SEEK_PIXELS \(name) blueEdge=\(edge) expected=\(expected)")
        return matches
    }

    private func captureCompletedTimeline(_ window: NSWindow, expectedFraction: Double, name: String) async throws {
        // Model delivery and SwiftUI display occur on separate run-loop turns.
        // Wait only for completed-state rendering, preserving the exact pixel
        // tolerance and the synchronous pending-target checks above.
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        while !(try captureTimeline(window, expectedFraction: expectedFraction, name: name, assertPosition: false)) {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                XCTFail("Completed native position was not rendered within 250 ms: \(name)")
                return
            }
            try await Task.sleep(nanoseconds: 16_000_000)
        }
    }

    private func drag(_ window: NSWindow, from: Double, to: Double) async throws {
        try await revealForPointerInteraction(window)
        let host = try XCTUnwrap(window.contentView)
        let track = try XCTUnwrap(BrowserKeyboardView.descendants(of: host).first { $0 is ProgressHoverTrackingNSView })
        func point(_ fraction: Double) -> NSPoint {
            track.convert(.init(x: 6 + (track.bounds.width - 12) * fraction, y: track.bounds.midY), to: nil)
        }
        for (type, fraction) in [(NSEvent.EventType.mouseMoved, from), (.leftMouseDown, from),
                                  (.leftMouseDragged, to), (.leftMouseUp, to)] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point(fraction), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    func testRealMouseDragsHoldTargetAndMatchDecodedFrameAcrossFormats() async throws {
        let (state, environment, window, base) = try await fixture()
        do {
            for (index, path) in ["/legacy.mp4", "/hls/manifest.m3u8", "/seek/manifest.mpd"].enumerated() {
                let source = PlaySource(name: "Seek fixture", episodes: [.init(name: "E1.mp4", url: base + path)])
                let detail = VideoDetail(summary: .init(siteKey: "media-journey", siteName: "Fixture", videoID: "seek-\(index)", title: "Seek \(index)", categoryName: "电视剧"), playSources: [source])
                await state.startPlayback(detail: detail, source: source, episode: source.episodes[0])
                try await wait("Seek fixture starts") { state.hasCurrentPlaybackStarted && state.playerSnapshot.duration > 5 }
                await state.togglePlayPause()
                try await wait("Native paused") { state.playerSnapshot.status == .paused }
                for fraction in [0.72, 0.26] {
                    let previousID = state.playerSnapshotState.requestedSeek?.id
                    let expected = fraction * state.playerSnapshot.duration
                    // The MP4/HLS fixtures have independently verified 2-second
                    // keyframes; DASH retains its exact A/V alignment policy.
                    let decodedTarget = index == 2 ? expected : floor(expected / 2) * 2
                    let monitor = Task { @MainActor in
                        var frame = 0
                        while !Task.isCancelled {
                            let display = state.playerSnapshotState
                            if let request = display.requestedSeek, request.id != previousID {
                                if display.pendingSeekTarget != nil {
                                    XCTAssertEqual(display.displayedPosition, expected, accuracy: 0.12, "Native old samples must never pull the released thumb back")
                                    do {
                                        try captureTimeline(window, expectedFraction: fraction,
                                            name: "format\(index)-target\(Int(fraction * 100))-waiting\(frame)")
                                    } catch { XCTFail("Timeline capture: \(error)") }
                                    frame += 1
                                } else if request.phase == .completed {
                                    XCTAssertEqual(display.displayedPosition, display.snapshot.position)
                                    XCTAssertEqual(display.displayedPosition, decodedTarget, accuracy: 0.35)
                                }
                            }
                            try? await Task.sleep(nanoseconds: 16_000_000)
                        }
                    }
                    do {
                        try await drag(window, from: state.playerSnapshot.position / state.playerSnapshot.duration, to: fraction)
                        try await wait("Mouse release issued a new seek") { state.playerSnapshotState.requestedSeek?.id != previousID }
                        try await wait("Current native frame confirmed") { state.playerSnapshotState.requestedSeek?.phase == .completed }
                        monitor.cancel()
                    } catch { monitor.cancel(); throw error }
                    try await captureCompletedTimeline(window, expectedFraction: state.playerSnapshot.position / state.playerSnapshot.duration, name: "format\(index)-target\(Int(fraction * 100))-completed")
                    XCTAssertEqual(state.playerSnapshot.status, .paused)
                    XCTAssertEqual(state.playerSnapshot.position, decodedTarget, accuracy: 0.35)
                    let player = try XCTUnwrap(state.embeddedPlayer)
                    let frameTime = state.playerSnapshot.position
                    let screenshot = visualRoot.appendingPathComponent("format\(index)-\(Int(fraction * 100)).png")
                    try await player.screenshot(to: screenshot)
                    let fixtures = try XCTUnwrap(ProcessInfo.processInfo.environment["OKVIDEO_JOURNEY_FIXTURES"])
                    let reference = URL(fileURLWithPath: fixtures).appendingPathComponent(index == 2 ? "seek/manifest-stream0.mp4" : "legacy.mp4")
                    print("SEEK_REFERENCE nativeTime=\(frameTime) screenshot=\(screenshot.lastPathComponent) reference=\(reference.path)")
                    let attachment = XCTAttachment(data: try Data(contentsOf: screenshot), uniformTypeIdentifier: "public.png")
                    attachment.name = "format\(index)-target\(expected)-videoPTS\(frameTime)"; attachment.lifetime = .keepAlways; add(attachment)
                    print("SEEK_FRAME format=\(index) target=\(expected) decoded=\(frameTime) display=\(state.playerSnapshotState.displayedPosition)")
                }
                await state.closePlayer()
            }
            await cleanup(state, environment, window)
        } catch { await cleanup(state, environment, window); throw error }
    }

    func testRapidExactSeeksAtTwoTimesSpeedAndCloseDoNotRestoreOldTargets() async throws {
        let (state, environment, window, base) = try await fixture()
        do {
            let (detail, source) = content(base)
            await state.startPlayback(detail: detail, source: source, episode: source.episodes[0])
            try await wait("Rapid fixture starts") { state.hasCurrentPlaybackStarted }
            try await environment.player.setSpeed(2)
            for target in [100.25, 40.125, 130.375, 130.375, 50.125] { await state.seek(to: target) }
            try await wait("Last operation owns exact playback") { state.playerSnapshotState.requestedSeek?.phase == .completed }
            XCTAssertEqual(state.playerSnapshotState.requestedSeek?.target, 50.125)
            XCTAssertLessThan(abs(state.playerSnapshot.position - 50.125), 0.6)
            XCTAssertNil(state.playerSnapshotState.pendingSeekTarget)
            await state.togglePlayPause()
            try await wait("Paused before consecutive relative seeks") { state.playerSnapshot.status == .paused }
            let relativeStart = state.playerSnapshot.position
            for offset in [30.0, 30, -10] { await state.seek(by: offset) }
            try await wait("Relative commands retain their cumulative destination") {
                state.playerSnapshotState.requestedSeek?.phase == .completed
            }
            XCTAssertEqual(state.playerSnapshot.position, relativeStart + 50, accuracy: 0.6)
            XCTAssertEqual(state.playerSnapshot.status, .paused)
            XCTAssertNil(state.playerSnapshotState.pendingSeekTarget)
            await state.seek(to: 220)
            await state.closePlayer()
            XCTAssertNil(state.playerSnapshotState.requestedSeek)
            await state.startPlayback(detail: detail, source: source, episode: source.episodes[1])
            try await wait("Next file has its own timeline") { state.hasCurrentPlaybackStarted }
            XCTAssertNil(state.playerSnapshotState.requestedSeek)
            XCTAssertLessThan(state.playerSnapshot.position, 5)
            await cleanup(state, environment, window)
        } catch { await cleanup(state, environment, window); throw error }
    }

}
