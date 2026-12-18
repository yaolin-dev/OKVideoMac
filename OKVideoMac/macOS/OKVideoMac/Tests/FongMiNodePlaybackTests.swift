import Foundation
import OKVideoCore
import OKVideoPersistence
import XCTest
@testable import OKVideoMac

@MainActor
final class FongMiNodePlaybackTests: XCTestCase {
    private func fixture(pending: Bool = false, state suppliedState: AppState? = nil) throws -> (AppState, NodePlaybackHostOwner, JSONValue) {
        let profile = String(repeating: "b", count: 64)
        let site = SiteConfiguration(key: "fixture", name: "Fixture", type: 3, api: "/spider/fixture/3",
            extra: ["okNodeRuntime": .bool(true), "okNodeProfileIdentity": .string(profile),
                "okNodeSiteIdentity": .string("owned-fixture")])
        let provider = try NodeHTTPSpiderSiteProvider(site: site, baseURL: URL(string: "http://127.0.0.1:19999/")!, httpClient: URLSessionHTTPClient())
        let record = StoredConfiguration(name: "Node fixture", sourceKind: .remote,
            sourceValue: "https://fixture.invalid/index.js.md5",
            rawData: Data(("{\"okNodeSemanticRevision\":\"" + String(repeating: "a", count: 64) + "\"}").utf8))
        let state = suppliedState ?? AppState(environment: nil)
        let owner = try XCTUnwrap(state.seedNodePlaybackHostForTesting(configuration: record, provider: provider, pending: pending))
        let options: JSONValue = .object([
            "playbackRequestID": .string(owner.request.requestID.uuidString.lowercased()),
            "requestGeneration": .integer(Int64(owner.request.requestGeneration)),
            "configurationID": .string(owner.configurationID.uuidString),
            "semanticRevision": .string(owner.semanticRevision), "siteIdentity": .string("owned-fixture"),
            "runtimeModulePath": .string(owner.modulePath)
        ])
        return (state, owner, options)
    }

    func testCurrentPlaybackUsesMillisecondsAndPendingNeverLeaksPreviousURL() throws {
        for pending in [false, true] {
            let (state, owner, options) = try fixture(pending: pending)
            let result = state.nodePlaybackHostResponse(action: "getPlayInfo", options: options, profileKey: owner.profileKey, owner: owner).objectValue
            XCTAssertEqual(result?["success"], .bool(true))
            XCTAssertEqual(result?["title"], .string("History Fixture"))
            XCTAssertEqual(result?["episodeName"], .string("Episode 1"))
            XCTAssertEqual(result?["flag"], .string("Line"))
            XCTAssertEqual(result?["fileName"], .string("movie.mp4"))
            XCTAssertEqual(result?["position"], .integer(pending ? 0 : 12345))
            XCTAssertEqual(result?["duration"], .integer(pending ? 0 : 123456))
            XCTAssertEqual(result?["url"], .string(pending ? "" : "https://example.invalid/movie.mp4"))
            state.transitionHistoryForTesting()
        }
    }

    func testWrongProfileConfigurationRevisionModuleGenerationAndEpisodeAreRejected() throws {
        let (state, owner, options) = try fixture()
        for field in ["playbackRequestID", "requestGeneration", "configurationID", "semanticRevision", "siteIdentity", "runtimeModulePath"] {
            var changed = try XCTUnwrap(options.objectValue)
            changed[field] = field == "requestGeneration" ? .integer(99) : .string("different")
            for action in ["getPlayInfo", "clearDanmu"] {
                XCTAssertEqual(state.nodePlaybackHostResponse(action: action, options: .object(changed), profileKey: owner.profileKey, owner: owner), NodePlaybackHost.failure, field)
            }
        }
        XCTAssertEqual(state.nodePlaybackHostResponse(action: "getPlayInfo", options: options, profileKey: "wrong", owner: owner), NodePlaybackHost.failure)
        state.qualityOwnershipForTesting()
        XCTAssertEqual(state.nodePlaybackHostResponse(action: "getPlayInfo", options: options, profileKey: owner.profileKey, owner: owner).objectValue?["success"], .bool(true))
        state.transitionHistoryForTesting()
        XCTAssertEqual(state.nodePlaybackHostResponse(action: "getPlayInfo", options: options, profileKey: owner.profileKey, owner: owner), NodePlaybackHost.failure)
        XCTAssertEqual(state.nodePlaybackHostResponse(action: "clearDanmu", options: options, profileKey: owner.profileKey, owner: owner), NodePlaybackHost.failure)
    }

    func testOlderHandlerRegistrationCannotRestorePreviousPlaybackOwner() async throws {
        let (state, firstOwner, firstOptions) = try fixture()
        let olderHandler = state.nodePlaybackHostHandlerForTesting()
        let initial = await olderHandler("getPlayInfo", firstOptions, firstOwner.profileKey)
        XCTAssertEqual(initial.objectValue?["success"], .bool(true))
        let (_, currentOwner, currentOptions) = try fixture(state: state)
        let currentHandler = state.nodePlaybackHostHandlerForTesting()
        // Model the runtime actor applying the suspended old registration last.
        let oldResult = await olderHandler("getPlayInfo", firstOptions, firstOwner.profileKey)
        let currentViaOld = await olderHandler("getPlayInfo", currentOptions, currentOwner.profileKey)
        let currentViaNew = await currentHandler("getPlayInfo", currentOptions, currentOwner.profileKey)
        XCTAssertEqual(oldResult, NodePlaybackHost.failure)
        XCTAssertEqual(currentViaOld.objectValue?["success"], .bool(true))
        XCTAssertEqual(currentViaOld, currentViaNew)
        state.transitionHistoryForTesting()
        let closed = await olderHandler("clearDanmu", currentOptions, currentOwner.profileKey)
        XCTAssertEqual(closed, NodePlaybackHost.failure)
    }

    func testPendingClearStaysBoundToOwnedPlayback() throws {
        let (state, owner, options) = try fixture(pending: true)
        defer { DanmakuPushEvent.pending[owner.request.requestID] = nil; state.transitionHistoryForTesting() }
        XCTAssertEqual(state.nodePlaybackHostResponse(action: "clearDanmu", options: options, profileKey: owner.profileKey, owner: owner), NodePlaybackHost.success)
        XCTAssertEqual(DanmakuPushEvent.pending[owner.request.requestID]?.payload, .null)
        XCTAssertEqual(DanmakuPushEvent.pending[owner.request.requestID]?.siteKey, "fixture")
    }

    func testPushAndClearAreOrderedAndUseOnlyRuntimeOwnedBaseURL() throws {
        let (state, owner, options) = try fixture(pending: true)
        defer { DanmakuPushEvent.pending[owner.request.requestID] = nil; state.transitionHistoryForTesting() }
        var push = try XCTUnwrap(options.objectValue)
        push["payload"] = .object(["url": .string("/danmaku.xml")])
        push["runtimeBaseURL"] = .string("https://foreign.invalid/")
        XCTAssertEqual(state.nodePlaybackHostResponse(action: "danmuPush", options: .object(push), profileKey: owner.profileKey, owner: owner), NodePlaybackHost.failure)
        push["runtimeBaseURL"] = .string("http://127.0.0.1:12345/")
        XCTAssertEqual(state.nodePlaybackHostResponse(action: "danmuPush", options: .object(push), profileKey: owner.profileKey, owner: owner), NodePlaybackHost.success)
        XCTAssertEqual(DanmakuPushEvent.pending[owner.request.requestID]?.payload, push["payload"])
        XCTAssertEqual(DanmakuPushEvent.pending[owner.request.requestID]?.baseURL.port, 12345)
        XCTAssertEqual(state.nodePlaybackHostResponse(action: "clearDanmu", options: options, profileKey: owner.profileKey, owner: owner), NodePlaybackHost.success)
        XCTAssertEqual(DanmakuPushEvent.pending[owner.request.requestID]?.payload, .null)
    }

    func testNonfinitePositionsAreBoundedAndFileNameMatchesDecodedLastSegment() {
        let info = NodePlaybackHost.info(title: "title", episode: "episode", flag: "line", id: "https://fixture.invalid/a%20b.mp4?q=secret", url: "", key: "", position: .infinity, duration: -.infinity).objectValue
        XCTAssertEqual(info?["fileName"], .string("a b.mp4"))
        XCTAssertEqual(info?["position"], .integer(0)); XCTAssertEqual(info?["duration"], .integer(0))
        let large = NodePlaybackHost.info(title: "", episode: "", flag: "", id: "", url: "", key: "", position: .greatestFiniteMagnitude, duration: -1).objectValue
        XCTAssertEqual(large?["position"], .integer(9_007_199_254_740_000))
        XCTAssertEqual(large?["duration"], .integer(0))
        XCTAssertEqual(NodePlaybackHost.info(title: "", episode: "", flag: "", id: "", url: "https://fixture.invalid/fallback.mp4",
            key: "", position: 0, duration: 0).objectValue?["fileName"], .string("fallback.mp4"))
    }
}
