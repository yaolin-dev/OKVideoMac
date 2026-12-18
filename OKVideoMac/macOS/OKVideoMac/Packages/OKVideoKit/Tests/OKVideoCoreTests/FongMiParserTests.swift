import XCTest
@testable import OKVideoCore

/// Contracts from FongMi ParseJob at 5bf18d6, with legacy header-object fixtures.
final class FongMiParserTests: XCTestCase {
    func testConfiguredHeadersReplaceResultHeadersBeforeNetworkRequest() async throws {
        let http = ParserFixtureHTTP(#"{"url":"https://media.test/a.m3u8"}"#)
        let parser = ParseConfiguration(name: "json", type: 1, url: "https://parser.test/?url=",
            ext: .object(["header": .object(["User-Agent": .string("parser-agent")])]))
        let media = try await JSONParseExecutor(httpClient: http).resolve(parser: parser,
            inputURL: "input", headers: ["Cookie": "source=private", "User-Agent": "source-agent"])
        let request = await http.request
        XCTAssertEqual(request?.headers, ["User-Agent": "parser-agent"])
        XCTAssertEqual(media.headers, ["User-Agent": "parser-agent"])
    }

    func testTopLevelFongMiHeadersReplaceFallbackAndNormalizeUA() async throws {
        let http = ParserFixtureHTTP(#"{"url":"https://media.test/a.m3u8","UA":"player-agent","ReFeReR":"https://page.test/","Cookie":"media=fixture"}"#)
        let media = try await JSONParseExecutor(httpClient: http).resolve(
            parser: .init(name: "json", type: 1, url: "https://parser.test/?url="),
            inputURL: "input", headers: ["Authorization": "parser-only", "Origin": "https://parser.test"])
        XCTAssertEqual(media.headers["User-Agent"], "player-agent")
        XCTAssertEqual(media.headers["Referer"], "https://page.test/")
        XCTAssertEqual(media.headers["Cookie"], "media=fixture")
        XCTAssertNil(media.headers["Authorization"])
        XCTAssertNil(media.headers["Origin"])
    }

    func testEmptyTopLevelURLUsesDataURL() async throws {
        let http = ParserFixtureHTTP(#"{"url":"","data":{"url":"https://media.test/a.m3u8"}}"#)
        let media = try await JSONParseExecutor(httpClient: http).resolve(
            parser: .init(name: "json", type: 1, url: "https://parser.test/?url="),
            inputURL: "input", headers: [:])
        XCTAssertEqual(media.url.absoluteString, "https://media.test/a.m3u8")
    }

    func testLegacyHeaderObjectKeepsExistingFallbackBehavior() async throws {
        let http = ParserFixtureHTTP(#"{"url":"https://media.test/a.m3u8","header":{"Referer":"https://page.test/"}}"#)
        let media = try await JSONParseExecutor(httpClient: http).resolve(
            parser: .init(name: "json", type: 1, url: "https://parser.test/?url="),
            inputURL: "input", headers: ["User-Agent": "legacy-agent"])
        XCTAssertEqual(media.headers["User-Agent"], "legacy-agent")
        XCTAssertEqual(media.headers["Referer"], "https://page.test/")
    }

    func testEncodedConfigurationHeadersFollowFongMiHeaderAdapter() throws {
        let parser = ParseConfiguration(name: "json", type: 1, url: "https://parser.test/",
            ext: .object(["header": .string(#"{"User-Agent":"fixture-agent"}"#)]))
        XCTAssertEqual(parser.requestHeaders(fallback: ["Cookie": "source-only"]), ["User-Agent": "fixture-agent"])
    }

    func testMalformedAndInternalURLsNeverReachPlayer() async throws {
        for raw in ["https:/relative", "javascript:alert(1)", "provider://token", "relative.m3u8"] {
            let body = String(decoding: try JSONSerialization.data(withJSONObject: ["url": raw]), as: UTF8.self)
            do {
                _ = try await JSONParseExecutor(httpClient: ParserFixtureHTTP(body)).resolve(
                    parser: .init(name: "json", type: 1, url: "https://parser.test/?url="), inputURL: "input", headers: [:])
                XCTFail("Invalid media URL accepted: \(raw)")
            } catch { XCTAssertTrue(error is AppError) }
        }
    }
}

private actor ParserFixtureHTTP: HTTPClient {
    let body: Data
    var request: HTTPRequest?
    init(_ json: String) { body = Data(json.utf8) }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        self.request = request
        return .init(url: request.url, statusCode: 200, headers: [:], body: body)
    }
}
