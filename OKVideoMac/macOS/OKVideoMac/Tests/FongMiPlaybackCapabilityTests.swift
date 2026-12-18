import Foundation
import XCTest
import OKVideoCore
@testable import OKVideoMac

@MainActor
final class FongMiPlaybackCapabilityTests: XCTestCase {
    func testJarDRMStopsBeforeSniffingAndDoesNotExposeLicense() async throws {
        for parse in [0, 1] {
            let executor = AppParseExecutor(httpClient: PlaybackCapabilityHTTP(), jarResolver: { _, _, _, _ in
                .object(["url": .string("https://media.invalid/a.mpd"), "parse": .integer(Int64(parse)),
                    "drm": .object(["type": .string("widevine"), "key": .string("SECRET-LICENSE")])])
            }, snifferFactory: { XCTFail("DRM result must not start a webpage"); return CapabilityRejectSniffer() })
            do { _ = try await executor.resolve(parser: .init(name: "jar", type: 2, url: "Fixture"), inputURL: "opaque", headers: [:]); XCTFail() }
            catch { XCTAssertEqual(error as? NativePlaybackRequirementError, .drm("Widevine")); XCTAssertFalse(error.localizedDescription.contains("SECRET")) }
        }
    }
    func testJarDownloadResultExplainsMissingRuntime() async {
        for url in ["magnet:?xt=urn:btih:fixture", "https://media.invalid/a.torrent"] {
            let executor = AppParseExecutor(httpClient: PlaybackCapabilityHTTP(), jarResolver: { _, _, _, _ in
                .object(["url": .string(url), "parse": .integer(0)])
            })
            do { _ = try await executor.resolve(parser: .init(name: "jar", type: 3, url: "Fixture"), inputURL: "opaque", headers: [:]); XCTFail() }
            catch { XCTAssertEqual(error as? NativePlaybackRequirementError, .downloadTask) }
        }
    }
    func testAggregationPreservesCapabilityReasonWhenNoParserCanPlay() async {
        let executor = AppParseExecutor(httpClient: PlaybackCapabilityHTTP())
        do {
            _ = try await executor.resolve(parser: .init(name: "all", type: 4, url: ""), inputURL: "opaque", headers: [:],
                flag: "", allParsers: [.init(name: "encrypted", type: 1, url: "https://parser.invalid/drm?url=")])
            XCTFail()
        } catch { XCTAssertEqual(error as? NativePlaybackRequirementError, .drm("ClearKey")) }
    }
    func testAggregationCanUseClearCandidateAfterDRMRejection() async throws {
        let executor = AppParseExecutor(httpClient: PlaybackCapabilityHTTP())
        let media = try await executor.resolve(parser: .init(name: "all", type: 4, url: ""), inputURL: "opaque", headers: [:],
            flag: "", allParsers: [.init(name: "encrypted", type: 1, url: "https://parser.invalid/drm?url="),
                .init(name: "clear", type: 1, url: "https://parser.invalid/clear?url=")])
        XCTAssertEqual(media.url.lastPathComponent, "clear.mp4")
        XCTAssertEqual(media.parserName, "clear")
        XCTAssertNil(media.drm)
    }
}
private struct PlaybackCapabilityHTTP: HTTPClient {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let clear = request.url.path == "/clear"
        let body = clear ? #"{"url":"https://media.invalid/clear.mp4"}"#
            : #"{"url":"https://media.invalid/encrypted.mpd","drm":{"type":"clearkey","key":"SECRET-LICENSE"}}"#
        return .init(url: request.url, statusCode: 200, headers: [:], body: Data(body.utf8))
    }
}
@MainActor private final class CapabilityRejectSniffer: WebSnifferClient {
    func sniff(_ request: WebSniffRequest) async throws -> SniffedMedia { XCTFail(); throw CancellationError() }
    func cancel() {}
}
