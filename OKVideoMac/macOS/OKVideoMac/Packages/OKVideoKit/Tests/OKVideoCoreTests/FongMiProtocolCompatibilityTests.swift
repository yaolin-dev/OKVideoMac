import XCTest
@testable import OKVideoCore

final class FongMiProtocolCompatibilityTests: XCTestCase {
    func testFongMiSearchKeepsOriginalTitleAndEpisodeResponseAuthority() async throws {
        let http = FongMiDanmakuHTTP()
        let client = DanmakuServiceClient(http: http)
        let endpoint = DanmakuServiceEndpoint(url: URL(string: "https://example.test/danmaku")!, protocolKind: .fongmi)!
        let result = try await client.search(keyword: "workname", endpoints: [endpoint], generation: 9,
            episode: "第2集", title: "Work Name")
        XCTAssertEqual(result.requestedEpisodeSources.count, 1)
        XCTAssertEqual(result.successfulServices, 1)
        XCTAssertNil(result.sources.first?.match)
        let request = await http.request
        XCTAssertEqual(String(data: request!.body!, encoding: .utf8), "name=Work%20Name&episode=%E7%AC%AC2%E9%9B%86")
    }
    func testRelativeExtensionResourcesPreserveSelectorsAndRegex() throws {
        let base = URL(string: "https://example.test/folder/api.json")!
        let site = SiteConfiguration(key: "s", name: "s", type: 3, api: "csp_X",
            ext: .object(["json": .string("../规则/测试.json"), "regex": .string("/a.+/")]), jar: "./spider.jar;md5;abc")
        let resolved = ConfigurationResourceResolver.site(site, baseURL: base)
        XCTAssertEqual(resolved.api, "csp_X")
        XCTAssertEqual(resolved.jar, "https://example.test/folder/spider.jar;md5;abc")
        XCTAssertEqual(resolved.ext?.objectValue?["json"]?.stringValue, "https://example.test/%E8%A7%84%E5%88%99/%E6%B5%8B%E8%AF%95.json")
        XCTAssertEqual(resolved.ext?.objectValue?["regex"], .string("/a.+/"))
        XCTAssertEqual(ConfigurationResourceResolver.parser(.init(name: "mix", type: 3, url: "Web"), baseURL: base).url, "Web")
    }

    func testParserSelectorsAndHostAggregationAreValidatedByType() throws {
        let result = try ConfigurationParser().parseWithDiagnostics(Data(#"{"parses":[{"name":"all","type":4},{"name":"mix","type":3,"url":"Web"},{"name":"invalid","type":3,"url":"https://example.test"}]}"#.utf8))
        XCTAssertEqual(result.configuration.parses.map(\.name), ["all", "mix"])
        XCTAssertEqual(result.diagnostics.map(\.path), ["parses[2]"])
    }

    func testFongMiGETReplacesEncodedTemplatesWithoutChangingPath() throws {
        let endpoint = try XCTUnwrap(DanmakuServiceEndpoint(url: URL(string: "https://example.test/api?key=keep&name={name}&episode={episode}")!, protocolKind: .fongmi))
        let request = try XCTUnwrap(endpoint.searchRequest(keyword: "作品 A&B", episode: "第1集+"))
        XCTAssertEqual(request.method, .get)
        XCTAssertEqual(request.url.path, "/api")
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "name" }?.value, "作品 A&B")
        XCTAssertEqual(items.first { $0.name == "episode" }?.value, "第1集+")
        XCTAssertEqual(items.first { $0.name == "key" }?.value, "keep")
        XCTAssertNil(request.body)
    }

    func testFongMiPOSTUsesFormBodyAndDandanStillUsesEpisodeSearch() throws {
        let url = URL(string: "https://example.test/danmaku?token=fixture")!
        let endpoint = try XCTUnwrap(DanmakuServiceEndpoint(url: url, protocolKind: .fongmi))
        let request = try XCTUnwrap(endpoint.searchRequest(keyword: "A&B", episode: "2"))
        XCTAssertEqual(request.url, url)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(String(data: request.body!, encoding: .utf8), "name=A%26B&episode=2")
        XCTAssertEqual(DanmakuServiceEndpoint(url: url)?.searchURL(keyword: "A")?.path, "/danmaku/api/v2/search/episodes")
    }

    func testFongMiArrayAndInlineXMLDoNotRequireDandanEnvelope() throws {
        let endpoint = DanmakuServiceEndpoint(url: URL(string: "https://example.test/search")!, protocolKind: .fongmi)!
        let sources = try endpoint.decode(Data(#"[{"name":"第1集","url":"./comments.xml"}]"#.utf8), generation: 7)
        XCTAssertEqual(sources.first?.runtime.url.absoluteString, "https://example.test/comments.xml")
        XCTAssertEqual(sources.first?.runtime.runtimeGeneration, 7)
        XCTAssertNil(sources.first?.match, "Do not invent verified episode metadata from the query")
        let xml = Data("<i><d p=\"1,1,25,16777215,0,0,fixture,0\">test</d></i>".utf8)
        XCTAssertEqual(try endpoint.decode(xml, generation: 7).first?.runtime.inlineData, xml)
    }

    func testAndroidDanmakuRequiresOwnedRPCAndMapsOnlyScopedMedia() throws {
        let source = URL(string: "http://127.0.0.1:9978/proxy?do=danmaku&name={name}&episode={episode}")!
        XCTAssertNil(DanmakuServiceEndpoint(url: source, protocolKind: .fongmi)?.searchRequest(keyword: "作品", episode: "2"))
        let rpc = HTTPRequest(url: URL(string: "http://127.0.0.1:19978/invoke")!, method: .post,
            body: Data(#"{"method":"danmaku","providerOwnerID":"owner-fixture","arguments":[]}"#.utf8))
        let endpoint = DanmakuServiceEndpoint(url: source, protocolKind: .fongmi, bridgeRequest: rpc)!
        let request = try XCTUnwrap(endpoint.searchRequest(keyword: "作品", episode: "2"))
        let body = try JSONDecoder().decode(JSONValue.self, from: request.body!)
        XCTAssertEqual(body.objectValue?["providerOwnerID"], .string("owner-fixture"))
        XCTAssertEqual(body.objectValue?["arguments"], .array([.string(source.absoluteString), .string("作品"), .string("2")]))
        let sources = try endpoint.decode(Data(#"{"ok":true,"result":[{"url":"http://127.0.0.1:9978/proxy/media/fixture"}]}"#.utf8), generation: 1)
        XCTAssertEqual(sources.first?.runtime.url.port, 19978)
        XCTAssertThrowsError(try endpoint.decode(Data(#"{"ok":false,"error":"failed"}"#.utf8), generation: 1))
    }
}

private actor FongMiDanmakuHTTP: HTTPClient {
    var request: HTTPRequest?
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        self.request = request
        return .init(url: request.url, statusCode: 200, headers: [:],
            body: Data(#"[{"name":"第2集","url":"https://example.test/2.xml"}]"#.utf8))
    }
}
