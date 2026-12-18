import XCTest
@testable import OKVideoCore

final class ConfigurationEnvelopeTests: XCTestCase {
    // Independent OpenSSL AES-128-CBC/PKCS7 vector, key fixture0000000000,
    // IV 1234567890123000. The envelope deliberately uses an uppercase key.
    private let vector = "2423464958545552452324018574817781e4032284ea1535efbf1f3cb2d471d6f25a24504195654e650495eb858b24e2b7f94026dc1377702da992b7a0e60fa7b42081d328b901479e24cb9fb7a09a49258a48d0307b9d9d22ec7bd8be81d0d31c05ac55288aa68722511631323334353637383930313233"
    private let json = #"{"sites":[{"key":"aes","name":"AES","type":1,"api":"https://fixture.test/api"}]}"#

    func testCBCMatchesIndependentVectorAndAcceptsWhitespace() throws {
        let decoder = ConfigurationPayloadDecoder()
        XCTAssertEqual(try decoder.decode(Data(vector.utf8)), Data(json.utf8))
        let spaced = vector.uppercased().enumerated().map { ($0.offset % 16 == 0 ? "\n " : "") + String($0.element) }.joined()
        XCTAssertEqual(try decoder.decode(Data(spaced.utf8)), Data(json.utf8))
    }

    func testNamedBase64EnvelopeCanContainCBC() async throws {
        let wrapped = "Fixture1**" + Data(vector.utf8).base64EncodedString()
        let loaded = try await ConfigurationLoader(httpClient: EnvelopeHTTP([:]))
            .load(.pasted(text: wrapped, baseURL: nil))
        XCTAssertEqual(loaded.configuration.sites.first?.key, "aes")
        XCTAssertEqual(loaded.rawData, Data(json.utf8))
    }

    func testMalformedCBCAndOversizedTransportFailClearly() throws {
        for value in ["2423", String(vector.dropLast()), vector.replacingOccurrences(of: "2324", with: "GGGG"),
                      String(vector.prefix(22)) + String(repeating: "00", count: 96) + String(vector.suffix(26))] {
            XCTAssertThrowsError(try ConfigurationPayloadDecoder().decode(Data(value.utf8))) { error in
                XCTAssertTrue(error.localizedDescription.contains("2423"))
            }
        }
        XCTAssertThrowsError(try ConfigurationPayloadDecoder().decode(Data(repeating: 32, count: ConfigurationParser.maximumConfigurationSize + 1)))
    }

    func testDepotUsesRedirectBaseSkipsBadEntriesAndPinsSelectedChild() async throws {
        let http = EnvelopeHTTP([
            "/start": .init(final: "https://cdn.test/config/depot.json", body: #"{"urls":[{}, {"url":"./bad.json"},{"name":"OK","url":"./good.json"}]}"#),
            "/config/bad.json": .init(body: #"{"sites":[{"type":"invalid"}]}"#),
            "/config/good.json": .init(final: "https://media.test/actual/api.json", body: json)
        ])
        let loaded = try await ConfigurationLoader(httpClient: http).load(.remote(URL(string: "https://source.test/start")!))
        XCTAssertEqual(loaded.source, .remote(URL(string: "https://cdn.test/config/good.json")!))
        XCTAssertEqual(loaded.baseURL, URL(string: "https://media.test/actual/"))
        XCTAssertEqual(loaded.rawData, Data(json.utf8))
        XCTAssertEqual(loaded.diagnostics.map(\.path), ["urls[0]", "urls[1]", "urls[2]"])
        XCTAssertEqual(loaded.diagnostics.last?.kind, .depotSelection)
    }

    func testDepotRejectsCyclesLocalFilesAndEmptyChildren() async throws {
        let http = EnvelopeHTTP([
            "/root": .init(body: #"{"urls":[{"url":"file:///etc/passwd"},{"url":"/root#cycle"},{"url":"/empty"},{"url":"/ok"}]}"#),
            "/empty": .init(body: #"{"sites":[]}"#), "/ok": .init(body: json)
        ])
        let loaded = try await ConfigurationLoader(httpClient: http).load(.remote(URL(string: "https://source.test/root")!))
        XCTAssertEqual(loaded.diagnostics.filter { $0.kind == .invalidEntry }.count, 3)
        let paths = await http.paths
        XCTAssertEqual(paths, ["/root", "/empty", "/ok"])
    }

    func testDepotLimitsDepthAndTotalRequests() async throws {
        var replies: [String: EnvelopeHTTP.Reply] = [:]
        for index in 0..<8 { replies["/\(index)"] = .init(body: "{\"urls\":[{\"url\":\"/\(index + 1)\"}]}") }
        let deep = EnvelopeHTTP(replies)
        do { _ = try await ConfigurationLoader(httpClient: deep).load(.remote(URL(string: "https://source.test/0")!)); XCTFail("Depth must be bounded") }
        catch { XCTAssertTrue(error.localizedDescription.contains("仓库")) }
        let depthPaths = await deep.paths; XCTAssertEqual(depthPaths.count, 5)
        let entries = (0..<20).map { "{\"url\":\"/bad\($0)\"}" }.joined(separator: ",")
        let wide = EnvelopeHTTP(["/root": .init(body: "{\"urls\":[\(entries)]}")])
        do { _ = try await ConfigurationLoader(httpClient: wide).load(.remote(URL(string: "https://source.test/root")!)); XCTFail("No valid child") }
        catch { }
        let paths = await wide.paths; XCTAssertEqual(paths.count, 9)
    }

    func testDepotCancellationAndRootErrorAreNotTreatedAsFallback() async throws {
        let http = EnvelopeHTTP(["/root": .init(body: #"{"msg":"source offline","urls":[{"url":"/ok"}]}"#), "/ok": .init(body: json)])
        do { _ = try await ConfigurationLoader(httpClient: http).load(.remote(URL(string: "https://source.test/root")!)); XCTFail("Root error") }
        catch { XCTAssertTrue(error.localizedDescription.contains("source offline")) }
        let paths = await http.paths; XCTAssertEqual(paths, ["/root"])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ConfigurationLoader(httpClient: http).load(.pasted(text: #"{"urls":[{"url":"https://source.test/ok"}]}"#, baseURL: nil))
        }
        do { _ = try await task.value; XCTFail("Cancellation") } catch is CancellationError { }
    }
}

private actor EnvelopeHTTP: HTTPClient {
    struct Reply { var final: String? = nil; let body: String }
    let replies: [String: Reply]
    var paths: [String] = []
    init(_ replies: [String: Reply]) { self.replies = replies }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        paths.append(request.url.path)
        guard let reply = replies[request.url.path] else { throw AppError.configuration("fixture unavailable") }
        return .init(url: reply.final.flatMap(URL.init(string:)) ?? request.url, statusCode: 200, headers: [:], body: Data(reply.body.utf8))
    }
}
