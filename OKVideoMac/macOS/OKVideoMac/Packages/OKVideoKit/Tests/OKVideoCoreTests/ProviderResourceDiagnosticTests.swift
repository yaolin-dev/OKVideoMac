import XCTest
@testable import OKVideoCore

final class ProviderResourceDiagnosticTests: XCTestCase {
    func testActionableFailureReasonsSurviveAndSecretsAreRedacted() {
        let cases: [(Error, ProviderFailureDiagnostic.Code)] = [
            (AppError.spider("SPIDER_CLASS_MISSING: csp_FixtureMissing"), .missingClass),
            (AppError.spider("站点所需的 Spider 类不在当前 JAR 中"), .missingClass),
            (AppError.spider("CATVOD_COMPONENT_MISSING: python"), .missingComponent),
            (AppError.spider("java.lang.NoSuchMethodError: a.b"), .incompatibleAPI),
            (HTTPClientError.statusCode(404), .resourceMissing),
            (HTTPClientError.statusCode(403), .accessDenied),
            (AppError.spider("JSONException: End of input"), .emptyResponse),
            (HTTPClientError.timeout, .timeout),
            (HTTPClientError.transport("TLS connection failed -9806"), .tls)
        ]
        for (error, code) in cases { XCTAssertEqual(ProviderFailureDiagnostic(error).code, code) }
        let value = ProviderFailureDiagnostic(AppError.spider("unknown token=secret-value https://user:password@example.invalid/a?token=private-value"))
        XCTAssertFalse(value.detail.contains("secret-value")); XCTAssertFalse(value.detail.contains("private-value"))
        XCTAssertFalse(value.message().contains("http"))
        XCTAssertEqual(value.code, .invalidResponse)
    }

    func testResourceInventoryResolvesFinalBaseAndCoalescesAffectedFields() throws {
        let config = try ConfigurationParser().parse(Data(#"{"sites":[{"key":"a","name":"A","type":3,"api":"./js/root.js","ext":"./js/a.js"},{"key":"b","name":"B","type":3,"api":"./js/root.js"},{"key":"c","name":"C","type":3,"api":"csp_API","ext":"https://api.example.invalid/"}]}"#.utf8))
        let resources = ConfigurationResourcePreflight.resources(in: config, baseURL: URL(string: "https://final.example.invalid/config/"))
        XCTAssertEqual(resources.count, 2)
        XCTAssertEqual(resources[0].url.absoluteString, "https://final.example.invalid/config/js/root.js")
        XCTAssertEqual(resources[0].fields, ["sites[0].api", "sites[1].api"])
        XCTAssertEqual(config.sites[0].api, "./js/root.js") // Advisory, not a source rewrite.
    }

    func testMissingForbiddenAndHTMLAreNotReportedAsReachable() async throws {
        let client = PreflightClient()
        let resources = ["good", "missing", "denied", "html"].map {
            ConfigurationResourcePreflight.Resource(url: URL(string: "https://example.invalid/\($0).js")!, fields: [$0])
        }
        let result = try await ConfigurationResourcePreflight(httpClient: client).check(resources)
        XCTAssertEqual(result.map(\.outcome), [.reachable, .missing, .denied, .unexpectedContent])
        XCTAssertEqual(result.map(\.fields), [["good"], ["missing"], ["denied"], ["html"]])
        let requests = await client.requests
        XCTAssertEqual(requests.count, 4)
        XCTAssertTrue(requests.allSatisfy { $0.method == .get && $0.responsePrefixBytes == 1024 && $0.totalTimeout == 4 && $0.retryPolicy == .none })
    }

    func testBudgetCapsResourcesWithoutMislabelingUnprobedItems() async throws {
        let client = PreflightClient()
        let resources = (0..<40).map {
            ConfigurationResourcePreflight.Resource(url: URL(string: "https://example.invalid/\($0).py")!, fields: ["sites[\($0)].api"])
        }
        let result = try await ConfigurationResourcePreflight(httpClient: client).check(resources)
        XCTAssertEqual(result.count, 32)
        let requests = await client.requests
        XCTAssertEqual(requests.count, 32)
    }

    func testCancelledProbeDoesNotPublishFailureOrSuccess() async {
        let resource = ConfigurationResourcePreflight.Resource(url: URL(string: "https://example.invalid/a.js")!, fields: ["sites[0].api"])
        do {
            _ = try await ConfigurationResourcePreflight(httpClient: CancelledPreflightClient()).check([resource])
            XCTFail("Cancellation must propagate")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
}

private actor PreflightClient: HTTPClient {
    var requests: [HTTPRequest] = []
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        let name = request.url.deletingPathExtension().lastPathComponent
        return HTTPResponse(url: request.url, statusCode: name == "missing" ? 404 : name == "denied" ? 403 : 200,
            headers: [:], body: Data((name == "html" ? "<!doctype html><html>login</html>" : "export default {}").utf8))
    }
}
private struct CancelledPreflightClient: HTTPClient {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw HTTPClientError.cancelled }
}
