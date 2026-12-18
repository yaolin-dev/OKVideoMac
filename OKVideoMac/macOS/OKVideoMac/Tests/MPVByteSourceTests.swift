import Foundation
import Network
import XCTest
import OKVideoCore
@testable import OKVideoMac

final class MPVByteSourceTests: XCTestCase {
    private func read(_ source: MPVByteSource, at offset: Int64, count: Int = 1024) async -> Data? {
        await Task.detached {
            guard source.seek(offset) == offset else { return nil }
            var bytes = Data(count: count)
            let n = bytes.withUnsafeMutableBytes { source.read($0.baseAddress!, count: count) }
            guard n >= 0 else { return nil }
            return bytes.prefix(Int(n))
        }.value
    }

    func testAlternatingDistantReadsKeepExactBytesAndBoundedMemory() async throws {
        try await verifyAlternatingReads(mode: .valid)
    }

    func testNetworkBatchesPastPrefetchBoundaryReuseExistingResponses() async throws {
        try await verifyAlternatingReads(mode: .bursty)
    }

    func testSequentialResponseKeepsItsFirstConnectionUntilEOFAndDoesNotClaimSeeking() async throws {
        let fixture = try ByteSourceFixture(mode: .sequential)
        let source = MPVByteSource(url: try await fixture.start(), headers: [:])
        defer { source.cancel(); fixture.close() }
        let opened = await Task.detached { source.open() }.value
        XCTAssertTrue(opened)
        XCTAssertTrue(source.canVerifyRange)
        XCTAssertFalse(source.allowsNativeSeek)
        XCTAssertEqual(source.size(), -1)
        XCTAssertEqual(source.seek(12000), -1)
        let received = await Task.detached { () -> Data? in
            var bytes = Data(), buffer = Data(count: 65536)
            while bytes.count <= ByteSourceFixture.sequentialSize {
                let n = buffer.withUnsafeMutableBytes { source.read($0.baseAddress!, count: 65536) }
                guard n > 0 else { return n == 0 ? bytes : nil }
                bytes.append(buffer.prefix(Int(n)))
            }
            return nil
        }.value
        XCTAssertEqual(received, ByteSourceFixture.data(0, count: ByteSourceFixture.sequentialSize))
        XCTAssertEqual(fixture.requestCount(), 1)
        XCTAssertNil(source.diagnostic)
    }

    func testSavedPositionRequestsVerifiedRangesOnItsFirstConnection() async throws {
        for resume in [false, true] {
            let fixture = try ByteSourceFixture(mode: .deferredRange)
            let source = MPVByteSource(url: try await fixture.start(), headers: [:], requiresRange: resume)
            defer { source.cancel(); fixture.close() }
            let opened = await Task.detached { source.open() }.value
            XCTAssertTrue(opened)
            XCTAssertEqual(source.allowsNativeSeek, resume)
            XCTAssertEqual(fixture.requestCount(), 1, "Do not add a separate startup request")
            if resume {
                let offset = Int64(42 * 1024 * 1024)
                let bytes = await read(source, at: offset)
                XCTAssertEqual(bytes, ByteSourceFixture.data(offset, count: 1024))
                XCTAssertNil(source.diagnostic)
            } else {
                XCTAssertTrue(source.canVerifyRange)
                XCTAssertEqual(source.seek(42 * 1024 * 1024), -1)
            }
        }
    }

    func testSlowConsumerBoundsBothTracksAndCancellationReleasesReaders() async throws {
        let fixture = try ByteSourceFixture(mode: .bursty), source = MPVByteSource(url: try await fixture.start(), headers: [:])
        defer { source.cancel(); fixture.close() }
        let opened = await Task.detached { source.open() }.value
        XCTAssertTrue(opened)
        let second = Int64(48 * 1024 * 1024)
        let secondBytes = await read(source, at: second)
        XCTAssertEqual(secondBytes, ByteSourceFixture.data(second, count: secondBytes?.count ?? 0))
        // Give a fast server time to queue several batches while consumption
        // is paused. Each track keeps its window plus at most 1 MiB of early-prefetch slack.
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertLessThanOrEqual(source.retainedBytes, Int((MPVByteSource.ahead + 1024 * 1024) * 2))
        let firstBytes = await read(source, at: 65536)
        XCTAssertEqual(firstBytes, ByteSourceFixture.data(65536, count: firstBytes?.count ?? 0))
        XCTAssertEqual(fixture.requestCount(), 2)
        source.cancel()
        XCTAssertEqual(source.retainedBytes, 0)
        XCTAssertEqual(source.openReaders, 0)
    }

    private func verifyAlternatingReads(mode: ByteSourceFixture.Mode) async throws {
        let fixture = try ByteSourceFixture(mode: mode), source = MPVByteSource(url: try await fixture.start(), headers: [:])
        defer { source.cancel(); fixture.close() }
        let opened = await Task.detached { source.open() }.value
        XCTAssertTrue(opened)
        for index in 0..<160 {
            let offset = Int64(index / 2) * 512 * 1024 + (index % 2 == 0 ? 0 : 48 * 1024 * 1024)
            let bytes = await read(source, at: offset)
            XCTAssertEqual(bytes, ByteSourceFixture.data(offset, count: bytes?.count ?? 0))
            XCTAssertNotNil(bytes)
            XCTAssertLessThanOrEqual(source.retainedBytes, MPVByteSource.limit)
            XCTAssertLessThanOrEqual(source.openReaders, 2)
        }
        // Revisit evicted bytes, then verify the true end and invalid seeks.
        let revisit = await read(source, at: 64 * 1024)
        XCTAssertEqual(revisit, ByteSourceFixture.data(64 * 1024, count: revisit?.count ?? 0))
        XCTAssertEqual(source.seek(ByteSourceFixture.length), ByteSourceFixture.length)
        var value: UInt8 = 0
        XCTAssertEqual(source.read(&value, count: 1), 0)
        XCTAssertEqual(source.seek(ByteSourceFixture.length + 1), -1)
        XCTAssertEqual(source.seek(-1), -1)
        XCTAssertLessThanOrEqual(fixture.requestCount(), 5, "Contiguous windows must reuse the two active responses")
    }

    func testCancelInterruptsBlockedOpenAndReleasesMemory() async throws {
        let fixture = try ByteSourceFixture(mode: .stall), source = MPVByteSource(url: try await fixture.start(), headers: [:])
        defer { source.cancel(); fixture.close() }
        let job = Task.detached { source.open() }
        try await Task.sleep(nanoseconds: 100_000_000)
        let start = ProcessInfo.processInfo.systemUptime
        source.cancel()
        let opened = await job.value
        XCTAssertFalse(opened)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1)
        XCTAssertEqual(source.retainedBytes, 0)
        XCTAssertEqual(source.openReaders, 0)
    }

    func testAuthTextAndBadRangesFailWithoutFallback() async throws {
        for mode in [ByteSourceFixture.Mode.unauthorized, .text, .wrongRange, .wrongLength] {
            let fixture = try ByteSourceFixture(mode: mode), source = MPVByteSource(url: try await fixture.start(), headers: [:])
            let opened = await Task.detached { source.open() }.value
            XCTAssertFalse(opened)
            XCTAssertFalse(source.mayFallBack)
            XCTAssertNotNil(source.diagnostic)
            source.cancel(); fixture.close()
        }
    }

    func testDelayedMediaBodyKeepsOriginalConnectionBudget() async throws {
        let fixture = try ByteSourceFixture(mode: .delayedBody), source = MPVByteSource(url: try await fixture.start(), headers: [:])
        defer { source.cancel(); fixture.close() }
        let opened = await Task.detached { source.open() }.value
        XCTAssertTrue(opened, source.diagnostic ?? "Media should arrive within the original connection budget")
        XCTAssertNil(source.diagnostic)
        XCTAssertLessThanOrEqual(source.openReaders, 2)
    }

    func testCancelInterruptsBlockedRead() async throws {
        let fixture = try ByteSourceFixture(mode: .blockedRead), source = MPVByteSource(url: try await fixture.start(), headers: [:])
        defer { source.cancel(); fixture.close() }
        let opened = await Task.detached { source.open() }.value
        XCTAssertTrue(opened)
        let reading = Task { await self.read(source, at: 50 * 1024 * 1024) }
        try await Task.sleep(nanoseconds: 100_000_000)
        let start = ProcessInfo.processInfo.systemUptime
        source.cancel()
        let result = await reading.value
        XCTAssertNil(result)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1)
        XCTAssertEqual(source.openReaders, 0)
        XCTAssertEqual(source.retainedBytes, 0)
    }

    func testFailureCauseSurvivesNativeGenericErrorWithoutExposingUnknownDetails() {
        for reason in ["http_401", "http_502", "non_media_response", "read_timeout", "truncated_range", "range_representation_changed"] {
            let message = MPVPlaybackErrorPolicy.userFacingMessage(nativeMessage: "loading failed", byteSourceFailure: reason)
            XCTAssertNotEqual(message, "loading failed")
        }
        XCTAssertEqual(MPVPlaybackErrorPolicy.userFacingMessage(nativeMessage: "loading failed", byteSourceFailure: "untrusted detail"), "loading failed")
    }

    func testLateRedirectAfterCancellationCannotChangeFailureOrFallback() async throws {
        let fixture = try ByteSourceFixture(), source = MPVByteSource(url: try await fixture.start(), headers: [:])
        defer { fixture.close() }
        let opened = await Task.detached { source.open() }.value
        XCTAssertTrue(opened)
        source.cancel()
        let url = URL(string: "http://127.0.0.1/retired")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url)
        source.urlSession(session, task: task, willPerformHTTPRedirection: HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: [:])!, newRequest: URLRequest(url: url)) { request in
            XCTAssertNil(request)
        }
        XCTAssertNil(source.diagnostic)
        XCTAssertFalse(source.mayFallBack)
    }

    func testUnknownContainerAndUnrangedResponseKeepNativeFallback() async throws {
        for mode in [ByteSourceFixture.Mode.unknown, .unranged, .redirect] {
            let fixture = try ByteSourceFixture(mode: mode), source = MPVByteSource(url: try await fixture.start(), headers: [:])
            let opened = await Task.detached { source.open() }.value
            XCTAssertFalse(opened)
            XCTAssertTrue(source.mayFallBack)
            source.cancel(); fixture.close()
        }
    }

    func testShortValidRangeContinuesButTruncationAndETagChangeFail() async throws {
        for mode in [ByteSourceFixture.Mode.short, .truncated, .changed] {
            let fixture = try ByteSourceFixture(mode: mode), source = MPVByteSource(url: try await fixture.start(), headers: [:])
            let opened = await Task.detached { source.open() }.value
            XCTAssertTrue(opened)
            let bytes = await read(source, at: mode == .short ? 128 * 1024 : 50 * 1024 * 1024)
            if mode == .short { XCTAssertNotNil(bytes) }
            else { XCTAssertNil(bytes); XCTAssertNotNil(source.diagnostic); XCTAssertFalse(source.mayFallBack) }
            source.cancel(); fixture.close()
        }
    }

    func testInterruptedRangeResumesAtMissingBytesAndKeepsExactContent() async throws {
        let fixture = try ByteSourceFixture(mode: .interruptedOnce)
        let source = MPVByteSource(url: try await fixture.start(), headers: [:])
        defer { source.cancel(); fixture.close() }
        let opened = await Task.detached { source.open() }.value
        XCTAssertTrue(opened)
        let start: Int64 = 50 * 1024 * 1024
        let first = await read(source, at: start)
        XCTAssertNotNil(first)
        try await Task.sleep(nanoseconds: 150_000_000)
        let resumed = await read(source, at: start + 65536)
        XCTAssertEqual(resumed, ByteSourceFixture.data(start + 65536, count: 1024))
        XCTAssertNil(source.diagnostic)
        XCTAssertLessThanOrEqual(fixture.requestCount(), 3)
    }

    func testFailureOfOldReadDoesNotPoisonNewSeek() async throws {
        let fixture = try ByteSourceFixture(mode: .interruptedOnce)
        let source = MPVByteSource(url: try await fixture.start(), headers: [:])
        defer { source.cancel(); fixture.close() }
        let opened = await Task.detached { source.open() }.value
        XCTAssertTrue(opened)
        let old = await read(source, at: 50 * 1024 * 1024)
        XCTAssertNotNil(old)
        try await Task.sleep(nanoseconds: 150_000_000)
        let current = await read(source, at: 10 * 1024 * 1024)
        XCTAssertEqual(current, ByteSourceFixture.data(10 * 1024 * 1024, count: 1024))
        XCTAssertNil(source.diagnostic)
    }

    func testTemporaryHTTPFailureRetriesButPermanentFailureIsBounded() async throws {
        for mode in [ByteSourceFixture.Mode.unavailableOnce, .unavailableAlways] {
            let fixture = try ByteSourceFixture(mode: mode)
            let source = MPVByteSource(url: try await fixture.start(), headers: [:])
            let opened = await Task.detached { source.open() }.value
            if mode == .unavailableOnce {
                XCTAssertTrue(opened)
                XCTAssertNil(source.diagnostic)
                XCTAssertEqual(fixture.requestCount(), 2)
            } else {
                XCTAssertFalse(opened)
                XCTAssertEqual(source.diagnostic, "http_503")
                XCTAssertEqual(fixture.requestCount(), 3)
            }
            source.cancel(); fixture.close()
        }
    }

    func testSemanticBridgeFailureIsNotRetriedAsAGatewayOutage() async throws {
        for reason in ["non_media_response", "empty_playback_address", "invalid_range_response",
                       "plugin", "unsupported", "dns", "tls"] {
            let fixture = try ByteSourceFixture(mode: .gateway(reason))
            let source = MPVByteSource(url: try await fixture.start(), headers: [:])
            let opened = await Task.detached { source.open() }.value
            XCTAssertFalse(opened)
            XCTAssertFalse(source.mayFallBack)
            XCTAssertEqual(source.diagnostic, reason)
            XCTAssertEqual(fixture.requestCount(), 1, "Do not repeat a failed provider action automatically")
            source.cancel(); fixture.close()
        }
    }

    func testUnknownGatewayReasonRemainsBoundedAndNotImplementedIsTerminal() async throws {
        for mode in [ByteSourceFixture.Mode.gateway("unrecognized"), .notImplemented] {
            let fixture = try ByteSourceFixture(mode: mode)
            let source = MPVByteSource(url: try await fixture.start(), headers: [:])
            defer { source.cancel(); fixture.close() }
            let opened = await Task.detached { source.open() }.value
            XCTAssertFalse(opened)
            XCTAssertEqual(source.diagnostic, mode == .notImplemented ? "http_501" : "http_502")
            XCTAssertEqual(fixture.requestCount(), mode == .notImplemented ? 1 : 3)
        }
    }

    func testSeekCountsOnlyDemandedBytesAfterSlowRetryAndIgnoresCacheAndPrefetch() async throws {
        let fixture = try ByteSourceFixture(mode: .slowRetry)
        let source = MPVByteSource(url: try await fixture.start(), headers: [:])
        defer { source.cancel(); fixture.close() }
        let opened = await Task.detached { source.open() }.value
        XCTAssertTrue(opened)
        source.beginSeek(generation: 1)
        XCTAssertEqual(source.seekProgress(generation: 1), 0)
        let offset: Int64 = 50 * 1024 * 1024
        let first = await read(source, at: offset)
        let data = try XCTUnwrap(first)
        XCTAssertEqual(data, ByteSourceFixture.data(offset, count: data.count))
        XCTAssertGreaterThan(data.count, 0)
        let progress = source.seekProgress(generation: 1)
        XCTAssertEqual(progress, UInt64(data.count))
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(source.seekProgress(generation: 1), progress, "Speculative bytes must not extend seek deadlines")
        XCTAssertEqual(fixture.requestCount(), 3, "One opening request, one failed range and one retry")
        source.beginSeek(generation: 2)
        let cached = await read(source, at: offset, count: data.count)
        XCTAssertEqual(cached, data)
        XCTAssertEqual(source.seekProgress(generation: 1), 0)
        XCTAssertEqual(source.seekProgress(generation: 2), 0)
        let next = await read(source, at: 20 * 1024 * 1024)
        XCTAssertNotNil(next)
        XCTAssertGreaterThan(source.seekProgress(generation: 2), 0)
        source.cancel()
        XCTAssertEqual(source.seekProgress(generation: 2), 0)
    }

    func testRetiredBlockedReadAndTerminalResponseCannotOwnTheNewSeek() async throws {
        for mode in [ByteSourceFixture.Mode.holdBytes, .holdFailure] {
            let fixture = try ByteSourceFixture(mode: mode)
            let source = MPVByteSource(url: try await fixture.start(), headers: [:])
            defer { source.cancel(); fixture.close() }
            let opened = await Task.detached { source.open() }.value
            XCTAssertTrue(opened)
            source.beginSeek(generation: 1)
            let old = Task { await self.read(source, at: 50 * 1024 * 1024) }
            for _ in 0..<200 where !fixture.hasPendingResponse() {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertTrue(fixture.hasPendingResponse())
            source.beginSeek(generation: 2)
            if mode == .holdBytes {
                fixture.releaseResponse()
                _ = await old.value
                XCTAssertEqual(source.seekProgress(generation: 2), 0)
            }
            // The new offset is inside the old reader's speculative window.
            // A still-unanswered old range must not be adopted by the new seek.
            let offset: Int64 = mode == .holdFailure ? 50 * 1024 * 1024 + 65536 : 10 * 1024 * 1024
            let current = Task { await self.read(source, at: offset) }
            if mode == .holdFailure {
                for _ in 0..<200 where fixture.requestCount() < 3 {
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                XCTAssertEqual(fixture.requestCount(), 3)
                fixture.releaseResponse()
                _ = await old.value
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let result = await current.value
            let data = try XCTUnwrap(result)
            XCTAssertEqual(data, ByteSourceFixture.data(offset, count: data.count))
            XCTAssertEqual(source.seekProgress(generation: 1), 0)
            XCTAssertEqual(source.seekProgress(generation: 2), UInt64(data.count))
            let cached = await read(source, at: offset, count: data.count)
            XCTAssertEqual(cached, data)
            XCTAssertNil(source.diagnostic)
            XCTAssertEqual(fixture.requestCount(), 3)
        }
    }

    func testLateSuccessfulRangeCannotSeedNewSeekCacheOrValidator() async throws {
        let fixture = try ByteSourceFixture(mode: .competingRanges)
        let source = MPVByteSource(url: try await fixture.start(), headers: [:])
        defer { source.cancel(); fixture.close() }
        let opened = await Task.detached { source.open() }.value
        XCTAssertTrue(opened)
        let offset: Int64 = 50 * 1024 * 1024
        source.beginSeek(generation: 1)
        let old = Task { await self.read(source, at: offset) }
        for _ in 0..<200 where !fixture.hasPendingResponse() {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(fixture.hasPendingResponse())
        source.beginSeek(generation: 2)
        let current = Task { await self.read(source, at: offset) }
        for _ in 0..<200 where !fixture.hasCompetingResponse() {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(fixture.hasCompetingResponse())
        // Both requests name the same range. The retired one responds first
        // with a different payload and ETag, after the second seek has begun.
        fixture.releaseResponse()
        try await Task.sleep(nanoseconds: 100_000_000)
        fixture.releaseCompetingResponse()
        let stale = await old.value
        XCTAssertNil(stale)
        let result = await current.value
        let data = try XCTUnwrap(result)
        XCTAssertGreaterThan(data.count, 0)
        let expected = ByteSourceFixture.data(offset, count: data.count)
        XCTAssertEqual(data, expected)
        let cached = await read(source, at: offset, count: data.count)
        XCTAssertEqual(cached, expected)
        let followUp = await read(source, at: 20 * 1024 * 1024)
        XCTAssertNotNil(followUp, "A retired validator must not reject a later current range")
        XCTAssertNil(source.diagnostic)
    }

    func testRangeVerificationDoesNotRepeatFailure() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RangeProofFixture.self]
        for status in [502, 503] {
            let url = URL(string: "http://127.0.0.1:19978/v1/media-sessions/synthetic/\(status)")!
            let media = ResolvedMedia(url: url, headers: [:], siteKey: "synthetic", sourceName: "Synthetic", episodeName: "Media")
            let before = RangeProofFixture.requestCount
            do {
                let result = try await MPVByteSource.verifySeekRange(media, configuration: config)
                XCTAssertFalse(result)
                XCTAssertEqual(status, 502)
            } catch let error as URLError {
                XCTAssertEqual(error.code, .resourceUnavailable)
                XCTAssertEqual(status, 503)
            }
            XCTAssertEqual(RangeProofFixture.requestCount - before, 1)
        }
    }

    func testAdapterAdmissionDoesNotChangeOtherTransports() {
        var media = ResolvedMedia(url: URL(string: "http://127.0.0.1:19978/v1/media-sessions/synthetic/media")!, headers: [:], siteKey: "synthetic", sourceName: "Synthetic", episodeName: "Media")
        media.transportProfile = .tvBox; media.format = "video/mp4"
        XCTAssertTrue(MPVByteSourceRegistry.accepts(media))
        media.format = "application/vnd.apple.mpegurl"
        XCTAssertFalse(MPVByteSourceRegistry.accepts(media))
        media.format = "video/mp4"; media.url = URL(string: "https://media.example.invalid/video.mp4")!
        XCTAssertFalse(MPVByteSourceRegistry.accepts(media))
    }
}

private final class RangeProofFixture: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var requests = 0
    static var requestCount: Int { lock.lock(); defer { lock.unlock() }; return requests }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.requests += 1; Self.lock.unlock()
        XCTAssertEqual(request.httpMethod, "HEAD")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=0-0")
        let status = Int(request.url!.lastPathComponent)!
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["X-OKVideoMac-Media-Failure": "plugin"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class ByteSourceFixture: @unchecked Sendable {
    enum Mode: Equatable { case valid, bursty, sequential, deferredRange, stall, blockedRead, delayedBody, unauthorized, text, wrongRange, wrongLength, unknown, unranged, redirect, short, truncated, changed, interruptedOnce, unavailableOnce, unavailableAlways, gateway(String), notImplemented, slowRetry, holdBytes, holdFailure, competingRanges }
    static let sequentialSize = 5 * 1024 * 1024 + 17
    static let length: Int64 = 96 * 1024 * 1024
    private let mode: Mode
    private let listener: NWListener
    private let queue = DispatchQueue(label: "ByteSourceFixture")
    private var connections: [NWConnection] = []
    private var requests = 0
    private var pendingResponse: (() -> Void)?
    private var competingResponse: (() -> Void)?
    func hasPendingResponse() -> Bool { queue.sync { pendingResponse != nil } }
    func releaseResponse() { queue.sync { pendingResponse?(); pendingResponse = nil } }
    func hasCompetingResponse() -> Bool { queue.sync { competingResponse != nil } }
    func releaseCompetingResponse() { queue.sync { competingResponse?(); competingResponse = nil } }
    private var didInterrupt = false
    func requestCount() -> Int { queue.sync { requests } }
    init(mode: Mode = .valid) throws {
        self.mode = mode
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }
    static func data(_ offset: Int64, count: Int) -> Data {
        var bytes = Data()
        var cursor = offset
        while bytes.count < count {
            let n = min(count - bytes.count, 65536 - Int(cursor % 65536))
            bytes.append(Data(repeating: UInt8((cursor / 65536) % 251), count: n))
            cursor += Int64(n)
        }
        if offset == 0 && count >= 12 { bytes.replaceSubrange(0..<12, with: [0, 0, 0, 24, 102, 116, 121, 112, 105, 115, 111, 109]) }
        return bytes
    }
    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(self.listener.port!.rawValue)/media")!)
                case .failed(let error): self.listener.stateUpdateHandler = nil; continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                self.connections.append(connection); connection.start(queue: self.queue); self.receive(connection, Data())
            }
            listener.start(queue: queue)
        }
    }
    private func receive(_ connection: NWConnection, _ previous: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] bytes, _, done, error in
            guard let self, error == nil else { connection.cancel(); return }
            let data = previous + (bytes ?? Data())
            guard data.count < 65536 else { connection.cancel(); return }
            guard data.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if done { connection.cancel() } else { self.receive(connection, data) }; return
            }
            guard self.mode != .stall else { return }
            self.requests += 1
            func gateway(_ reason: String, status: Int = 502) {
                let header = "HTTP/1.1 \(status) Gateway Error\r\nContent-Type: text/plain\r\nContent-Length: 0\r\nX-OKVideoMac-Media-Failure: \(reason)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(header.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
            if case .gateway(let reason) = self.mode { gateway(reason); return }
            if self.mode == .notImplemented { gateway("plugin", status: 501); return }
            if self.mode == .slowRetry, self.requests == 2 { gateway("unrecognized"); return }
            if self.mode == .holdFailure, self.requests == 2 {
                self.pendingResponse = { gateway("non_media_response") }; return
            }
            let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
            let sequential = self.mode == .sequential || (self.mode == .deferredRange
                && lines.contains { $0.lowercased() == "x-okvideomac-range-proof: on-demand-v1" })
            let value = lines.first { $0.lowercased().hasPrefix("range:") }?.split(separator: "=").last?.split(separator: "-").first
            let start = value.flatMap { Int64($0) } ?? 0
            if self.mode == .competingRanges {
                let index = self.requests
                let count = Int(min(65536, Self.length - start))
                let tag = index == 1 ? "" : index == 2 ? "ETag: \"old\"\r\n" : "ETag: \"current\"\r\n"
                let range = "Content-Range: bytes \(start)-\(start + Int64(count) - 1)/\(Self.length)\r\n"
                let header = "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nContent-Length: \(count)\r\n\(range)\(tag)Connection: close\r\n\r\n"
                let body = index == 2 ? Data(repeating: 25, count: count) : Self.data(start, count: count)
                let send = {
                    connection.send(content: Data(header.utf8) + body,
                                    completion: .contentProcessed { _ in connection.cancel() })
                }
                if index == 2 { self.pendingResponse = send }
                else if index == 3 { self.competingResponse = send }
                else { send() }
                return
            }
            guard self.mode != .blockedRead || start == 0 else { return }
            let end = sequential ? Int64(Self.sequentialSize) : self.mode == .short ? min(Self.length, start + 65536) : Self.length
            let unavailable = self.mode == .unavailableAlways || (self.mode == .unavailableOnce && self.requests == 1)
            let status = unavailable ? "503 Service Unavailable" : self.mode == .unauthorized ? "401 Unauthorized" : self.mode == .redirect ? "302 Found" : self.mode == .unranged || self.mode == .text ? "200 OK" : "206 Partial Content"
            let type = self.mode == .text ? "text/plain" : "video/mp4"
            let rangeStart = self.mode == .wrongRange ? start + 1 : start
            let range = "Content-Range: bytes \(rangeStart)-\(end-1)/\(Self.length)\r\n"
            let size = end-start + (self.mode == .wrongLength ? 1 : 0)
            let interrupt = self.mode == .interruptedOnce && start >= 50 * 1024 * 1024 && !self.didInterrupt
            if interrupt { self.didInterrupt = true }
            let etag = self.mode == .changed && start > 0 ? "second" : "first"
            let framing = sequential ? "X-OKVideoMac-Range-Proof: sequential-v1\r\n" : "Content-Length: \(size)\r\n\(range)"
            let header = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\n\(framing)ETag: \"\(etag)\"\r\nLocation: /other\r\nConnection: close\r\n\r\n"
            let sendResponse = {
                connection.send(content: Data(header.utf8), completion: .contentProcessed { error in
                    guard error == nil else { connection.cancel(); return }
                    let delay = self.mode == .delayedBody ? 13.5 : self.mode == .slowRetry && start > 0 ? 0.1 : 0
                    self.queue.asyncAfter(deadline: .now() + delay) {
                        self.send(connection, start, self.mode == .truncated && start > 0 ? start : interrupt ? start + 65536 : end)
                    }
                })
            }
            if self.mode == .holdBytes, self.requests == 2 { self.pendingResponse = sendResponse }
            else { sendResponse() }
        }
    }
    private func send(_ connection: NWConnection, _ offset: Int64, _ end: Int64) {
        guard offset < end else { connection.cancel(); return }
        let count = Int(min(mode == .bursty ? 393217 : 65536, end-offset))
        let data = mode == .unknown ? Data(repeating: 0, count: count) : Self.data(offset, count: count)
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard error == nil, let self else { connection.cancel(); return }
            self.queue.asyncAfter(deadline: .now() + 0.001) { self.send(connection, offset + Int64(count), end) }
        })
    }
    func close() { queue.sync { pendingResponse = nil; competingResponse = nil; listener.cancel(); connections.forEach { $0.cancel() }; connections.removeAll() } }
}
