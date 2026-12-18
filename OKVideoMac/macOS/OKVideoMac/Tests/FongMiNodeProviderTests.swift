import Foundation
import OKVideoCore
import XCTest
@testable import OKVideoMac

@MainActor
final class FongMiNodeProviderTests: XCTestCase {
    private let base = URL(string: "http://127.0.0.1:18988/")!

    func testSubtitleRelativePathsStayInsideOwnedRuntimeWithoutRelaxingMediaIDs() {
        XCTAssertEqual(NodeHTTPSpiderSiteProvider.normalizeSubtitleURL("/subtitle.srt", baseURL: base)?.absoluteString,
            "http://127.0.0.1:18988/subtitle.srt")
        XCTAssertEqual(NodeHTTPSpiderSiteProvider.normalizeSubtitleURL("subs/zh.ass?token=a%2Fb", baseURL: base)?.absoluteString,
            "http://127.0.0.1:18988/subs/zh.ass?token=a%2Fb")
        XCTAssertEqual(NodeHTTPSpiderSiteProvider.normalizeSubtitleURL("https://media.invalid/sub.vtt", baseURL: base)?.host, "media.invalid")
        XCTAssertNil(NodeHTTPSpiderSiteProvider.normalizeSubtitleURL("javascript:alert(1)", baseURL: base))
        XCTAssertNil(NodeHTTPSpiderSiteProvider.normalizeSubtitleURL("//foreign.invalid/sub.srt", baseURL: base))
        XCTAssertNil(NodeHTTPSpiderSiteProvider.normalizeSubtitleURL("/sub.srt", baseURL: URL(string: "https://remote.invalid")!))
        XCTAssertEqual(NodeHTTPSpiderSiteProvider.normalizeSubtitleURL("/sub.srt", baseURL: URL(string: "http://[::1]:18988/")!)?.absoluteString,
            "http://[::1]:18988/sub.srt")
        XCTAssertNil(NodeHTTPSpiderSiteProvider.normalizeSubtitleURL("/sub.srt", baseURL: URL(string: "http://user:pass@127.0.0.1:18988/")!))
        XCTAssertEqual(NodeHTTPSpiderSiteProvider.normalizePlaybackURL("opaque-episode", baseURL: base), "opaque-episode")
    }

    func testNodeRoutesPreserveEncodedQueryAndDiscardFragment() throws {
        for api in ["node:spider/demo/3///?v=a%2Fb&v=c%3Fd#ignore", "/spider/demo/3/?v=a%2Fb&v=c%3Fd"] {
            XCTAssertEqual(try FongMiNodeRoute.url(api: api, endpoint: "home", baseURL: base).absoluteString,
                "http://127.0.0.1:18988/spider/demo/3/home?v=a%2Fb&v=c%3Fd")
        }
        XCTAssertEqual(try FongMiNodeRoute.url(api: "node:/?x=1", endpoint: "home", baseURL: base).path, "/home")
        XCTAssertEqual(try FongMiNodeRoute.url(api: "node://remote.invalid/path", baseURL: base).host, "127.0.0.1")
        for api in ["https://remote.invalid/spider/a", "http://127.0.0.1:18989/spider/a", "file:///tmp/source", "node:/bad\npath"] {
            XCTAssertThrowsError(try FongMiNodeRoute.url(api: api, baseURL: base))
        }
        XCTAssertThrowsError(try FongMiNodeRoute.url(api: "node:/a", baseURL: URL(string: "https://remote.invalid/")!))
    }

    func testWrappedCatalogKeepsVideoFlagsParsersAndBuildsMissingRoutes() throws {
        let raw = Data(#"{"data":{"video":{"flags":["qq","youku"],"parses":[{"name":"p","type":1,"url":"https://parser.invalid/"}],"sites":[{"key":"nodejs_demo","name":"Demo","type":4},{"key":"absolute","name":"Absolute","api":"https://publisher.invalid/spider/x/3?k=a%2Fb"},{"key":"custom","name":"Custom","api":"node:/custom?x=1"}]}}}"#.utf8)
        let configuration = try ConfigurationParser().parse(NodeBundleRuntimeService.normalizeConfiguration(raw))
        XCTAssertEqual(configuration.flags, ["qq", "youku"])
        XCTAssertEqual(configuration.parses.map(\.name), ["p"])
        XCTAssertEqual(configuration.sites.map(\.api), ["node:/spider/demo/4", "/spider/x/3?k=a%2Fb", "node:/custom?x=1"])
        XCTAssertEqual(configuration.sites.map(\.type), [3, 3, 3])
        XCTAssertEqual(configuration.sites.first?.extra["okNodeSpiderType"], .integer(4))
        for site in configuration.sites {
            XCTAssertTrue(NodeHTTPSpiderSiteProvider.canHandle(site: site, baseURL: base))
            XCTAssertTrue(SiteProviderRoutingPolicy.hasExclusiveNodeRuntimeOwnership(site))
        }
        let rawNode = SiteConfiguration(key: "n", name: "N", type: 3, api: "node:/custom")
        XCTAssertTrue(SiteProviderRoutingPolicy.hasExclusiveNodeRuntimeOwnership(rawNode))
        XCTAssertFalse(NodeHTTPSpiderSiteProvider.canHandle(site: rawNode, baseURL: URL(string: "https://fixture.invalid/api.json")))
        XCTAssertTrue(NodeBundleRuntimeService.supports(URL(string: "https://fixture.invalid/index.js.md5")!))
    }

    func testExpandedLegacyRouteRebindsAndInitializesAfterPortChange() async throws {
        let endpoint = FongMiNodeEndpoint(base)
        let client = FongMiNodeHTTP()
        let site = ConfigurationResourceResolver.site(.init(key: UUID().uuidString, name: "Legacy", type: 3,
            api: "/spider/legacy/3?key=a%2Fb", extra: ["okNodeRuntime": .bool(true)]), baseURL: base)
        XCTAssertTrue(site.api.hasPrefix("http://127.0.0.1:18988/"))
        let provider = try NodeHTTPSpiderSiteProvider(site: site, baseURL: base, httpClient: client,
            ensureRuntimeReady: { await endpoint.current() })
        _ = try await provider.home()
        await endpoint.set(URL(string: "http://127.0.0.1:18989/")!)
        _ = try await provider.home()
        let requests = await client.requests
        XCTAssertEqual(requests.filter { $0.url.path.hasSuffix("/init") }.map(\.url.port), [18988, 18989])
        XCTAssertEqual(requests.filter { $0.url.path.hasSuffix("/home") }.map(\.url.port), [18988, 18989])
        XCTAssertTrue(requests.allSatisfy { $0.url.query == "key=a%2Fb" })
    }

    func testInitializationAndBusinessRequestsKeepExtFlagsAndQuery() async throws {
        let client = FongMiNodeHTTP()
        let provider = try makeProvider(client, ext: .object(["name": .string("中文"), "count": .integer(2)]), flags: ["qq", "youku"])
        let home = try await provider.home()
        XCTAssertEqual(home.recommendations.map(\.title), ["Fallback video"])
        let playback = try await provider.player(flag: "qq", episodeURL: "opaque-episode")
        XCTAssertEqual(playback.subtitleTracks.first?.url.absoluteString, "http://127.0.0.1:18988/subtitle.srt")
        XCTAssertEqual(playback.subtitleTracks.first?.name, "简体")
        XCTAssertEqual(playback.subtitleTracks.first?.language, "zh-Hans")
        XCTAssertEqual(playback.subtitleTracks.first?.flags, 3)
        let requests = await client.requests
        XCTAssertTrue(requests.allSatisfy { $0.url.query == "key=a%2Fb" && $0.url.fragment == nil })
        let initialize = try XCTUnwrap(requests.first { $0.url.path.hasSuffix("/init") })
        let initBody = try body(initialize)
        XCTAssertEqual(initBody["ext"], initBody["extend"])
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: Data(try XCTUnwrap(initBody["ext"]?.stringValue).utf8)),
            .object(["name": .string("中文"), "count": .integer(2)]))
        let play = try body(XCTUnwrap(requests.first { $0.url.path.hasSuffix("/play") }))
        XCTAssertEqual(play["flags"], .array([.string("qq"), .string("youku")]))
        XCTAssertEqual(play["vipFlags"], play["flags"])
        XCTAssertEqual(requests.filter { $0.url.path.hasSuffix("/init") }.count, 1)
    }

    func testEmptyHomeVodFallsBackButServerFailureAndCancellationDoNot() async throws {
        let empty = FongMiNodeHTTP(mode: .emptyHome)
        let home = try await makeProvider(empty).home()
        XCTAssertEqual(home.recommendations.count, 1)
        for mode in [FongMiNodeHTTP.Mode.failedHome, .cancelledHome] {
            let client = FongMiNodeHTTP(mode: mode)
            do { _ = try await makeProvider(client).home(); XCTFail("must preserve failure/cancellation") }
            catch { if mode == .cancelledHome { XCTAssertTrue(error is CancellationError) } }
            let requests = await client.requests
            XCTAssertFalse(requests.contains { $0.url.path.hasSuffix("/homeVideo") })
            XCTAssertEqual(requests.filter { $0.url.path.hasSuffix("/homeVod") }.count, 1)
        }
    }

    func testSupportUsesClipAndCachesCapabilitySeparatelyFromFalseResult() async throws {
        let client = FongMiNodeHTTP()
        let provider = try makeProvider(client)
        let yes = await provider.videoDecision(URL(string: "https://media.invalid/video.m3u8")!)
        let no = await provider.videoDecision(URL(string: "https://media.invalid/page.html")!)
        XCTAssertEqual(yes, true)
        XCTAssertEqual(no, false)
        let requests = await client.requests.filter { $0.url.path.hasSuffix("/support") }
        XCTAssertEqual(try requests.map { try body($0)["clip"]?.stringValue }, ["", "https://media.invalid/video.m3u8", "https://media.invalid/page.html"])
        let absent = try makeProvider(FongMiNodeHTTP(mode: .noSupport))
        let missing = await absent.videoDecision(URL(string: "https://media.invalid/video.m3u8")!)
        XCTAssertNil(missing)
    }

    func testOnlyLegacyBaseSetActionFallsBackToDetailOn404() async throws {
        let legacy = FongMiNodeHTTP()
        let provider = try makeProvider(legacy, api: "node:/spider/baseset/3?key=a%2Fb")
        _ = try await provider.action("configure")
        let requests = await legacy.requests
        XCTAssertEqual(try body(XCTUnwrap(requests.first { $0.url.path.hasSuffix("/detail") }))["id"], .string("configure"))
        let ordinary = FongMiNodeHTTP()
        let result = try await makeProvider(ordinary).action("configure")
        XCTAssertEqual(result, .null)
        let otherRequests = await ordinary.requests
        XCTAssertFalse(otherRequests.contains { $0.url.path.hasSuffix("/detail") })
    }

    func testLivePreservesOpaqueArgumentsAndCompleteTextAfterInitialization() async throws {
        let client = FongMiNodeHTTP()
        let provider = try makeProvider(client, ext: .string("live settings"))
        let value = try await provider.liveContent(url: "opaque/a?x=中文&n=2")
        XCTAssertEqual(value, .string(FongMiNodeHTTP.liveText))
        let content = try ProviderLiveContent(value: value, configuration: .init(name: "Live"), baseURL: base)
        XCTAssertEqual(content.playlist.groups.flatMap(\.channels).count, 2)
        let requests = await client.requests
        XCTAssertEqual(requests.map { $0.url.lastPathComponent }, ["init", "live"])
        XCTAssertEqual(try body(requests[1])["url"], .string("opaque/a?x=中文&n=2"))
        XCTAssertEqual(requests[1].method, .post)
    }

    func testLiveSupportsJSONArrayAndJSONStringDocuments() async throws {
        for mode in [FongMiNodeHTTP.Mode.liveArray, .liveString] {
            let value = try await makeProvider(FongMiNodeHTTP(mode: mode)).liveContent(url: "")
            let content = try ProviderLiveContent(value: value, configuration: .init(name: "Live"), baseURL: base)
            XCTAssertFalse(content.playlist.groups.flatMap(\.channels).isEmpty)
        }
    }

    func testMissingAndFailedLiveDoNotBecomeSuccessfulEmptyLists() async throws {
        for mode in [FongMiNodeHTTP.Mode.noLive, .failedLive, .cancelledLive] {
            let provider = try makeProvider(FongMiNodeHTTP(mode: mode))
            do { _ = try await provider.liveContent(url: ""); XCTFail("Must preserve live failure") }
            catch { if mode == .cancelledLive { XCTAssertTrue(error is CancellationError) } }
        }
    }

    func testLiveRuntimeTokensResolveInTextStructuredAndJSONStringDocuments() throws {
        let json = #"[{"name":"Live","channel":[{"name":"One","urls":["js2p://_WEB_/proxy/live?x=a%2Fb"]}]}]"#
        for value in [try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)), .string(json),
                      .string("#EXTM3U\n#EXTINF:-1,One\njs2p://_WEB_/proxy/live?x=a%2Fb")] {
            let normalized = NodeHTTPSpiderSiteProvider.normalizeLiveDocument(value, baseURL: base)
            let content = try ProviderLiveContent(value: normalized, configuration: .init(name: "Live"), baseURL: base)
            XCTAssertEqual(content.playlist.groups.first?.channels.first?.streams.first?.url?.absoluteString,
                "http://127.0.0.1:18988/proxy/live?x=a%2Fb")
        }
        XCTAssertEqual(NodeHTTPSpiderSiteProvider.normalizeLiveDocument(.string("https://external.invalid/live"), baseURL: base),
            .string("https://external.invalid/live"))
    }

    private func makeProvider(_ client: HTTPClient, api: String = "node:/custom/?key=a%2Fb#ignore", ext: JSONValue? = nil, flags: [String] = []) throws -> NodeHTTPSpiderSiteProvider {
        try NodeHTTPSpiderSiteProvider(site: .init(key: UUID().uuidString, name: "Node", type: 3, api: api, ext: ext),
            baseURL: base, httpClient: client, vipFlags: flags)
    }
    private func body(_ request: HTTPRequest) throws -> [String: JSONValue] {
        try XCTUnwrap(JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(request.body)).objectValue)
    }
}

private actor FongMiNodeEndpoint {
    private var value: URL
    init(_ value: URL) { self.value = value }
    func current() -> URL { value }
    func set(_ value: URL) { self.value = value }
}

private actor FongMiNodeHTTP: HTTPClient {
    enum Mode { case normal, emptyHome, failedHome, cancelledHome, noSupport, liveArray, liveString, noLive, failedLive, cancelledLive }
    static let liveText = "国内,#genre#\n频道一,https://media.invalid/one.m3u8\n频道二,https://media.invalid/two.m3u8"
    let mode: Mode
    private(set) var requests: [HTTPRequest] = []
    init(mode: Mode = .normal) { self.mode = mode }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        let route = request.url.lastPathComponent
        var status = 200
        var text = "{}"
        switch route {
        case "home": text = #"{"class":[{"type_id":"1","type_name":"Movies"}]}"#
        case "homeVod":
            if mode == .cancelledHome { throw CancellationError() }
            status = mode == .emptyHome ? 200 : mode == .failedHome ? 500 : 404
            text = mode == .failedHome ? #"{"message":"provider unavailable"}"# : mode == .emptyHome ? "" : "<html>Missing route</html>"
        case "homeVideo": text = #"{"list":[{"vod_id":"one","vod_name":"Fallback video"}]}"#
        case "play": text = #"{"parse":0,"url":"https://media.invalid/video.m3u8","subs":[{"url":"/subtitle.srt","name":"简体","lang":"zh-Hans","flag":3}]}"#
        case "support":
            if mode == .noSupport { status = 404; text = "<html>Missing</html>" }
            else {
                let body = try JSONDecoder().decode(JSONValue.self, from: request.body ?? Data())
                text = body.objectValue?["clip"]?.stringValue?.hasSuffix(".m3u8") == true ? "true" : "false"
            }
        case "live":
            if mode == .cancelledLive { throw CancellationError() }
            if mode == .noLive { status = 404; text = "<html>Missing</html>" }
            else if mode == .failedLive { status = 503; text = "upstream unavailable" }
            else if mode == .liveArray { text = #"[{"name":"Live","channel":[{"name":"One","urls":["https://media.invalid/one"]}]}]"# }
            else if mode == .liveString { text = String(decoding: try JSONEncoder().encode(Self.liveText), as: UTF8.self) }
            else { text = Self.liveText }
        case "action": status = 404; text = "<html>Missing</html>"
        case "detail": text = #"{"list":[]}"#
        default: break
        }
        return HTTPResponse(url: request.url, statusCode: status, headers: [:], body: Data(text.utf8))
    }
}
