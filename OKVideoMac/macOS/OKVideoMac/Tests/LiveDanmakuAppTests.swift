import AppKit
import Foundation
import XCTest
import OKVideoCore
import OKVideoPersistence
@testable import OKVideoMac

private final class RealtimeStreamFixture: @unchecked Sendable {
    let events: AsyncThrowingStream<LiveDanmakuEvent, Error>
    let sink: AsyncThrowingStream<LiveDanmakuEvent, Error>.Continuation
    private let lock = NSLock()
    private var opens = 0
    private var closes = 0
    var opened: Int { lock.lock(); defer { lock.unlock() }; return opens }
    var closed: Int { lock.lock(); defer { lock.unlock() }; return closes }
    init() {
        var continuation: AsyncThrowingStream<LiveDanmakuEvent, Error>.Continuation!
        events = .init(bufferingPolicy: .bufferingNewest(256)) { continuation = $0 }
        sink = continuation
    }
    func subscription() -> LiveDanmakuSubscription {
        lock.lock(); opens += 1; lock.unlock()
        return .init(events: events) { [self] in
            lock.lock(); closes += 1; lock.unlock(); sink.finish()
        }
    }
    func emit(_ text: String) {
        sink.yield(.comment(.init(id: text, time: 9999, mode: .scrolling, fontSize: 25, color: 0xffffff, text: text)))
    }
}

private actor RealtimeRejectHTTP: HTTPClient {
    private(set) var requests = 0
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests += 1; throw URLError(.badServerResponse)
    }
}

@MainActor
final class LiveDanmakuAppTests: XCTestCase {
    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<250 { if condition() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "Timed out waiting for live stream state")
    }
    private func context(_ episode: Int = 1) -> DanmakuPlaybackContext {
        let content = DanmakuContentIdentity(configurationID: UUID(), siteKey: "playing", contentID: "show")
        let source = DanmakuSourceNormalizer.sources(from: .string("spider://live/id"), provider: "fixture", runtimeGeneration: UInt64(episode))
        var value = DanmakuPlaybackContext(ecosystem: .tvBox, contentIdentity: content,
            editionIdentity: .init(episode: .init(content: content, episodeID: "\(episode)", title: "Episode"), editionID: "line"),
            providedSources: source, searchCapabilities: [.catPawAPI(baseURL: URL(string: "https://fixture.invalid")!, headers: [:])],
            runtimeGeneration: UInt64(episode))
        value.upstreamRequestID = UUID()
        return value
    }
    private func fixture() throws -> (DanmakuSessionCoordinator, SQLiteStore, RealtimeRejectHTTP) {
        let name = "live-danmaku-\(UUID())", defaults = UserDefaults(suiteName: name)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let http = RealtimeRejectHTTP()
        let coordinator = DanmakuSessionCoordinator(defaults: defaults, client: .init(http: http))
        addTeardownBlock { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: root) }
        return (coordinator, try SQLiteStore(databaseURL: root.appendingPathComponent("state.sqlite")), http)
    }

    func testLiveSessionBatchesWithLocalTimeAndDropsPausedMessages() async throws {
        let stream = RealtimeStreamFixture()
        var snapshot = PlayerSnapshot(status: .playing, position: 42)
        var timelines: [DanmakuTimeline] = [], states: [LiveDanmakuEvent.State] = []
        let session = LiveDanmakuPlaybackSession(source: URL(string: "spider://live/id")!, subscribe: { _ in stream.subscription() },
            snapshot: { snapshot }, flushDelayNanoseconds: 1_000_000) {
                if case .timeline(let value) = $0 { timelines.append(value) }
                if case .status(let value, _) = $0 { states.append(value) }
            }
        defer { session.close() }
        session.start(); try await wait { stream.opened == 1 }
        for i in 0..<600 { stream.emit("\(i)") }
        try await wait { timelines.last?.comments.contains { $0.id == "599" } == true }
        var delivered = Set<String>()
        for timeline in timelines {
            let ids = Set(timeline.comments.map(\.id))
            XCTAssertLessThanOrEqual(ids.subtracting(delivered).count, 128, "Each flush must be bounded")
            XCTAssertLessThanOrEqual(timeline.comments.count, LiveDanmakuTimelineBuffer.maximumCount,
                                     "The rolling window includes multiple batches")
            delivered.formUnion(ids)
        }
        XCTAssertEqual(timelines.last!.comments.last!.time, 42.15, accuracy: 0.001)
        snapshot.status = .paused; stream.emit("paused"); stream.sink.yield(.state(.retrying, message: ""))
        try await wait { states.contains(.retrying) }
        snapshot.status = .playing; stream.emit("resumed")
        try await wait { timelines.last?.comments.contains { $0.id == "resumed" } == true }
        XCTAssertFalse(timelines.last!.comments.contains { $0.id == "paused" })
        session.close(); session.close(); XCTAssertEqual(stream.closed, 1)
    }

    func testTerminalSourceErrorClosesAndDoesNotFallBackToHTTPMatching() async throws {
        let (coordinator, store, http) = try fixture(); let stream = RealtimeStreamFixture()
        defer { coordinator.endSession() }
        coordinator.begin(context: context(), playbackSessionID: UUID(), database: store,
            liveSubscribe: { _ in stream.subscription() }, liveSnapshot: { .init(status: .playing, position: 10) })
        try await wait { stream.opened == 1 }
        stream.sink.yield(.state(.error, message: "fixture disconnected"))
        try await wait { if case .failed = coordinator.loadState { return true }; return false }
        XCTAssertEqual(stream.closed, 1); XCTAssertTrue(coordinator.statusText.contains("fixture disconnected"))
        let requests = await http.requests; XCTAssertEqual(requests, 0)
        stream.emit("late"); XCTAssertTrue(coordinator.timeline.comments.isEmpty)
    }

    func testDisableReenableAndEpisodeReplacementOwnExactSubscriptions() async throws {
        let (coordinator, store, _) = try fixture(); let first = RealtimeStreamFixture(), second = RealtimeStreamFixture()
        var chosen = first
        let subscribe: LiveDanmakuPlaybackSession.Subscribe = { _ in chosen.subscription() }
        let ctx = context()
        defer { coordinator.endSession() }
        coordinator.begin(context: ctx, playbackSessionID: UUID(), database: store, liveSubscribe: subscribe,
            liveSnapshot: { .init(status: .playing, position: 8) })
        try await wait { first.opened == 1 }; first.emit("first")
        try await wait { !coordinator.timeline.comments.isEmpty }
        let identity = coordinator.liveSessionID
        coordinator.updateOffset(5); XCTAssertEqual(coordinator.offset, 0)
        coordinator.isEnabled = false
        XCTAssertEqual(first.closed, 1); XCTAssertTrue(coordinator.timeline.comments.isEmpty)
        chosen = second; coordinator.isEnabled = true
        try await wait { second.opened == 1 }
        XCTAssertNotEqual(coordinator.liveSessionID, identity)
        first.emit("stale"); second.emit("second")
        try await wait { coordinator.timeline.comments.last?.text == "second" }
        XCTAssertFalse(coordinator.timeline.comments.contains { $0.text == "stale" })
        coordinator.begin(context: nil, playbackSessionID: UUID(), database: store)
        XCTAssertEqual(second.closed, 1); XCTAssertNil(coordinator.liveSessionID)
    }

    func testProviderClearStopsLiveAndAllowsANewOwnedPush() async throws {
        let (coordinator, store, _) = try fixture(); let first = RealtimeStreamFixture(), second = RealtimeStreamFixture()
        var chosen = first; let ctx = context(), request = ctx.upstreamRequestID!
        defer { coordinator.endSession(); DanmakuPushEvent.pending[request] = nil }
        coordinator.begin(context: ctx, playbackSessionID: UUID(), database: store,
            liveSubscribe: { _ in chosen.subscription() }, liveSnapshot: { .init(status: .playing, position: 7) })
        try await wait { first.opened == 1 }
        DanmakuPushEvent.publish(.init(requestID: request, siteKey: "playing", baseURL: URL(string: "https://fixture.invalid")!, payload: .null))
        XCTAssertEqual(first.closed, 1); XCTAssertNil(coordinator.selectedSource)
        chosen = second
        DanmakuPushEvent.publish(.init(requestID: request, siteKey: "playing", baseURL: URL(string: "https://fixture.invalid")!, payload: .string("spider://live/next")))
        try await wait { second.opened == 1 }; second.emit("new push")
        try await wait { coordinator.timeline.comments.last?.text == "new push" }
    }

    func testSameEpisodeContinuationKeepsUnsavedManualChoiceButRejectsAnotherConfiguration() async throws {
        let (coordinator, store, _) = try fixture(); let stream = RealtimeStreamFixture(), replacement = RealtimeStreamFixture()
        let ctx = context()
        defer { coordinator.endSession() }
        coordinator.begin(context: ctx, playbackSessionID: UUID(), database: store,
            liveSubscribe: { _ in stream.subscription() }, liveSnapshot: { .init(status: .playing) })
        try await wait { stream.opened == 1 }
        var runtime = RuntimeDanmakuLocator(url: URL(string: "https://fixture.invalid/manual")!, runtimeGeneration: ctx.runtimeGeneration)
        runtime.inlineData = Data("<i><d p=\"1,1,25,16777215\">manual</d></i>".utf8)
        let manual = DanmakuSourceDescriptor(stable: .init(kind: .providerURLIdentity, provider: "manual", resourceID: "manual", displayName: "Manual"), runtime: runtime)
        coordinator.select(manual)
        // Do not yield: the asynchronous load/persistence has not completed.
        let continuation = try XCTUnwrap(coordinator.continuationSelection())
        coordinator.endSession()
        coordinator.begin(context: ctx, playbackSessionID: UUID(), database: store,
            liveSubscribe: { _ in replacement.subscription() }, liveSnapshot: { .init(status: .playing) }, continuing: continuation)
        try await wait { coordinator.timeline.comments.first?.text == "manual" }
        XCTAssertEqual(replacement.opened, 0); XCTAssertEqual(coordinator.selectedSource, manual)
        coordinator.begin(context: context(), playbackSessionID: UUID(), database: store,
            liveSubscribe: { _ in replacement.subscription() }, liveSnapshot: { .init(status: .playing) }, continuing: continuation)
        try await wait { replacement.opened == 1 }
        XCTAssertNotEqual(coordinator.selectedSource?.stable.provider, "manual")
    }

    func testProviderScopeKeepsOriginalInstanceWhenBrowserProvidersChange() async throws {
        let original = RealtimeStreamFixture(), other = RealtimeStreamFixture()
        var providers: [String: SiteProvider] = ["live": RealtimeSiteProvider(stream: original)]
        let scope = LiveDanmakuProviderScope(configurationID: UUID(), providers: providers)
        providers["live"] = RealtimeSiteProvider(stream: other)
        let subscription = try await scope.subscribe(URL(string: "spider://live/id")!)
        subscription.close()
        XCTAssertEqual(original.opened, 1); XCTAssertEqual(original.closed, 1); XCTAssertEqual(other.opened, 0)
        do { _ = try await scope.subscribe(URL(string: "spider://another/id")!); XCTFail("Unknown site accepted") }
        catch { }
    }

    func testGradientRasterUsesBothEndpointsWithTransparentBackground() throws {
        let raster = try XCTUnwrap(DanmakuRasterCache.draw(.init(text: "MMMMMMMM", size: 40, color: 0xffffff,
            scale: 2, gradientColors: [0xff0000, 0x0000ff]), shadow: false))
        var pixels = [UInt8](repeating: 0, count: raster.image.width * raster.image.height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: raster.image.width, height: raster.image.height,
                bitsPerComponent: 8, bytesPerRow: raster.image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
            context.draw(raster.image, in: CGRect(x: 0, y: 0, width: raster.image.width, height: raster.image.height))
        }
        var reds = 0, blues = 0, clear = 0
        for y in 0..<raster.image.height { for x in 0..<raster.image.width {
            let i = (y * raster.image.width + x) * 4
            if pixels[i+3] == 0 { clear += 1 }
            if pixels[i+3] > 200 {
                if x < raster.image.width / 3, pixels[i] > pixels[i+2] { reds += 1 }
                if x > raster.image.width * 2 / 3, pixels[i+2] > pixels[i] { blues += 1 }
            }
        } }
        XCTAssertGreaterThan(reds, 100); XCTAssertGreaterThan(blues, 100); XCTAssertGreaterThan(clear, 100)
    }

    func testStreamAppendKeepsExistingLayerAndReverseMovesOppositeWithoutOverlap() async throws {
        let view = DanmakuOverlayNSView(frame: CGRect(x: 0, y: 0, width: 800, height: 250))
        let start = ProcessInfo.processInfo.systemUptime, stream = UUID()
        let a = DanmakuComment(id: "one", time: 1, mode: .scrolling, fontSize: 25, color: 0xffffff, text: "forward")
        func update(_ comments: [DanmakuComment], _ revision: UInt64) {
            var snapshot = PlayerSnapshot(status: .playing, position: 1 + ProcessInfo.processInfo.systemUptime - start)
            snapshot.positionSampleUptime = ProcessInfo.processInfo.systemUptime
            view.update(timeline: .init(comments: comments), timelineRevision: revision, snapshot: snapshot,
                offset: 0, fontScale: 1, opacity: 1, displayArea: .full, density: .high, liveSessionID: stream)
        }
        update([a], 1); try await wait { view.activeCommentCount == 1 }
        let root = try XCTUnwrap(view.layer?.sublayers?.first), original = try XCTUnwrap(root.sublayers?.first)
        let now = ProcessInfo.processInfo.systemUptime - start + 1
        let b = DanmakuComment(id: "two", time: now + 0.04, mode: .reverse, fontSize: 25, color: 0xff0000, text: "reverse")
        update([a,b], 2)
        XCTAssertTrue(original.superlayer === root, "Appending live data must not discard a moving glyph")
        try await wait { view.renderFrame(at: ProcessInfo.processInfo.systemUptime); return view.activeCommentCount == 2 }
        let reverse = try XCTUnwrap(root.sublayers?.first { $0 !== original })
        let forwardAnimation = try XCTUnwrap(original.animation(forKey: DanmakuOverlayNSView.scrollingAnimationKey) as? CABasicAnimation)
        let reverseAnimation = try XCTUnwrap(reverse.animation(forKey: DanmakuOverlayNSView.scrollingAnimationKey) as? CABasicAnimation)
        XCTAssertGreaterThan((forwardAnimation.fromValue as! NSNumber).doubleValue, (forwardAnimation.toValue as! NSNumber).doubleValue)
        XCTAssertLessThan((reverseAnimation.fromValue as! NSNumber).doubleValue, (reverseAnimation.toValue as! NSNumber).doubleValue)
        XCTAssertTrue(original.frame.maxY <= reverse.frame.minY || reverse.frame.maxY <= original.frame.minY,
                      "Opposing trajectories must have separate vertical intervals")
        view.stopSchedulingForTesting()
    }
}

private final class RealtimeSiteProvider: SiteProvider {
    let site = SiteConfiguration(key: "live", name: "Live", type: 3, api: "csp_Fixture")
    let capability: SiteCapability = .javaDexSpider
    let stream: RealtimeStreamFixture
    init(stream: RealtimeStreamFixture) { self.stream = stream }
    func liveDanmaku(_ url: URL) async throws -> LiveDanmakuSubscription { stream.subscription() }
    func home() async throws -> SiteHome { throw URLError(.unsupportedURL) }
    func category(id: String, page: Int, filters: [String: String]) async throws -> VideoPage { throw URLError(.unsupportedURL) }
    func detail(id: String) async throws -> VideoDetail { throw URLError(.unsupportedURL) }
    func search(keyword: String, page: Int, quick: Bool) async throws -> VideoPage { throw URLError(.unsupportedURL) }
    func player(flag: String, episodeURL: String) async throws -> SitePlaybackResult { throw URLError(.unsupportedURL) }
}

private actor RealtimeBridgeFixture {
    private(set) var methods: [String] = []
    var oversized = false
    var suspendOpen = false
    var pendingOpen: CheckedContinuation<JSONValue, Error>?
    var openToken: JSONValue = .null
    func setOversized() { oversized = true }
    func delayOpen() { suspendOpen = true }
    func releaseOpen() { pendingOpen?.resume(returning: .object(["subscription": openToken])); pendingOpen = nil }
    func invoke(_ method: String, _ arguments: [JSONValue]) async throws -> JSONValue {
        methods.append(method)
        if method == "danmakuOpen" {
            if suspendOpen {
                openToken = arguments[0]
                return try await withCheckedThrowingContinuation { pendingOpen = $0 }
            }
            return .object(["subscription": arguments[0]])
        }
        if method == "danmakuPoll" {
            let events = Array(repeating: JSONValue.object(["text": .string("bridge")]), count: oversized ? 129 : 1)
            return .object(["events": .array(events), "closed": .bool(true)])
        }
        return .null
    }
}

final class LiveDanmakuBridgeTests: XCTestCase {
    func testCancellationDuringOpenClosesLateSubscriptionWithoutPolling() async throws {
        let fixture = RealtimeBridgeFixture(); await fixture.delayOpen()
        let stream = BridgeLiveDanmaku.subscribe(url: URL(string: "spider://site/id")!) { try await fixture.invoke($0, $1) }
        for _ in 0..<100 { if await fixture.methods.contains("danmakuOpen") { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let opened = await fixture.methods; XCTAssertEqual(opened, ["danmakuOpen"])
        stream.close(); stream.close(); await fixture.releaseOpen()
        for _ in 0..<100 { if await fixture.methods.contains("danmakuClose") { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let methods = await fixture.methods
        XCTAssertEqual(methods, ["danmakuOpen", "danmakuClose"])
        for try await _ in stream.events { XCTFail("Cancelled stream emitted an event") }
    }
    func testFiniteBridgeStreamParsesEventsAndClosesOnce() async throws {
        let fixture = RealtimeBridgeFixture()
        let stream = BridgeLiveDanmaku.subscribe(url: URL(string: "spider://site/id")!, pollDelayNanoseconds: 1) {
            try await fixture.invoke($0, $1)
        }
        var events: [LiveDanmakuEvent] = []
        for try await item in stream.events { events.append(item) }
        for _ in 0..<100 { if await fixture.methods.contains("danmakuClose") { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let methods = await fixture.methods
        XCTAssertEqual(events.count, 1); XCTAssertEqual(methods, ["danmakuOpen", "danmakuPoll", "danmakuClose"])
    }
    func testOversizedBridgeBatchFailsAndStillCloses() async throws {
        let fixture = RealtimeBridgeFixture(); await fixture.setOversized()
        let stream = BridgeLiveDanmaku.subscribe(url: URL(string: "spider://site/id")!) { try await fixture.invoke($0, $1) }
        do { for try await _ in stream.events { XCTFail("Invalid batch must not emit") }; XCTFail("Missing error") }
        catch { }
        for _ in 0..<100 { if await fixture.methods.contains("danmakuClose") { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let methods = await fixture.methods; XCTAssertEqual(methods.filter { $0 == "danmakuClose" }.count, 1)
    }
}
