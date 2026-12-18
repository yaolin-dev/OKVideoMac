import XCTest
@_spi(MigrationDiagnostics) @testable import OKVideoCore

final class ProviderLiveContentTests: XCTestCase {
    private let base = URL(string: "https://provider.invalid/base/")!
    private var configuration: LiveConfiguration {
        LiveConfiguration(name: "Provider", url: "opaque:id", api: "csp_Live",
            userAgent: "ProviderAgent", header: ["Referer": "https://provider.invalid/"])
    }

    func testTXTAndM3UKeepsConfigurationHeadersAndOriginalSnapshot() throws {
        for text in ["Fixture,#genre#\nChannel,https://media.invalid/live.m3u8",
                     "#EXTM3U\n#EXTINF:-1 group-title=\"Fixture\",Channel\nhttps://media.invalid/live.m3u8"] {
            let result = try ProviderLiveContent(value: .string(text), configuration: configuration, baseURL: base)
            let stream = try XCTUnwrap(result.playlist.groups.first?.channels.first?.streams.first)
            XCTAssertEqual(stream.url?.absoluteString, "https://media.invalid/live.m3u8")
            XCTAssertEqual(stream.headers["User-Agent"], "ProviderAgent")
            XCTAssertEqual(stream.headers["Referer"], "https://provider.invalid/")
            XCTAssertEqual(try LiveSourceDocument.originalData(in: result.rawData), Data(text.utf8))
            XCTAssertEqual(try LiveSourceParser().parse(result.rawData, baseURL: base), result.playlist)
        }
    }

    func testJSONArrayAndJSONStringRetainGroupsChannelOverridesAndRelativeResources() throws {
        let json = #"[{"name":"Group","channel":[{"name":"Channel","urls":["https://media.invalid/live.m3u8"],"logo":"logo.png","ua":"ChannelAgent","header":{"X-Channel":"present"},"tvgId":"station-1"}]}]"#
        let structured = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        for value in [structured, .string(json)] {
            let result = try ProviderLiveContent(value: value, configuration: configuration, baseURL: base)
            let channel = try XCTUnwrap(result.playlist.groups.first?.channels.first)
            XCTAssertEqual(result.playlist.groups.first?.name, "Group")
            XCTAssertEqual(channel.logoURL?.absoluteString, "https://provider.invalid/base/logo.png")
            XCTAssertEqual(channel.tvgID, "station-1")
            XCTAssertEqual(channel.streams.first?.headers["User-Agent"], "ChannelAgent")
            XCTAssertEqual(channel.streams.first?.headers["X-Channel"], "present")
            XCTAssertNil(channel.streams.first?.headers["Referer"], "FongMi replaces a nonempty channel header map; it does not merge the live-level map")
        }
    }

    func testErrorPagesEmptyAndMalformedResultsCannotReplaceAcceptedChannels() throws {
        let invalid: [JSONValue] = [.null, .bool(false), .integer(0), .array([]),
            .object(["error": .string("login required")]), .string(""), .string("   \n"),
            .string("{invalid"), .string("#EXTM3U\n#EXTINF:-1,No URL"),
            .string("  <html>,https://media.invalid/not-a-playlist</html>"),
            .string("\u{FEFF}<!DOCTYPE html><title>login</title>")]
        for value in invalid {
            XCTAssertThrowsError(try ProviderLiveContent(value: value, configuration: configuration, baseURL: base))
        }
    }

    func testProviderReferenceRoundTripsWithoutChangingCachedPlaylistOrExport() throws {
        let result = try ProviderLiveContent(value: .string("Live,#genre#\nOne,https://media.invalid/live"),
            configuration: configuration, baseURL: base)
        let reference = ProviderLiveReference(configurationID: UUID(),
            configurationRevision: String(repeating: "a", count: 64), live: configuration)
        let original = try LiveSourceDocument.originalData(in: result.rawData)
        let stored = try LiveSourceDocument.attaching(LiveSourceDefaults(configuration), to: original, provider: reference)
        XCTAssertEqual(try LiveSourceDocument.provider(in: stored), reference)
        XCTAssertEqual(try LiveSourceDocument.originalData(in: stored), original)
        XCTAssertEqual(try LiveSourceParser().parse(stored, baseURL: base), result.playlist)
        XCTAssertNil(try LiveSourceDocument.provider(in: result.rawData))
        XCTAssertNil(try LiveSourceDocument.provider(in: original))
    }

    func testMalformedProviderReferenceCannotAuthorizeRefresh() throws {
        for revision in ["", "current", String(repeating: "z", count: 64)] {
            XCTAssertThrowsError(try LiveSourceDocument.attaching(LiveSourceDefaults(configuration), to: Data("[]".utf8),
                provider: .init(configurationID: UUID(), configurationRevision: revision, live: configuration)))
        }
    }

    func testMediaOverridesBindExactURLAndHeadersAndSurviveCachedParsing() throws {
        let text = "#EXTM3U\n#EXTINF:-1,A\n#EXTHTTP:{\"X-Channel\":\"a\"}\nhttp://127.0.0.1:9979/proxy\n#EXTINF:-1,B\n#EXTHTTP:{\"X-Channel\":\"b\"}\nhttp://127.0.0.1:9979/proxy\n"
        let live = LiveConfiguration(name: "Live", api: "csp_Live")
        let maps = [LiveMediaURLOverride(url: "http://127.0.0.1:9979/proxy", headers: ["X-Channel": "a"],
                                        resolvedURL: "http://127.0.0.1:19978/proxy/media/a"),
                    LiveMediaURLOverride(url: "http://127.0.0.1:9979/proxy", headers: ["X-Channel": "b"],
                                        resolvedURL: "http://127.0.0.1:19978/proxy/media/b")]
        let content = try ProviderLiveContent(value: .string(text), configuration: live, baseURL: nil, mediaURLs: maps)
        XCTAssertEqual(content.playlist.groups.flatMap(\.channels).flatMap(\.streams).compactMap { $0.url?.path },
            ["/proxy/media/a", "/proxy/media/b"])
        XCTAssertEqual(try LiveSourceParser().parse(content.rawData), content.playlist)
        XCTAssertEqual(try LiveSourceDocument.mediaURLs(in: content.rawData), maps)
        XCTAssertEqual(try LiveSourceDocument.originalData(in: content.rawData), Data(text.utf8))
        XCTAssertThrowsError(try LiveSourceDocument.attaching(LiveSourceDefaults(live), to: Data(text.utf8),
            mediaURLs: [.init(url: maps[0].url, headers: [:], resolvedURL: "file:///private/file")]))
    }

    func testDefaultHeadersAreAppliedBeforeMediaMappingInAllFormatsAndObservations() throws {
        let live = LiveConfiguration(name: "Live", api: "csp_Live", userAgent: "LiveAgent", header: ["X-Provider": "present"])
        let target = "http://127.0.0.1:19978/proxy/media/owned"
        let headers = ["X-Provider": "present", "User-Agent": "LiveAgent"]
        let mapping = LiveMediaURLOverride(url: "http://127.0.0.1:9979/proxy", headers: headers, resolvedURL: target)
        for text in ["Group,#genre#\nChannel,http://127.0.0.1:9979/proxy",
                     "#EXTM3U\n#EXTINF:-1,Channel\nhttp://127.0.0.1:9979/proxy",
                     #"[{"name":"Group","channel":[{"name":"Channel","urls":["http://127.0.0.1:9979/proxy"]}]}]"#] {
            let content = try ProviderLiveContent(value: .string(text), configuration: live, baseURL: nil, mediaURLs: [mapping])
            let stream = try XCTUnwrap(content.playlist.groups.first?.channels.first?.streams.first)
            XCTAssertEqual(stream.url?.absoluteString, target)
            XCTAssertEqual(stream.headers, headers)
            var observed: [String] = []
            let cached = try LiveSourceParser().parseObserving(content.rawData) { item in
                observed.append(contentsOf: item.streams.compactMap { $0.url?.absoluteString })
            }
            XCTAssertEqual(cached, content.playlist)
            XCTAssertEqual(observed, [target])
        }
    }

    func testOversizedProviderDocumentIsRejected() {
        let text = String(repeating: "x", count: LiveSourceLoader.maximumSourceSize + 1)
        XCTAssertThrowsError(try ProviderLiveContent(value: .string(text), configuration: configuration, baseURL: base))
    }
}
