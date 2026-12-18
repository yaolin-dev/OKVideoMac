import Foundation
import XCTest
@testable import OKVideoCore

final class SourceTimeshiftPlaybackTests: XCTestCase {
    private let now: Int64 = 1_700_000_100_000
    private func configuration() throws -> PlaybackTimeshift {
        try XCTUnwrap(PlaybackTimeshift(urlTemplate: "https://provider.invalid/seek?t={time}",
            startMilliseconds: now - 100_000, windowMilliseconds: 60_000))
    }
    private func json(_ value: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(value.utf8))
    }

    func testLiveAnchorWaitsForReadyAndRemainsStableWhilePaused() throws {
        var timeline = try XCTUnwrap(SourceTimeshiftTimeline(configuration: configuration()))
        XCTAssertEqual(timeline.presentation(nativePosition: 0, ready: false, nowMilliseconds: now)?.position, 60)
        XCTAssertEqual(timeline.presentation(nativePosition: 8, ready: true, nowMilliseconds: now + 10_000)?.position, 60)
        XCTAssertEqual(timeline.presentation(nativePosition: 10, ready: true, nowMilliseconds: now + 12_000)?.position, 60)
        // A paused native clock falls behind a window that continues moving.
        XCTAssertEqual(timeline.presentation(nativePosition: 10, ready: true, nowMilliseconds: now + 22_000)?.position, 50)
        XCTAssertEqual(timeline.presentation(nativePosition: 10, ready: true, nowMilliseconds: now + 100_000)?.position, 0)
    }

    func testReplayUsesRequestedEpochAndNativePositionNotWallClock() throws {
        var timeline = try XCTUnwrap(SourceTimeshiftTimeline(configuration: configuration(), requestedTimeMilliseconds: now - 30_000))
        XCTAssertTrue(timeline.isReplaying)
        let value = try XCTUnwrap(timeline.presentation(nativePosition: 5.25, ready: true, nowMilliseconds: now + 10_000))
        XCTAssertEqual(value.position, 25.25)
        XCTAssertEqual(value.duration, 60)
        timeline.sourceRestarted()
        XCTAssertEqual(timeline.presentation(nativePosition: 5.25, ready: true, nowMilliseconds: now + 10_000), value)
    }

    func testReplayPrefersProviderHLSWindowStartWhenAvailable() throws {
        var timeline = try XCTUnwrap(SourceTimeshiftTimeline(configuration: configuration(), requestedTimeMilliseconds: now - 30_000))
        XCTAssertEqual(timeline.presentation(nativePosition: 5, ready: true, nowMilliseconds: now,
            sourceWindowStartMilliseconds: now - 50_000)?.position, 15)
    }

    func testLiveRestartReanchorsAndGrowingWindowClamps() throws {
        let config = try XCTUnwrap(PlaybackTimeshift(urlTemplate: "https://provider.invalid/{time}", startMilliseconds: now - 5_000, windowMilliseconds: 60_000))
        var timeline = try XCTUnwrap(SourceTimeshiftTimeline(configuration: config))
        XCTAssertEqual(timeline.presentation(nativePosition: 50, ready: true, nowMilliseconds: now)?.duration, 5)
        timeline.sourceRestarted()
        XCTAssertEqual(timeline.presentation(nativePosition: 2, ready: true, nowMilliseconds: now + 10_000)?.position, 15)
        XCTAssertEqual(timeline.presentation(nativePosition: 999, ready: true, nowMilliseconds: now + 11_000)?.position, 16)
    }

    func testInvalidTimesDoNotProduceTimelineOrOverflow() throws {
        let config = try configuration()
        XCTAssertNil(SourceTimeshiftTimeline(configuration: config, requestedTimeMilliseconds: -1))
        var timeline = try XCTUnwrap(SourceTimeshiftTimeline(configuration: config))
        for position: Double in [-1, .infinity, .nan, .greatestFiniteMagnitude] {
            XCTAssertNil(timeline.presentation(nativePosition: position, ready: true, nowMilliseconds: now))
        }
        XCTAssertNil(timeline.presentation(nativePosition: 0, ready: true, nowMilliseconds: config.startMilliseconds))
        XCTAssertNil(SourceTimeshiftTimeline.milliseconds(Date(timeIntervalSince1970: .infinity)))
        XCTAssertEqual(SourceTimeshiftTimeline.milliseconds(Date(timeIntervalSince1970: 123.125)), 123_125)
    }

    func testSeekSelectsReplayMillisecondsOrZeroAtLiveEdge() throws {
        let config = try configuration()
        XCTAssertEqual(config.seekTimeMilliseconds(position: 12.25, nowMilliseconds: now), now - 47_750)
        XCTAssertEqual(config.seekTimeMilliseconds(position: -1, nowMilliseconds: now), now - 60_000)
        XCTAssertEqual(config.seekTimeMilliseconds(position: 60, nowMilliseconds: now), 0)
        XCTAssertEqual(config.seekTimeMilliseconds(position: 61, nowMilliseconds: now), 0)
        XCTAssertNil(config.seekTimeMilliseconds(position: .nan, nowMilliseconds: now))
    }

    func testResultPrefixHeadersAndFormatAreUsedWithoutTreatingEndpointAsMedia() throws {
        let media = try SourceTimeshiftResolver.decode(json(#"{"url":"clip.m3u8","playUrl":"https://media.invalid/","parse":0,"header":{"Referer":"https://provider.invalid/","Cookie":"sid=owned"},"format":"application/vnd.apple.mpegurl"}"#))
        XCTAssertEqual(media.url.absoluteString, "https://media.invalid/clip.m3u8")
        XCTAssertEqual(media.headers["referer"], "https://provider.invalid/")
        XCTAssertEqual(media.headers["Cookie"], "sid=owned")
        XCTAssertEqual(media.format, "application/vnd.apple.mpegurl")
    }

    func testResultRejectsProviderErrorParsingMissingAndUnsafeURLs() throws {
        for raw in [#"{"url":"https://media.invalid/a.m3u8","msg":"login required"}"#,
                    #"{"url":"https://media.invalid/a.m3u8","parse":1}"#,
                    #"{"url":"https://media.invalid/a.m3u8","jx":1}"#,
                    #"{"url":""}"#, #"{}"#, #"{"url":"relative.m3u8"}"#,
                    #"{"url":"file:///tmp/local"}"#, #"{"url":"javascript:alert(1)"}"#] {
            XCTAssertThrowsError(try SourceTimeshiftResolver.decode(json(raw)), raw)
        }
    }

    func testResultRetainsAllSupportedDirectNetworkMediaSchemes() throws {
        for scheme in ["http", "https", "rtsp", "rtmp", "rtmps", "rtp", "udp"] {
            let url = "\(scheme)://media.invalid/stream"
            let media = try SourceTimeshiftResolver.decode(.object(["url": .string(url), "parse": .integer(0)]))
            XCTAssertEqual(media.url.absoluteString, url)
        }
    }

    func testNonHTTPEndpointIsRejectedBeforeAnyNetworkCall() async throws {
        let client = TimeshiftFixtureHTTP(body: Data())
        do {
            _ = try await SourceTimeshiftResolver(httpClient: client).resolve(endpoint: URL(string: "rtsp://provider.invalid/seek")!)
            XCTFail("Control endpoint must be HTTP/HTTPS")
        } catch { }
        let requests = await client.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testHTTPRequestsAreBoundedSingleGETWithoutMediaCredentials() async throws {
        let client = TimeshiftFixtureHTTP(body: Data(#"{"url":"https://media.invalid/live.m3u8","parse":0}"#.utf8))
        let endpoint = try XCTUnwrap(configuration().endpoint(atMilliseconds: 0))
        let media = try await SourceTimeshiftResolver(httpClient: client).resolve(endpoint: endpoint)
        XCTAssertEqual(media.url.host, "media.invalid")
        let requests = await client.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.method, .get)
        XCTAssertEqual(request.url, endpoint)
        XCTAssertTrue(request.headers.dictionary.isEmpty)
        XCTAssertEqual(request.maximumResponseBytes, SourceTimeshiftResolver.maximumResponseBytes)
        XCTAssertEqual(request.totalTimeout, 15)
        XCTAssertEqual(request.retryPolicy, .none)
    }

    func testHTTPRejectsFailureEmptyMalformedAndOversizedBodies() async throws {
        for (status, body) in [(503, Data("unavailable".utf8)), (204, Data()), (200, Data("not json".utf8)),
                               (200, Data(repeating: 32, count: SourceTimeshiftResolver.maximumResponseBytes + 1))] {
            let client = TimeshiftFixtureHTTP(body: body, status: status)
            do {
                _ = try await SourceTimeshiftResolver(httpClient: client).resolve(endpoint: configuration().endpoint(atMilliseconds: 0)!)
                XCTFail("Accepted invalid Result \(status)")
            } catch { }
            let count = await client.requests.count
            XCTAssertEqual(count, 1)
        }
    }

    func testCancellationAfterResponseDoesNotPublishMedia() async throws {
        let client = TimeshiftFixtureHTTP(body: Data(#"{"url":"https://media.invalid/live.m3u8"}"#.utf8), delay: true)
        let endpoint = try XCTUnwrap(configuration().endpoint(atMilliseconds: 0))
        let task = Task { try await SourceTimeshiftResolver(httpClient: client).resolve(endpoint: endpoint) }
        while await client.requests.isEmpty { await Task.yield() }
        task.cancel()
        await client.release()
        do { _ = try await task.value; XCTFail("Cancelled response escaped") }
        catch is CancellationError { }
    }

    func testSessionRejectsStaleSeeksAndNativeEventsAfterReplacement() throws {
        let original = UUID(), replacement = UUID()
        var session = try XCTUnwrap(SourceTimeshiftPlaybackSession(configuration: configuration(), requestID: original, nowMilliseconds: now))
        let first = try XCTUnwrap(session.beginSeek(position: 5, nowMilliseconds: now))
        let second = try XCTUnwrap(session.beginSeek(position: 15, nowMilliseconds: now))
        XCTAssertFalse(session.beginApplying(first, requestID: UUID()))
        XCTAssertFalse(session.finish(first))
        XCTAssertTrue(session.beginApplying(second, requestID: replacement))
        XCTAssertNil(session.beginSeek(position: 25, nowMilliseconds: now))
        XCTAssertNil(session.observe(.init(status: .playing, position: 900), requestID: original, nowMilliseconds: now))
        let snapshot = try XCTUnwrap(session.observe(.init(status: .paused, position: 2), requestID: replacement, nowMilliseconds: now))
        XCTAssertEqual(snapshot.position, 17)
        XCTAssertEqual(snapshot.seekTarget, 15)
        XCTAssertTrue(snapshot.isSeeking)
        XCTAssertFalse(snapshot.historyProgressIsReliable)
        XCTAssertTrue(session.finish(second))
        XCTAssertFalse(try XCTUnwrap(session.presentation(nowMilliseconds: now)).isSeeking)
        XCTAssertNil(session.presentation(nowMilliseconds: now)?.seekTarget)
    }

    func testHTTPFailureKeepsNativePositionAndRollbackUsesNativeNotWindowPosition() throws {
        let owner = UUID()
        var session = try XCTUnwrap(SourceTimeshiftPlaybackSession(configuration: configuration(), requestID: owner, nowMilliseconds: now))
        _ = session.observe(.init(status: .paused, position: 4, duration: 1_000), requestID: owner, nowMilliseconds: now)
        let operation = try XCTUnwrap(session.beginSeek(position: 30, nowMilliseconds: now))
        XCTAssertTrue(session.finish(operation))
        XCTAssertEqual(session.nativeSnapshot.position, 4)
        XCTAssertEqual(session.presentation(nowMilliseconds: now + 1_000)?.position, 59)
        let restored = session.restored(requestID: UUID())
        XCTAssertNotEqual(restored.requestID, owner)
        XCTAssertEqual(restored.nativeSnapshot.position, 4)
        XCTAssertNil(restored.operation)
        XCTAssertFalse(restored.isApplying)
    }

    func testInvalidOrAbsentWindowDoesNotActivateSession() throws {
        XCTAssertNil(SourceTimeshiftPlaybackSession(configuration: nil, requestID: UUID(), nowMilliseconds: now))
        let config = try configuration()
        XCTAssertNil(SourceTimeshiftPlaybackSession(configuration: config, requestID: UUID(), nowMilliseconds: config.startMilliseconds))
    }
}

private actor TimeshiftFixtureHTTP: HTTPClient {
    let body: Data
    let status: Int
    let delay: Bool
    var requests: [HTTPRequest] = []
    private var continuation: CheckedContinuation<Void, Never>?
    init(body: Data, status: Int = 200, delay: Bool = false) {
        self.body = body; self.status = status; self.delay = delay
    }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        if delay { await withCheckedContinuation { continuation = $0 } }
        return .init(url: request.url, statusCode: status, headers: [:], body: body)
    }
    func release() { continuation?.resume(); continuation = nil }
}
