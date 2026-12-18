import XCTest
import OKVideoCore
import OKVideoPersistence
@testable import OKVideoMac

@MainActor final class LongPlaybackRecoveryTests: XCTestCase {
    func testSavedCheckpointUsesExactSeekWithoutChangingUserScrubbing() {
        XCTAssertEqual(MPVPlayerClient.seekCommand(to: 123.456, demuxerFormat: "matroska", restorePosition: true), ["seek", "123.456", "absolute+exact"])
        XCTAssertEqual(MPVPlayerClient.seekCommand(to: 123.456, demuxerFormat: "matroska"), ["seek", "123.456", "absolute+keyframes"])
    }

    func testRecoveryActionsRequireTypedEvidenceAndSafeReference() {
        for failure: LongPlaybackFailure in [.reachable, .transport, .timeout, .http(408), .http(429), .http(502), .http(503)] {
            XCTAssertEqual(LongPlaybackRecoveryPolicy.action(for: failure, canRefresh: false, remoteOriginal: false), .reconnect)
        }
        for code in [401, 403, 404, 410] {
            XCTAssertEqual(LongPlaybackRecoveryPolicy.action(for: .http(code), canRefresh: true, remoteOriginal: false), .refresh)
            XCTAssertEqual(LongPlaybackRecoveryPolicy.action(for: .http(code), canRefresh: false, remoteOriginal: true), .stop)
        }
        for failure: LongPlaybackFailure in [.plugin, .nonMedia, .tls, .dns, .unsupported, .unknown, .http(400), .http(451)] {
            XCTAssertEqual(LongPlaybackRecoveryPolicy.action(for: failure, canRefresh: true, remoteOriginal: true), .stop)
        }
        XCTAssertEqual(LongPlaybackRecoveryPolicy.action(for: .sessionExpired, canRefresh: false, remoteOriginal: true), .reconnect)
        XCTAssertEqual(LongPlaybackRecoveryPolicy.action(for: .sessionExpired, canRefresh: true, remoteOriginal: false), .refresh)
        XCTAssertEqual(LongPlaybackRecoveryPolicy.action(for: .sessionExpired, canRefresh: false, remoteOriginal: false), .stop)
    }
    func testCombinedBudgetIsBoundedAndRefreshRunsAtMostOnce() {
        var budget = LongPlaybackRecoveryBudget(); let owner = UUID()
        XCTAssertEqual(budget.claim(owner, action: .reconnect), 1)
        XCTAssertEqual(budget.claim(owner, action: .refresh), 2)
        XCTAssertNil(budget.claim(owner, action: .reconnect))
        budget.reset()
        XCTAssertEqual(budget.claim(owner, action: .refresh), 1)
        XCTAssertNil(budget.claim(owner, action: .refresh))
        XCTAssertEqual(budget.claim(owner, action: .reconnect), 2)
        XCTAssertEqual(budget.claim(UUID(), action: .refresh), 1)
        XCTAssertNil(budget.claim(UUID(), action: .stop))
    }
    func testTracksFollowMeaningWhenNativeIDsChangeAndAmbiguityFails() {
        let old = MediaTrack(id: 2, type: .audio, title: "Original", language: "en")
        var moved = old; moved.id = 8
        XCTAssertEqual(LongPlaybackRecoveryPolicy.selectedTrack(old, in: [moved])?.id, 8)
        var another = moved; another.id = 9
        XCTAssertNil(LongPlaybackRecoveryPolicy.selectedTrack(old, in: [moved, another]))
        var wrong = old; wrong.language = "fr"
        XCTAssertNil(LongPlaybackRecoveryPolicy.selectedTrack(old, in: [wrong]))
    }
    private func media(_ url: String = "https://fixture.invalid/movie.mkv") -> ResolvedMedia {
        .init(url: URL(string: url)!, headers: ["Authorization": "fixture-token"], siteKey: "fixture", sourceName: "fixture", episodeName: "fixture")
    }
    func testBridgeEvidenceContainsNoUpstreamFetchAndNoCredentials() async throws {
        let id = UUID().uuidString, bridge = media("http://127.0.0.1:19978/proxy/media/" + id)
        let control = RecoveryHTTP(status: 200, body: "{\"ok\":true,\"failure\":{\"kind\":\"http\",\"status\":403,\"ageMilliseconds\":10}}")
        let direct = RecoveryHTTP(status: 200)
        let result = await LongPlaybackFailureProbe.observe(media: media(), prepared: bridge, http: direct, control: control)
        XCTAssertEqual(result, .http(403))
        let requests = await control.requests, unused = await direct.requests
        XCTAssertEqual(requests.count, 1); XCTAssertTrue(unused.isEmpty)
        XCTAssertEqual(requests[0].method, .post); XCTAssertNil(requests[0].headers["Authorization"])
        XCTAssertEqual(try JSONSerialization.jsonObject(with: XCTUnwrap(requests[0].body)) as? [String: String], ["sessionID": id])
        XCTAssertEqual(requests[0].retryPolicy.maximumRetries, 0)
    }
    func testExpiredCapabilityAndStaleOrMalformedEvidenceAreDistinct() async {
        let bridge = media("http://127.0.0.1:19978/proxy/media/" + UUID().uuidString)
        for (body, expected): (String, LongPlaybackFailure) in [
            (#"{"ok":true,"failure":{"kind":"non_media_response","status":200,"ageMilliseconds":0}}"#, .nonMedia),
            (#"{"ok":true,"failure":{"kind":"empty_playback_address","status":200,"ageMilliseconds":0}}"#, .emptyAddress),
            (#"{"ok":true,"failure":{"kind":"invalid_range_response","status":206,"ageMilliseconds":0}}"#, .invalidRange),
            ("{\"ok\":true,\"failure\":{\"kind\":\"session_expired\",\"ageMilliseconds\":0}}", .sessionExpired),
            ("{\"ok\":true,\"failure\":{\"kind\":\"http\",\"status\":403,\"ageMilliseconds\":91000}}", .unknown),
            ("{\"ok\":true,\"failure\":null}", .reachable),
            ("broken", .unknown)
        ] {
            let result = await LongPlaybackFailureProbe.observe(media: media(), prepared: bridge, http: RecoveryHTTP(status: 200), control: RecoveryHTTP(status: 200, body: body))
            XCTAssertEqual(result, expected)
        }
    }
    func testDirectProbeIsBoundedReadOnlyAndDoesNotExecuteProvider() async throws {
        let http = RecoveryHTTP(status: 206)
        let result = await LongPlaybackFailureProbe.observe(media: media(), prepared: nil, http: http)
        XCTAssertEqual(result, .reachable)
        let first = await http.first(); let request = try XCTUnwrap(first)
        XCTAssertEqual(request.method, .get); XCTAssertEqual(request.headers["Range"], "bytes=0-0")
        XCTAssertEqual(request.responsePrefixBytes, 1); XCTAssertEqual(request.retryPolicy.maximumRetries, 0)
        XCTAssertEqual(request.totalTimeout, 8)
    }
    func testUnownedLocalURLDoesNotTriggerProbe() async {
        let http = RecoveryHTTP(status: 200)
        let result = await LongPlaybackFailureProbe.observe(media: media("http://127.0.0.1:19999/action"), prepared: nil, http: http)
        XCTAssertEqual(result, .unknown); let requests = await http.requests; XCTAssertTrue(requests.isEmpty)
    }
    func testTransportClassificationDoesNotParsePluginMessages() {
        XCTAssertEqual(LongPlaybackFailureProbe.classify(URLError(.timedOut)), .timeout)
        XCTAssertEqual(LongPlaybackFailureProbe.classify(URLError(.serverCertificateUntrusted)), .tls)
        XCTAssertEqual(LongPlaybackFailureProbe.classify(URLError(.cannotFindHost)), .dns)
        XCTAssertEqual(LongPlaybackFailureProbe.classify(AppError.spider("HTTP 403 timeout expired")), .unknown)
    }
    private func state(position: Double = 123, paused: Bool = false) -> AppState {
        let value = AppState(environment: nil)
        value.seedLongRecoveryForTesting(provider: UnsupportedSiteProvider(site: .init(key: "fixture", name: "Fixture", type: 1, api: "https://fixture.invalid")),
            record: .init(name: "Fixture", sourceKind: .pasted, rawData: Data("{}".utf8)), position: position, paused: paused)
        return value
    }
    private func finished(_ state: AppState) async throws {
        let deadline = Date().addingTimeInterval(7)
        while state.longRecoveryPendingForTesting && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(state.longRecoveryPendingForTesting)
    }
    func testTransientFailureReconnectsOnceWithPausedCheckpointAndIgnoresDuplicateEvent() async throws {
        let state = state(paused: true); var calls = 0
        state.longRecoveryObserveForTesting = { .timeout }
        state.longRecoveryLoadForTesting = { action, checkpoint in
            calls += 1; XCTAssertEqual(action, .reconnect); XCTAssertEqual(checkpoint.position, 123); XCTAssertTrue(checkpoint.paused)
        }
        state.failLongRecoveryForTesting(); state.failLongRecoveryForTesting()
        try await finished(state); XCTAssertEqual(calls, 1)
    }
    func testRepeatedFailureStopsAfterTwoReconnects() async throws {
        let state = state(); var calls = 0
        state.longRecoveryObserveForTesting = { .transport }
        state.longRecoveryLoadForTesting = { _, _ in calls += 1; throw URLError(.networkConnectionLost) }
        state.failLongRecoveryForTesting(); try await finished(state)
        XCTAssertEqual(calls, 2); XCTAssertEqual(state.playbackResolutionState, .failed)
    }
    func testPluginAndUnownedAuthorizationNeverRepeatPlayerContent() async throws {
        for failure: LongPlaybackFailure in [.plugin, .http(403), .tls, .unsupported] {
            let state = state(); var calls = 0
            state.longRecoveryObserveForTesting = { failure }
            state.longRecoveryLoadForTesting = { _, _ in calls += 1 }
            state.failLongRecoveryForTesting(); try await finished(state)
            XCTAssertEqual(calls, 0); XCTAssertEqual(state.playbackResolutionState, .failed)
        }
    }
    func testCloseWhileProbeWaitsCannotRestartPlayback() async throws {
        let state = state(); var calls = 0
        state.longRecoveryObserveForTesting = { try? await Task.sleep(nanoseconds: 150_000_000); return .reachable }
        state.longRecoveryLoadForTesting = { _, _ in calls += 1 }
        state.failLongRecoveryForTesting(); await state.closePlayer()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(calls, 0); XCTAssertFalse(state.isPlayerPresented)
    }
    func testNewPlaybackOwnsLateProbeResult() async throws {
        let state = state(); var calls = 0
        state.longRecoveryObserveForTesting = { try? await Task.sleep(nanoseconds: 150_000_000); return .reachable }
        state.longRecoveryLoadForTesting = { _, _ in calls += 1 }
        state.failLongRecoveryForTesting()
        state.seedLongRecoveryForTesting(provider: UnsupportedSiteProvider(site: .init(key: "other", name: "Other", type: 1, api: "https://other.invalid")), record: .init(name: "Other", sourceKind: .pasted, rawData: Data()), position: 55)
        try await finished(state); XCTAssertEqual(calls, 0); XCTAssertEqual(state.playerSnapshot.position, 55)
    }
    func testSleepCancelsPendingRetryAndWakeRestoresPausedIntent() async throws {
        let state = state(paused: true); var calls = 0
        state.longRecoveryObserveForTesting = { .transport }
        state.longRecoveryLoadForTesting = { _, checkpoint in calls += 1; XCTAssertTrue(checkpoint.paused); XCTAssertEqual(checkpoint.position, 123) }
        state.failLongRecoveryForTesting(); try await Task.sleep(nanoseconds: 20_000_000)
        await state.handleSystemSleep(); XCTAssertEqual(calls, 0)
        await state.handleSystemWake(); try await finished(state); XCTAssertEqual(calls, 1)
    }
    func testSleepDuringRefreshResolutionRetainsTheCapturedOwner() async throws {
        let state = state(paused: true); var calls = 0
        state.longRecoveryObserveForTesting = { .transport }
        state.longRecoveryLoadForTesting = { _, checkpoint in
            calls += 1
            XCTAssertEqual(checkpoint.position, 123); XCTAssertTrue(checkpoint.paused)
            if calls == 1 {
                state.clearActivePlaybackDuringRecoveryForTesting()
                try await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
        state.failLongRecoveryForTesting()
        let deadline = Date().addingTimeInterval(3)
        while calls == 0 && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(calls, 1)
        await state.handleSystemSleep()
        await state.handleSystemWake()
        try await finished(state); XCTAssertEqual(calls, 2)
    }
    func testFiniteReaderFailureCannotMultiplyReconnectOrProbeAttempts() async throws {
        for reason in ["http_503", "http_502", "truncated_range", "read_timeout", "range_transport_failed",
                       "non_media_response", "invalid_range_response", "empty_playback_address", "plugin", "unsupported", "tls", "dns"] {
            let state = state()
            var snapshot = state.playerSnapshot
            snapshot.mediaReadFailureIsFinal = MPVPlaybackErrorPolicy.isFinalReadFailure(reason)
            XCTAssertTrue(snapshot.mediaReadFailureIsFinal)
            state.playerSnapshotState.update(snapshot)
            var attempts = 0
            state.longRecoveryObserveForTesting = { attempts += 1; return .reachable }
            state.longRecoveryLoadForTesting = { _, _ in attempts += 1 }
            state.failLongRecoveryForTesting()
            try await finished(state)
            XCTAssertEqual(attempts, 0)
            XCTAssertNotEqual(MPVPlaybackErrorPolicy.userFacingMessage(nativeMessage: "generic", byteSourceFailure: reason), "generic")
        }
        for reason in [nil, "http_403", "http_410", "http_429"] as [String?] {
            XCTAssertFalse(MPVPlaybackErrorPolicy.isFinalReadFailure(reason))
        }
    }

    func testStartupWithoutConfirmedProgressDoesNotUseLongRecovery() async throws {
        let state = state(position: 0); var calls = 0
        state.longRecoveryObserveForTesting = { calls += 1; return .reachable }
        state.failLongRecoveryForTesting(); try await finished(state); XCTAssertEqual(calls, 0)
    }
}
private actor RecoveryHTTP: HTTPClient {
    let status: Int, body: String
    var requests: [HTTPRequest] = []
    init(status: Int, body: String = "x") { self.status = status; self.body = body }
    func first() -> HTTPRequest? { requests.first }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        return .init(url: request.url, statusCode: status, headers: [:], body: Data(body.utf8))
    }
}
