import XCTest
@testable import OKVideoCore

final class NativePlaybackRequirementsTests: XCTestCase {
    private let secret = "LICENSE-SECRET-DO-NOT-LOG"
    private func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
    private func candidate(_ result: SitePlaybackResult) -> PlaybackCandidate {
        .init(siteKey: "s", siteName: "Site", sourceName: "Line", episodeName: "Episode", result: result)
    }
    private func failed(_ events: [PlaybackResolutionEvent]) -> String {
        events.compactMap { if case .failed(let message) = $0 { return message }; return nil }.joined()
    }
    func testEmptyPlaceholdersDoNotDeclareDRMAndKnownSchemesHaveSafeLabels() throws {
        for value: JSONValue? in [nil, .null, .object([:]), .string(" "), try json(#"{"type":"","key":"","header":{},"forceKey":false}"#)] {
            XCTAssertNil(NativePlaybackRequirements.drmIssue(value))
        }
        for (raw, expected) in [("com.widevine.alpha", "Widevine"), ("PlayReady", "PlayReady"), ("org.w3.clearkey", "ClearKey")] {
            XCTAssertEqual(NativePlaybackRequirements.drmIssue(.object(["type": .string(raw)])), .drm(expected))
        }
    }
    func testKeyOnlyUnknownAndMalformedRequirementsNeverExposeValues() {
        for value in [JSONValue.object(["key": .string(secret)]), .object(["type": .string(secret), "header": .object(["Authorization": .string(secret)])]), .array([.string(secret)]), .bool(true)] {
            let issue = NativePlaybackRequirements.drmIssue(value)
            XCTAssertNotNil(issue)
            XCTAssertFalse(issue!.localizedDescription.contains(secret))
        }
    }
    func testProviderDRMStopsBeforeParserProbeAndPlayerEvenWithoutParser() async {
        for parsers: [ParseConfiguration] in [[], [.init(name: "JSON", type: 1, url: "https://parser.invalid/")]] {
            let resolver = PlaybackResolver(parseExecutor: CapabilityParser(), mediaProbe: CapabilityProbe(allowed: false))
            let result = SitePlaybackResult(url: "opaque-input", needsParsing: true, flag: "",
                drm: .object(["type": .string("widevine"), "key": .string(secret)]))
            var events: [PlaybackResolutionEvent] = []
            for await event in resolver.resolve(.init(candidates: [candidate(result)], parsers: parsers), mediaLoader: { _, _ in XCTFail("DRM must not reach player") }) { events.append(event) }
            XCTAssertTrue(failed(events).contains("Widevine"))
            XCTAssertFalse(failed(events).contains(secret))
        }
    }
    func testParsedDRMCannotBeDroppedBeforeProbeOrPlayer() async {
        let parsed = ParsedMedia(url: URL(string: "https://media.invalid/video.mpd")!, drm: .object(["type": .string("clearkey")]))
        let resolver = PlaybackResolver(parseExecutor: CapabilityParser(result: parsed), mediaProbe: CapabilityProbe(allowed: false))
        var events: [PlaybackResolutionEvent] = []
        for await event in resolver.resolve(.init(candidates: [candidate(.init(url: "opaque", needsParsing: true, flag: ""))],
            parsers: [.init(name: "fixture", type: 1, url: "")]), mediaLoader: { _, _ in XCTFail() }) { events.append(event) }
        XCTAssertTrue(failed(events).contains("ClearKey"))
    }
    func testJSONParsersRejectTopLevelAndNestedDRMWithoutLeakingLicense() async throws {
        for raw in [#"{"url":"https://m.invalid/a.mpd","drm":{"key":"SECRET"}}"#,
                    #"{"data":{"url":"https://m.invalid/a.mpd","drm":{"type":"playready","key":"SECRET"}}}"#,
                    #"{"drm":{"key":"SECRET"},"data":{"url":"https://m.invalid/a.mpd","drm":null}}"#] {
            let parser = JSONParseExecutor(httpClient: CapabilityHTTP(body: Data(raw.utf8)))
            do { _ = try await parser.resolve(parser: .init(name: "fixture", type: 1, url: "https://p.invalid/"), inputURL: "id", headers: [:]); XCTFail() }
            catch { XCTAssertTrue(error is NativePlaybackRequirementError); XCTAssertFalse(error.localizedDescription.contains("SECRET")) }
        }
    }
    func testOnlyFinalDownloadURLsAreRejectedAndNativeStreamsRemainAllowed() async throws {
        for raw in ["magnet:?xt=urn:btih:SECRET", "thunder://SECRET", "ed2k://SECRET", "https://m.invalid/movie.TORRENT?token=SECRET"] {
            XCTAssertThrowsError(try NativePlaybackRequirements.validate(url: XCTUnwrap(URL(string: raw)))) { error in
                XCTAssertEqual(error as? NativePlaybackRequirementError, .downloadTask)
                XCTAssertFalse(error.localizedDescription.contains("SECRET"))
            }
            let body = try JSONEncoder().encode(JSONValue.object(["url": .string(raw)]))
            do { _ = try await JSONParseExecutor(httpClient: CapabilityHTTP(body: body)).resolve(parser: .init(name: "p", type: 1, url: "https://p.invalid/"), inputURL: "id", headers: [:]); XCTFail() }
            catch { XCTAssertEqual(error as? NativePlaybackRequirementError, .downloadTask) }
        }
        for raw in ["https://m.invalid/a.mpd", "http://m.invalid/stream", "rtsp://m.invalid/live", "udp://239.1.1.1:1234", "file:///tmp/movie.iso"] {
            XCTAssertNoThrow(try NativePlaybackRequirements.validate(url: XCTUnwrap(URL(string: raw))))
        }
    }
    func testOpaqueMagnetInputCanBeResolvedByExistingParserToClearMedia() async {
        let parsed = ParsedMedia(url: URL(string: "https://m.invalid/clear.mp4")!)
        let resolver = PlaybackResolver(parseExecutor: CapabilityParser(result: parsed), mediaProbe: CapabilityProbe(allowed: true))
        var resolved = false
        for await event in resolver.resolve(.init(candidates: [candidate(.init(url: "magnet:?xt=opaque-provider-id", needsParsing: true, flag: ""))],
            parsers: [.init(name: "fixture", type: 1, url: "")])) {
            if case .resolved = event { resolved = true }
        }
        XCTAssertTrue(resolved)
    }
    func testUnsupportedCandidateDoesNotPreventNextClearCandidate() async {
        let resolver = PlaybackResolver(parseExecutor: CapabilityParser(), mediaProbe: CapabilityProbe(allowed: true))
        var resolved = false
        let encrypted = candidate(.init(url: "https://m.invalid/drm.mpd", needsParsing: false, flag: "", drm: .object(["type": .string("widevine")])))
        let clear = candidate(.init(url: "https://m.invalid/clear.mp4", needsParsing: false, flag: ""))
        for await event in resolver.resolve(.init(candidates: [encrypted, clear], parsers: [])) {
            if case .resolved(let media) = event { resolved = media.url.lastPathComponent == "clear.mp4" }
        }
        XCTAssertTrue(resolved)
    }
}
private struct CapabilityParser: ParseExecutor {
    var result: ParsedMedia? = nil
    func resolve(parser: ParseConfiguration, inputURL: String, headers: HTTPHeaders) async throws -> ParsedMedia {
        guard let result else { XCTFail("No parser should run for a known unsupported requirement"); throw CancellationError() }
        return result
    }
}
private struct CapabilityProbe: MediaProbe {
    let allowed: Bool
    func validate(url: URL, headers: HTTPHeaders) async throws -> Bool { XCTAssertTrue(allowed, "Unsupported media must not be probed"); return allowed }
}
private struct CapabilityHTTP: HTTPClient {
    let body: Data
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { .init(url: request.url, statusCode: 200, headers: [:], body: body) }
}
