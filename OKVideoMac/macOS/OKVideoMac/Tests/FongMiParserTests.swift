import Foundation
import Network
import OKVideoCore
import XCTest
@testable import OKVideoMac

@MainActor
final class FongMiAppParserTests: XCTestCase {
    func testClickPrecedenceAndConfiguredHeadersReachSniffer() async throws {
        for (site, result, expected) in [("site()", "result()", "site()"),
                                         ("", "result()", "result()"), ("", "", "parser()") ] {
            let sniffer = ParserRecordingSniffer()
            let executor = AppParseExecutor(httpClient: ParserSchedulingHTTP(), siteClick: site,
                                           snifferFactory: { sniffer })
            let parser = ParseConfiguration(name: "web", type: 0, url: "https://page.test/?url=",
                ext: .object(["header": .object(["User-Agent": .string("parser-agent")])]),
                extra: ["click": .string("parser()")])
            _ = try await executor.resolve(parser: parser, inputURL: "input",
                headers: ["Cookie": "source-only"], flag: "", allParsers: [], clickScript: result)
            XCTAssertEqual(sniffer.request?.clickScript, expected)
            XCTAssertEqual(sniffer.request?.headers, ["User-Agent": "parser-agent"])
        }
    }

    func testPlaybackResolverPassesResultClickToActualExecutor() async throws {
        let sniffer = ParserRecordingSniffer()
        let resolver = PlaybackResolver(parseExecutor: AppParseExecutor(httpClient: ParserSchedulingHTTP(),
            snifferFactory: { sniffer }), mediaProbe: ParserAcceptingProbe())
        let result = SitePlaybackResult(url: "https://page.test/watch", needsParsing: true,
                                       flag: "", click: "playResult()")
        var resolved = false
        for await event in resolver.resolve(.init(candidates: [.init(siteKey: "s", siteName: "s",
            sourceName: "line", episodeName: "ep", result: result)],
            parsers: [.init(name: "web", type: 0, url: "")])) {
            if case .resolved = event { resolved = true }
        }
        XCTAssertTrue(resolved)
        XCTAssertEqual(sniffer.request?.clickScript, "playResult()")
    }

    func testJarURLAdaptersMetadataAndHeaderPrecedence() async throws {
        for raw in [#"["first","https://media.test/first.m3u8","second","https://media.test/second.m3u8"]"#,
                    #"{"values":[{"n":"first","v":"https://media.test/first.m3u8"},{"n":"second","v":"https://media.test/second.m3u8"}],"position":0}"#] {
            let payload = try JSONDecoder().decode(JSONValue.self, from: Data("""
                {"url":\(raw),"format":"hls","jxFrom":"jar-origin","header":{"Cookie":"ignored"},
                 "subs":[{"url":"https://media.test/sub.srt","name":"简体","lang":"zh-Hans","flag":3}],
                 "position":42500,"skips":[{"type":"opening","start":0,"end":5000}]}
                """.utf8))
            let executor = AppParseExecutor(httpClient: ParserSchedulingHTTP(), jarResolver: { _, _, _, _ in payload })
            let media = try await executor.resolve(parser: .init(name: "jar", type: 2, url: "Fixture"),
                inputURL: "input", headers: ["User-Agent": "source-agent"])
            XCTAssertEqual(media.url.absoluteString, "https://media.test/first.m3u8")
            XCTAssertEqual(media.headers, ["User-Agent": "source-agent"])
            XCTAssertEqual(media.format, "hls")
            XCTAssertEqual(media.parserName, "jar-origin")
            XCTAssertEqual(media.subtitles.first?.lastPathComponent, "sub.srt")
            XCTAssertEqual(media.subtitleTracks.first?.name, "简体")
            XCTAssertEqual(media.subtitleTracks.first?.language, "zh-Hans")
            XCTAssertEqual(media.subtitleTracks.first?.flags, 3)
            XCTAssertEqual(media.providerPositionMilliseconds, 42_500)
            XCTAssertEqual(media.skipSegments.first?.end, 5)
        }
    }

    func testJarJXResultContinuesThroughSnifferAndOwnedURLMapper() async throws {
        let sniffer = ParserRecordingSniffer()
        let executor = AppParseExecutor(httpClient: ParserSchedulingHTTP(), jarResolver: { _, _, _, _ in
            .object(["url": .string("https://page.test/watch"), "jx": .integer(1)])
        }, mapMediaURL: { $0.replacingOccurrences(of: "page.test", with: "mapped.test") },
        snifferFactory: { sniffer })
        _ = try await executor.resolve(parser: .init(name: "jar", type: 3, url: "Fixture"), inputURL: "input", headers: [:])
        XCTAssertEqual(sniffer.request?.url.host, "mapped.test")
    }

    func testJarBusinessFailureNeverUsesStaleURL() async throws {
        let executor = AppParseExecutor(httpClient: ParserSchedulingHTTP(), jarResolver: { _, _, _, _ in
            .object(["url": .string("https://media.test/stale.m3u8"), "msg": .string("fixture expired")])
        })
        do {
            _ = try await executor.resolve(parser: .init(name: "jar", type: 2, url: "Fixture"), inputURL: "input", headers: [:])
            XCTFail("Provider error must remain terminal")
        } catch { XCTAssertTrue(error.localizedDescription.contains("fixture expired")) }
    }

    func testAggregationStartsNextCandidateBeforeSlowPeersFinishAndCancelsLosers() async throws {
        let http = ParserSchedulingHTTP()
        let executor = AppParseExecutor(httpClient: http, timeout: 2)
        let parsers = ["fail", "slow1", "slow2", "winner"].map {
            ParseConfiguration(name: $0, type: 1, url: "https://parser.test/\($0)?url=")
        }
        let media = try await executor.resolve(parser: .init(name: "all", type: 4, url: ""),
            inputURL: "input", headers: ["Cookie": "selected-parser-only"], flag: "", allParsers: parsers)
        XCTAssertEqual(media.parserName, "winner")
        let state = await http.snapshot()
        XCTAssertEqual(Set(state.paths), Set(["/fail", "/slow1", "/slow2", "/winner"]))
        XCTAssertEqual(state.active, 0)
        XCTAssertLessThanOrEqual(state.peak, 3)
        XCTAssertTrue(state.headers.allSatisfy { $0.dictionary.isEmpty })
    }

    func testAggregationHasOneDeadlineAndCancelsAllNetworkWork() async throws {
        let http = ParserSchedulingHTTP()
        let executor = AppParseExecutor(httpClient: http, timeout: 0.1)
        let started = ProcessInfo.processInfo.systemUptime
        do {
            _ = try await executor.resolve(parser: .init(name: "all", type: 4, url: ""), inputURL: "input",
                headers: [:], flag: "", allParsers: (0..<10).map {
                    .init(name: "slow\($0)", type: 1, url: "https://parser.test/slow\($0)?url=")
                })
            XCTFail("Must time out")
        } catch { XCTAssertTrue(error.localizedDescription.contains("超时")) }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 2)
        let state = await http.snapshot()
        XCTAssertEqual(state.active, 0)
        XCTAssertEqual(state.paths.count, 3)
    }

    func testPrecancelledParserDoesNotStartNetwork() async {
        let http = ParserSchedulingHTTP()
        let executor = AppParseExecutor(httpClient: http)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await executor.resolve(parser: .init(name: "json", type: 1, url: "https://parser.test/winner?url="),
                    inputURL: "input", headers: [:])
                return false
            } catch is CancellationError { return true } catch { return false }
        }.value
        XCTAssertTrue(cancelled)
        let state = await http.snapshot()
        XCTAssertTrue(state.paths.isEmpty)
    }

    func testRealWebKitExecutesClickBeforeFindingMedia() async throws {
        let server = try ParserPageServer()
        let base = try await server.start()
        defer { server.close() }
        let executor = AppParseExecutor(httpClient: URLSessionHTTPClient(), timeout: 10)
        let media = try await executor.resolve(parser: .init(name: "web", type: 0, url: ""),
            inputURL: base.appendingPathComponent("page").absoluteString, headers: ["User-Agent": "fixture-agent"],
            flag: "", allParsers: [], clickScript: "document.getElementById('play').click()")
        XCTAssertEqual(media.url.path, "/clicked.m3u8")
        XCTAssertEqual(media.headers["User-Agent"], "fixture-agent")
    }

    func testRealWebKitRunsClickBeforeRulesAndContinuesAfterOptionalScriptError() async throws {
        let server = try ParserPageServer()
        let base = try await server.start()
        defer { server.close() }
        for (click, rule) in [("window.fixtureReady=true", "if(window.fixtureReady) fetch('/rule.m3u8')"),
                              ("throw new Error('optional click')", "fetch('/rule.m3u8')")] {
            let executor = AppParseExecutor(httpClient: URLSessionHTTPClient(),
                sniffingPolicy: .init(rules: [.init(hosts: ["127.0.0.1"], script: [rule])]), timeout: 10)
            let media = try await executor.resolve(parser: .init(name: "web", type: 0, url: ""),
                inputURL: base.appendingPathComponent("page").absoluteString, headers: [:],
                flag: "", allParsers: [], clickScript: click)
            XCTAssertEqual(media.url.path, "/rule.m3u8")
        }
    }
}

@MainActor private final class ParserRecordingSniffer: WebSnifferClient {
    var request: WebSniffRequest?
    func sniff(_ request: WebSniffRequest) async throws -> SniffedMedia {
        self.request = request
        return .init(url: URL(string: "https://media.test/fixture.m3u8")!, headers: request.headers, sourcePageURL: request.url)
    }
    func cancel() {}
}

private struct ParserAcceptingProbe: MediaProbe {
    func validate(url: URL, headers: HTTPHeaders) async throws -> Bool { true }
}

private actor ParserSchedulingHTTP: HTTPClient {
    var paths: [String] = [], headers: [HTTPHeaders] = []
    var active = 0, peak = 0
    func snapshot() -> (paths: [String], headers: [HTTPHeaders], active: Int, peak: Int) { (paths, headers, active, peak) }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        paths.append(request.url.path); headers.append(request.headers)
        active += 1; peak = max(active, peak)
        defer { active -= 1 }
        if request.url.path.contains("slow") { try await Task.sleep(nanoseconds: 30_000_000_000) }
        if request.url.path == "/fail" { throw AppError.parsing("fixture failed") }
        return .init(url: request.url, statusCode: 200, headers: [:],
                     body: Data(#"{"url":"https://media.test/winner.m3u8"}"#.utf8))
    }
}

private final class ParserPageServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "ParserPageServer")
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }
    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                if case .ready = state, let port = self.listener.port {
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(port.rawValue)")!)
                } else if case .failed(let error) = state {
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                connection.start(queue: self.queue)
                self.receive(connection, data: Data())
            }
            listener.start(queue: queue)
        }
    }
    private func receive(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] bytes, _, complete, error in
            let data = data + (bytes ?? Data())
            guard error == nil, data.count < 16384 else { connection.cancel(); return }
            guard data.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if !complete { self?.receive(connection, data: data) } else { connection.cancel() }
                return
            }
            let body = Data("<html><body><button id='play' onclick=\"fetch('/clicked.m3u8')\">Play</button></body></html>".utf8)
            let header = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
    func close() { listener.cancel() }
}
