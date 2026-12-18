import Foundation
import XCTest
@testable import OKVideoCore

final class SourcePlaybackMetadataTests: XCTestCase {
    private let resultJSON = #"{"url":"https://media.invalid/video.mp4","parse":0,"position":42500,"subs":[{"url":"https://media.invalid/zh.ass","name":"简体","lang":"zh-Hans","flag":3}],"skips":[{"type":"middle","start":100000,"end":110000}],"timeshift":{"url":"https://media.invalid/result?time={time}","start":1700000000000,"window":60000},"web":{"url":"https://login.invalid"}}"#

    func testPlayerDecoderRetainsCompleteMetadataAndLegacyURLs() throws {
        let result = try decodedResult()
        XCTAssertEqual(result.subtitles, [URL(string: "https://media.invalid/zh.ass")!])
        XCTAssertEqual(result.subtitleTracks.first?.language, "zh-Hans")
        XCTAssertEqual(result.subtitleTracks.first?.flags, 3)
        XCTAssertEqual(result.skipSegments.first?.end, 110)
        XCTAssertEqual(result.timeshift?.windowMilliseconds, 60_000)
        XCTAssertEqual(result.position, 42_500)
        XCTAssertEqual(result.webRequest?.url.host, "login.invalid")
    }

    func testLegacySubtitleSetterRetainsMatchingMetadataAndDropsRemovedTracks() throws {
        var result = try decodedResult()
        let extra = URL(string: "https://media.invalid/en.srt")!
        result.subtitles = result.subtitles + [extra]
        XCTAssertEqual(result.subtitleTracks.map(\.flags), [3, 0])
        result.subtitles = [extra]
        XCTAssertEqual(result.subtitleTracks.count, 1)
        XCTAssertEqual(result.subtitleTracks.first?.url, extra)
        result.subtitles = []
        XCTAssertTrue(result.subtitleTracks.isEmpty)
    }

    func testDirectResolutionKeepsSourceMetadata() async throws {
        let result = try decodedResult()
        let resolved = try await resolve(result, parsed: nil)
        XCTAssertEqual(resolved.subtitleTracks, result.subtitleTracks)
        XCTAssertEqual(resolved.skipSegments, result.skipSegments)
        XCTAssertEqual(resolved.timeshift, result.timeshift)
        XCTAssertEqual(resolved.providerPositionMilliseconds, 42_500)
    }

    func testParserMetadataOverridesSourceAndEmptyParserInherits() async throws {
        var result = try decodedResult()
        result.needsParsing = true
        result.url = "https://page.invalid/watch?id=fixture"
        let bare = ParsedMedia(url: URL(string: "https://media.invalid/parsed.mp4")!)
        let inherited = try await resolve(result, parsed: bare)
        XCTAssertEqual(inherited.subtitleTracks, result.subtitleTracks)
        XCTAssertEqual(inherited.skipSegments, result.skipSegments)
        XCTAssertEqual(inherited.timeshift, result.timeshift)
        var replacement = bare
        replacement.subtitleTracks = [PlaybackSubtitle(url: URL(string: "https://media.invalid/en.srt")!, name: "English", language: "en", flags: 2)]
        replacement.skipSegments = [try XCTUnwrap(PlaybackSkipSegment(kind: .opening, startMilliseconds: 0, endMilliseconds: 5_000))]
        replacement.providerPositionMilliseconds = 10_000
        let overridden = try await resolve(result, parsed: replacement)
        XCTAssertEqual(overridden.url, replacement.url)
        XCTAssertEqual(overridden.subtitleTracks, replacement.subtitleTracks)
        XCTAssertEqual(overridden.skipSegments, replacement.skipSegments)
        XCTAssertEqual(overridden.providerPositionMilliseconds, 10_000)
        XCTAssertEqual(overridden.timeshift, result.timeshift)
    }

    func testJSONParserRetainsMetadataAtTopLevelAndInsideData() async throws {
        for body in [resultJSON, "{\"data\":\(resultJSON)}"] {
            let parsed = try await JSONParseExecutor(httpClient: MetadataHTTP(body: Data(body.utf8))).resolve(
                parser: .init(name: "json", type: 1, url: "https://parser.invalid/?url="), inputURL: "fixture", headers: [:])
            XCTAssertEqual(parsed.subtitleTracks.first?.flags, 3)
            XCTAssertEqual(parsed.skipSegments.first?.start, 100)
            XCTAssertEqual(parsed.timeshift?.windowMilliseconds, 60_000)
            XCTAssertEqual(parsed.providerPositionMilliseconds, 42_500)
        }
    }

    private func decodedResult() throws -> SitePlaybackResult {
        try SpiderResponseMapper.player(json(resultJSON), site: .init(key: "fixture", name: "Fixture", type: 3, api: "csp_Fixture"))
    }

    private func resolve(_ result: SitePlaybackResult, parsed: ParsedMedia?) async throws -> ResolvedMedia {
        let resolver = PlaybackResolver(parseExecutor: MetadataParser(result: parsed), mediaProbe: MetadataProbe())
        let request = PlaybackResolutionRequest(candidates: [.init(siteKey: "fixture", siteName: "Fixture", sourceName: "line", episodeName: "episode", result: result)],
            parsers: parsed == nil ? [] : [.init(name: "json", type: 1, url: "https://parser.invalid/?url=")])
        for await event in resolver.resolve(request) {
            if case .resolved(let media) = event { return media }
        }
        throw AppError.parsing("Metadata fixture did not resolve")
    }

    func testSubtitleAttributesAndDefaultForcedFlags() throws {
        let subtitles = FongMiPlaybackMetadata.subtitles(try json(#"[{"url":"https://media.invalid/zh.ass","name":"简体","lang":"zh-Hans","format":"text/x-ssa","flag":0},{"url":"/forced.srt","flag":2},{"url":"relative.vtt","flag":3},"https://media.invalid/string.srt",null,{}, {"url":""}]"#))
        XCTAssertEqual(subtitles.count, 4)
        XCTAssertEqual(subtitles[0].name, "简体")
        XCTAssertEqual(subtitles[0].language, "zh-Hans")
        XCTAssertEqual(subtitles[0].format, "text/x-ssa")
        XCTAssertEqual(subtitles[0].selectionFlags, 1)
        XCTAssertFalse(subtitles[0].isForced)
        XCTAssertTrue(subtitles[1].isForced)
        XCTAssertFalse(subtitles[1].isDefault)
        XCTAssertTrue(subtitles[2].isDefault)
        XCTAssertTrue(subtitles[2].isForced)
        XCTAssertTrue(subtitles[3].isForced)
        XCTAssertEqual(subtitles[3].name, "string.srt")
    }

    func testSubtitleAndSkipCollectionsAreBounded() {
        let subtitle: JSONValue = .object(["url": .string("https://media.invalid/sub.srt")])
        XCTAssertEqual(FongMiPlaybackMetadata.subtitles(.array(Array(repeating: subtitle, count: 300))).count, 256)
        let segment: JSONValue = .object(["type": .string("middle"), "start": .integer(1), "end": .integer(2)])
        XCTAssertEqual(FongMiPlaybackMetadata.skips(.array(Array(repeating: segment, count: 600))).count, 512)
    }

    func testSkipIntervalsUseMillisecondsAndExclusiveEnd() throws {
        let segments = FongMiPlaybackMetadata.skips(try json(#"[{"type":"opening","start":0,"end":90000},{"type":"middle","start":123450,"end":124000},{"type":"ending","start":900000}]"#))
        XCTAssertEqual(segments.count, 3)
        XCTAssertEqual(segments[0].end, 90)
        XCTAssertTrue(segments[0].contains(0))
        XCTAssertFalse(segments[0].contains(90))
        XCTAssertTrue(segments[1].contains(123.45))
        XCTAssertFalse(segments[1].contains(123.449))
        XCTAssertFalse(segments[1].contains(124))
        XCTAssertNil(segments[2].end)
        XCTAssertTrue(segments[2].contains(10_000))
        XCTAssertFalse(segments[2].contains(.infinity))
        XCTAssertFalse(segments[2].contains(.nan))
    }

    func testInvalidSkipEntriesDoNotBecomeToEndSegments() throws {
        let invalid = try json(#"[{"type":"ending","start":0},{"type":"opening","start":1},{"type":"middle","start":1,"end":null},{"type":"ending","start":10,"end":"bad"},{"type":"ending","start":-1,"end":20},{"type":"middle","start":20,"end":10},{"type":"middle","start":1,"end":1},{"type":"unknown","start":0,"end":2},{"type":"opening","end":2}]"#)
        XCTAssertTrue(FongMiPlaybackMetadata.skips(invalid).isEmpty)
    }

    func testSkipNumericStringsAndNullEnding() throws {
        let values = FongMiPlaybackMetadata.skips(try json(#"[{"type":"middle","start":"1000","end":"2000"},{"type":"ending","start":3000,"end":null}]"#))
        XCTAssertEqual(values.map(\.start), [1, 3])
        XCTAssertEqual(values.last?.kind, .ending)
    }

    func testTimeshiftUsesEpochMillisecondsAndReturnsToLiveWithZero() throws {
        let now: Int64 = 1_700_000_100_000
        let config = try XCTUnwrap(PlaybackTimeshift(urlTemplate: "https://media.invalid/seek?time={time}&token=a%2Fb",
            startMilliseconds: now - 100_000, windowMilliseconds: 60_000))
        XCTAssertEqual(config.bounds(nowMilliseconds: now), (now - 60_000)...now)
        XCTAssertEqual(config.seekEndpoint(position: 5.125, nowMilliseconds: now)?.query,
            "time=1700000045125&token=a%2Fb")
        XCTAssertEqual(config.seekEndpoint(position: 60, nowMilliseconds: now)?.query, "time=0&token=a%2Fb")
        XCTAssertEqual(config.seekEndpoint(position: 61, nowMilliseconds: now)?.query, "time=0&token=a%2Fb")
        XCTAssertEqual(config.seekEndpoint(position: -1, nowMilliseconds: now)?.query, "time=1700000040000&token=a%2Fb")
        XCTAssertNil(config.seekEndpoint(position: .infinity, nowMilliseconds: now))
        XCTAssertNil(config.seekEndpoint(position: .nan, nowMilliseconds: now))
    }

    func testTimeshiftWindowAdvancesAndEncodedMarkersAreCaseInsensitive() throws {
        let config = try XCTUnwrap(PlaybackTimeshift(urlTemplate: "https://media.invalid/seek/%7bTiMe%7d?again={TIME}",
            startMilliseconds: 10_000, windowMilliseconds: 20_000))
        XCTAssertEqual(config.bounds(nowMilliseconds: 15_000), 10_000...15_000)
        XCTAssertEqual(config.bounds(nowMilliseconds: 40_000), 20_000...40_000)
        XCTAssertEqual(config.endpoint(atMilliseconds: 12_345)?.absoluteString, "https://media.invalid/seek/12345?again=12345")
        XCTAssertNil(config.bounds(nowMilliseconds: 10_000))
        XCTAssertNil(config.bounds(nowMilliseconds: 9_000))
        XCTAssertNil(config.endpoint(atMilliseconds: -1))
    }

    func testTimeshiftRejectsInvalidURLAndLimitsWithoutIntegerOverflow() throws {
        for raw in ["file:///tmp/{time}", "https://media.invalid/no-marker", "javascript:{time}", "/relative/{time}"] {
            XCTAssertNil(PlaybackTimeshift(urlTemplate: raw, startMilliseconds: 1, windowMilliseconds: 2))
        }
        XCTAssertNil(PlaybackTimeshift(urlTemplate: "https://media.invalid/{time}", startMilliseconds: 0, windowMilliseconds: 2))
        XCTAssertNil(PlaybackTimeshift(urlTemplate: "https://media.invalid/{time}", startMilliseconds: 1, windowMilliseconds: 0))
        let extreme = try XCTUnwrap(PlaybackTimeshift(urlTemplate: "https://media.invalid/{time}", startMilliseconds: 1, windowMilliseconds: .max))
        XCTAssertEqual(extreme.bounds(nowMilliseconds: .max), 1...Int64.max)
        XCTAssertNotNil(extreme.seekEndpoint(position: 0, nowMilliseconds: .max))
        _ = extreme.seekEndpoint(position: Double(Int64.max) / 1_000 - 1, nowMilliseconds: .max)
        let decoded = FongMiPlaybackMetadata.timeshift(try json(#"{"url":"https://media.invalid/{time}","start":"1700000000000","window":60000}"#))
        XCTAssertEqual(decoded?.startMilliseconds, 1_700_000_000_000)
    }

    func testWebCookieRulesDefaultToRootURL() throws {
        let web = try XCTUnwrap(FongMiPlaybackMetadata.web(try json(#"{"url":"https://login.invalid/start","cookie":[{"keys":["sid","token"]}]}"#)))
        XCTAssertEqual(web.mode, .browser)
        XCTAssertEqual(web.cookies.first?.url, web.url)
        XCTAssertEqual(web.cookies.first?.keys, ["sid", "token"])
        let plain = try XCTUnwrap(FongMiPlaybackMetadata.web(try json(#"{"url":"http://page.invalid/","mode":"view"}"#)))
        XCTAssertEqual(plain.mode, .view)
        XCTAssertFalse(plain.isComplete(page: plain.url, initial: plain.snapshot(headers: [:]), headers: [:]))
    }

    func testWebCompletesOnlyWithAllKeysChangedStateAndSameOrigin() throws {
        let web = try XCTUnwrap(FongMiPlaybackMetadata.web(try json(#"{"url":"https://login.invalid/start","cookie":[{"keys":["sid","token"]}]}"#)))
        let initial = web.snapshot(headers: [web.url: "sid=old; token=keep"])
        XCTAssertFalse(web.isComplete(page: web.url, initial: initial, headers: [web.url: "sid=old; token=keep"]))
        XCTAssertFalse(web.isComplete(page: web.url, initial: initial, headers: [web.url: "sid=new; token="]))
        XCTAssertTrue(web.isComplete(page: URL(string: "https://LOGIN.invalid:443/done")!, initial: initial,
                                     headers: [web.url: "sid=new==; token=keep"]))
        for page in ["https://other.invalid/done", "http://login.invalid/done", "https://login.invalid:444/done"] {
            XCTAssertFalse(web.isComplete(page: URL(string: page)!, initial: initial, headers: [web.url: "sid=new; token=keep"]))
        }
    }

    func testAnyCompleteCookieGroupMayFinishButSnapshotsCannotCrossRequests() throws {
        let web = try XCTUnwrap(FongMiPlaybackMetadata.web(try json(#"{"url":"https://one.invalid/","cookie":[{"keys":["a"]},{"url":"https://two.invalid/login","keys":["b"]}]}"#)))
        let two = URL(string: "https://two.invalid/login")!
        XCTAssertTrue(web.isComplete(page: two, initial: web.snapshot(headers: [:]), headers: [two: "b=value"]))
        let other = try XCTUnwrap(ProviderWebRequest(url: two))
        XCTAssertFalse(web.isComplete(page: two, initial: other.snapshot(headers: [:]), headers: [two: "b=value"]))
    }

    func testWebRejectsMalformedCookieDeclarationsAndNonHTTPURLs() throws {
        for raw in [#"{"url":"file:///tmp/login"}"#, #"{"url":"https://login.invalid","mode":"external"}"#,
                    #"{"url":"https://login.invalid","cookie":[null]}"#, #"{"url":"https://login.invalid","cookie":[{"keys":[]}]}"#,
                    #"{"url":"https://login.invalid","cookie":[{"keys":[1]}]}"#,
                    #"{"url":"https://login.invalid","cookie":[{"url":"/relative","keys":["sid"]}]}"#] {
            XCTAssertNil(FongMiPlaybackMetadata.web(try json(raw)), raw)
        }
        for key in ["", "bad key", "a=b", "a;b", "汉字", "quote\"", "slash/", "back\\", "\n"] {
            XCTAssertNil(ProviderWebRequest.CookieGroup(url: URL(string: "https://login.invalid")!, keys: [key]))
        }
    }

    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }
}

private struct MetadataParser: ParseExecutor {
    let result: ParsedMedia?
    func resolve(parser: ParseConfiguration, inputURL: String, headers: HTTPHeaders) async throws -> ParsedMedia {
        guard let result else { throw AppError.parsing("Unexpected parser") }
        return result
    }
}

private struct MetadataProbe: MediaProbe {
    func validate(url: URL, headers: HTTPHeaders) async throws -> Bool { true }
}

private struct MetadataHTTP: HTTPClient {
    let body: Data
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        .init(url: request.url, statusCode: 200, headers: [:], body: body)
    }
}
