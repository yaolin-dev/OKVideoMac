import Foundation
import OKVideoCore
import XCTest
@testable import OKVideoMac

@MainActor
final class PythonSpiderProviderTests: XCTestCase {
    private let root = URL(string: "https://fixture.invalid/py/root.py")!

    func testRoutingResolvesRelativePythonAndRejectsOtherOwners() {
        let base = URL(string: "https://fixture.invalid/config/api.json")!
        let relative = SiteConfiguration(key: "py", name: "py", type: 3, api: "../py/中文.PY?version=1")
        XCTAssertEqual(PythonSpiderSiteProvider.sourceURL(site: relative, baseURL: base)?.path, "/py/中文.PY")
        for (type, api) in [(1, "https://fixture.invalid/a.py"), (3, "file:///tmp/a.py"),
                            (3, "csp_Python"), (3, "node:https://fixture.invalid/a.py"), (3, "https://fixture.invalid/a.js")] {
            XCTAssertNil(PythonSpiderSiteProvider.sourceURL(site: .init(key: "x", name: "x", type: type, api: api), baseURL: base))
        }
    }

    func testPreflightPinsOriginalBytesAndRedirectTargetWithoutExecutingThem() throws {
        let bytes = Data([0x23, 0x20, 0x63, 0x6f, 0x64, 0x69, 0x6e, 0x67, 0x3a, 0x20, 0x6c, 0x61, 0x74, 0x69, 0x6e, 0x31, 0x0a, 0xe9])
        let response = HTTPResponse(url: root, statusCode: 200, headers: [:], body: bytes)
        let descriptor = try FongMiPythonDescriptor.inspect(response)
        XCTAssertEqual(descriptor.sha256, FongMiJavaScriptDescriptor.digest(bytes))
        XCTAssertEqual(descriptor.rootURL, root.absoluteString)
        XCTAssertEqual(descriptor.identity, FongMiJavaScriptDescriptor.digest(Data((root.absoluteString + "\u{0}" + descriptor.sha256).utf8)))
        for invalid in [HTTPResponse(url: root, statusCode: 404, headers: [:], body: bytes),
                        HTTPResponse(url: root, statusCode: 200, headers: [:], body: Data()),
                        HTTPResponse(url: root, statusCode: 200, headers: [:], body: Data(repeating: 0, count: 5 * 1_024 * 1_024 + 1))] {
            XCTAssertThrowsError(try FongMiPythonDescriptor.inspect(invalid))
        }
    }

    func testConcurrentPreflightRunsOnceAndAndroidFailureDoesNotFallback() async throws {
        let http = PythonPlanHTTP(root: root)
        let provider = try makeProvider(http: http)
        XCTAssertTrue(provider.usesAndroidBridge)
        async let first: Void = provider.prepareRuntime()
        async let second: Void = provider.prepareRuntime()
        _ = try await (first, second)
        let requests = await http.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.maximumResponseBytes, 5 * 1_024 * 1_024)
        XCTAssertEqual(provider.androidBridgeProvider?.capability, .pythonSpider)
        do { _ = try await provider.action("login"); XCTFail("Android prerequisite must fail") }
        catch { XCTAssertTrue(error.localizedDescription.contains("fixture Android unavailable")) }
        let finalCount = await http.requests.count
        XCTAssertEqual(finalCount, 1)
    }

    func testFailedPreflightDoesNotCreateAndroidOwnerOrReplayDownload() async throws {
        let http = PythonPlanHTTP(root: root, fails: true)
        let provider = try makeProvider(http: http)
        for _ in 0..<2 {
            do { try await provider.prepareRuntime(); XCTFail("Missing root must fail") }
            catch { XCTAssertTrue(error.localizedDescription.contains("fixture source missing")) }
        }
        XCTAssertNil(provider.androidBridgeProvider)
        let count = await http.requests.count
        XCTAssertEqual(count, 1)
    }

    func testOwnersIncludeConfigurationSiteAndContentAndHistoryDropsCapabilities() throws {
        let descriptor = FongMiPythonDescriptor(schema: 1, rootURL: root.absoluteString, sha256: String(repeating: "a", count: 64))
        let other = FongMiPythonDescriptor(schema: 1, rootURL: root.absoluteString, sha256: String(repeating: "b", count: 64))
        let owner = AndroidDexBridgeClient.providerOwnerID(configurationID: "CONFIG", siteKey: "site", python: descriptor)
        XCTAssertEqual(owner, AndroidDexBridgeClient.providerOwnerID(configurationID: "config", siteKey: "site", python: descriptor))
        XCTAssertNotEqual(owner, AndroidDexBridgeClient.providerOwnerID(configurationID: "other", siteKey: "site", python: descriptor))
        XCTAssertNotEqual(owner, AndroidDexBridgeClient.providerOwnerID(configurationID: "config", siteKey: "other", python: descriptor))
        XCTAssertNotEqual(owner, AndroidDexBridgeClient.providerOwnerID(configurationID: "config", siteKey: "site", python: other))
        XCTAssertNil(AppState.persistentHistoryEpisodeReference("https://fixture.invalid/token", providerCapability: .pythonSpider))
        XCTAssertTrue(AppState.shouldWaitForCloudAuthorization(capability: .pythonSpider))
    }

    private func makeProvider(http: HTTPClient) throws -> PythonSpiderSiteProvider {
        try PythonSpiderSiteProvider(site: .init(key: "py", name: "py", type: 3, api: root.absoluteString),
            configurationID: UUID(), hosts: [], baseURL: nil, httpClient: http,
            bridge: AndroidDexBridgeClient(runtimePrerequisite: { throw AppError.spider("fixture Android unavailable") }))
    }
}

private actor PythonPlanHTTP: HTTPClient {
    let root: URL
    let fails: Bool
    private(set) var requests: [HTTPRequest] = []
    init(root: URL, fails: Bool = false) { self.root = root; self.fails = fails }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        try await Task.sleep(nanoseconds: 10_000_000)
        if fails { throw AppError.network("fixture source missing") }
        return HTTPResponse(url: root, statusCode: 200, headers: [:], body: Data("while True: pass".utf8))
    }
}
