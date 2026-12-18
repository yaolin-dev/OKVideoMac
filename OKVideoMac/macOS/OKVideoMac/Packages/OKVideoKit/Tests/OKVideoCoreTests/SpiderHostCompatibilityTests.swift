import XCTest
@testable import OKVideoCore

final class SpiderHostCompatibilityTests: XCTestCase {
    func testProxyTextBytesAndHeaderBoundaries() throws {
        let response = try SpiderProxyResponse(.array([.integer(206), .string("video/mp2t"), .array([.integer(0), .integer(255)]),
            .object(["Content-Length": .string("999"), "Content-Range": .string("bytes 0-1/2")])]))
        XCTAssertEqual(response.body, Data([0, 255]))
        XCTAssertNil(response.headers["Content-Length"])
        XCTAssertEqual(response.headers["Content-Range"], "bytes 0-1/2")
        XCTAssertThrowsError(try SpiderProxyResponse(.array([.integer(200), .string("text/plain\r\nInjected: 1"), .string("x")])))
        XCTAssertThrowsError(try SpiderProxyResponse(.array([.integer(200), .string("text/plain"), .array([.integer(256)])])))
        XCTAssertThrowsError(try SpiderProxyResponse(.array([.integer(200), .string("text/plain"), .object(["$tvStream": .string("unsupported")])])))
    }

    func testSniffRulesApplyHostScopeExclusionsAndAdDomains() {
        let policy = ConfigurationSniffingPolicy(rules: [.init(hosts: ["cdn.test"], regex: ["/stream/"],
            script: ["window.fixture=true"], exclude: ["preview"], extra: ["click": .array([.string("#play")])])], ads: ["ads.test"])
        XCTAssertTrue(policy.recognizesMedia(URL(string: "https://cdn.test/stream/opaque")!))
        XCTAssertFalse(policy.recognizesMedia(URL(string: "https://other.test/stream/opaque")!))
        XCTAssertTrue(policy.excludes(URL(string: "https://cdn.test/stream/preview.m3u8")!))
        XCTAssertTrue(policy.isAd(URL(string: "https://ads.test/video.mp4")!))
        XCTAssertEqual(policy.scripts(for: URL(string: "https://page.test/?url=https://cdn.test/video")!).count, 2)
    }

    func testSourceWebPageAndConfiguredParserAreSeparateModes() throws {
        let site = SiteConfiguration(key: "s", name: "s", type: 3, api: "csp_Test")
        let page = try SpiderResponseMapper.player(.object(["url": .string("https://example.test/watch"), "parse": .integer(1)]), site: site)
        let vip = try SpiderResponseMapper.player(.object(["url": .string("https://example.test/watch"), "parse": .integer(1), "jx": .integer(1)]), site: site)
        XCTAssertTrue(page.usesSourceWebPage)
        XCTAssertFalse(vip.usesSourceWebPage)
    }
}
