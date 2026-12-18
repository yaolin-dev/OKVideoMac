import XCTest
@testable import OKVideoCore

final class ConfigurationCompatibilityTests: XCTestCase {
    private let site = #"{"key":"valid","name":"Valid","type":3,"api":"csp_Test"}"#

    func testEmptyLivePlaceholderDoesNotRejectVideoConfiguration() throws {
        let result = try parse("{\"sites\":[\(site)],\"lives\":[{}]}")
        XCTAssertEqual(result.configuration.sites.map(\.key), ["valid"])
        XCTAssertEqual(result.configuration.lives, [])
        XCTAssertEqual(result.diagnostics.map(\.path), ["lives[0]"])
        XCTAssertEqual(result.diagnostics.first?.kind, .emptyPlaceholder)
    }

    func testNumericStringsKeepRuntimeAndSearchSemantics() throws {
        let result = try parse(#"{"sites":[{"key":"string","name":"String","type":"3","api":"csp_Test","searchable":"0","quickSearch":"0","timeout":"60","indexs":"1"}],"parses":[{"name":"Web","type":"3","url":"Web"}]}"#)
        let value = try XCTUnwrap(result.configuration.sites.first)
        XCTAssertEqual(value.type, 3)
        XCTAssertEqual(value.searchable, 0)
        XCTAssertEqual(value.quickSearch, 0)
        XCTAssertEqual(value.timeout, 60)
        XCTAssertEqual(value.indexs, 1)
        XCTAssertEqual(result.configuration.parses.first?.type, 3)
    }

    func testNullOptionalCollectionsUseDefaults() throws {
        let result = try parse("{\"sites\":[\(site)],\"lives\":null,\"parses\":null,\"doh\":null,\"rules\":null}")
        XCTAssertEqual(result.configuration.sites.count, 1)
        XCTAssertTrue(result.configuration.lives.isEmpty)
        XCTAssertTrue(result.diagnostics.isEmpty)
    }

    func testInvalidEntriesAreIsolatedWithOriginalIndices() throws {
        let result = try parse("{\"sites\":[{},\(site),{\"key\":\"invalid\",\"name\":\"Invalid\",\"type\":\"three\",\"api\":\"csp_Test\"}],\"lives\":[{\"name\":\"bad\"}],\"parses\":[42]}")
        XCTAssertEqual(result.configuration.sites.map(\.key), ["valid"])
        XCTAssertEqual(Set(result.diagnostics.map(\.path)), ["sites[0]", "sites[2]", "lives[0]", "parses[0]"])
        XCTAssertTrue(result.diagnostics.first(where: { $0.path == "sites[2]" })!.message.contains("type"))
    }

    func testAllInvalidSitesAreRejectedInsteadOfPublishingEmptySource() throws {
        XCTAssertThrowsError(try parse(#"{"sites":[{"key":"bad","name":"Bad","type":"three","api":"csp_Test"}]}"#))
        XCTAssertThrowsError(try parse(#"{"sites":{}}"#))
        XCTAssertThrowsError(try parse(#"{"sites":[],"sites":[]}"#))
    }

    func testFirstValidDuplicateWinsWithDiagnostic() throws {
        let result = try parse("{\"sites\":[\(site),\(site)],\"lives\":[{\"name\":\"tv\",\"url\":\"https://example.invalid/live\"},{\"name\":\"tv\",\"url\":\"https://example.invalid/other\"}]}")
        XCTAssertEqual(result.configuration.sites.count, 1)
        XCTAssertEqual(result.configuration.lives.first?.url, "https://example.invalid/live")
        XCTAssertEqual(result.diagnostics.filter { $0.kind == .duplicateEntry }.count, 2)
    }

    func testLoaderKeepsOriginalBytesAndDiagnostics() async throws {
        let text = "{\"sites\":[\(site)],\"lives\":[{}]}"
        let loaded = try await ConfigurationLoader(httpClient: NoNetwork()).load(.pasted(text: text, baseURL: nil))
        XCTAssertEqual(loaded.rawData, Data(text.utf8))
        XCTAssertEqual(loaded.diagnostics.first?.path, "lives[0]")
        XCTAssertEqual(loaded.configuration.sites.count, 1)
    }


    func testAdmissionRejectsEmptyRootsOptionalOnlyAndInvalidLiveWithoutDiscardingDiagnostics() async throws {
        for text in ["{}", #"{"sites":[],"lives":[]}"#, #"{"lives":[{}]}"#,
                     #"{"lives":[{"name":"Empty","url":" "}]}"#,
                     #"{"lives":[{"name":"Empty","groups":[{"name":"Group","channel":[]}]}]}"#,
                     #"{"parses":[{"name":"Parser","type":0,"url":"https://example.invalid/parse"}]}"#] {
            XCTAssertThrowsError(try ConfigurationParser().parseUsable(Data(text.utf8)))
            do {
                _ = try await ConfigurationLoader(httpClient: NoNetwork()).load(.pasted(text: text, baseURL: nil))
                XCTFail("Empty source reached the import/refresh boundary")
            } catch { XCTAssertTrue(error.localizedDescription.contains("没有可用")) }
        }
        do { _ = try ConfigurationParser().parseUsable(Data(#"{"lives":[{}]}"#.utf8)); XCTFail() }
        catch { XCTAssertTrue(error.localizedDescription.contains("lives[0]")) }
    }

    func testAdmissionAcceptsLiveOnlyAndPreservesValidVODBesideInvalidLive() throws {
        for text in [#"{"lives":[{"name":"Live","url":"https://example.invalid/tv"}]}"#,
                     #"{"lives":[{"name":"Live","groups":[{"name":"Group","channel":[{"name":"Channel","urls":["https://example.invalid/tv"]}]}]}]}"#] {
            XCTAssertEqual(try ConfigurationParser().parseUsable(Data(text.utf8)).lives.count, 1)
        }
        let data = Data("{\"sites\":[\(site)],\"lives\":[{\"name\":\"Empty\",\"url\":\" \"}]}".utf8)
        XCTAssertEqual(try ConfigurationParser().parseUsable(data).sites.count, 1)
        XCTAssertEqual(try ConfigurationParser().parseWithDiagnostics(data).diagnostics.first?.path, "lives[0]")
    }

    private func parse(_ text: String) throws -> ConfigurationParseResult {
        try ConfigurationParser().parseWithDiagnostics(Data(text.utf8))
    }
}

private struct NoNetwork: HTTPClient {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw AppError.network("Unexpected network call") }
}
