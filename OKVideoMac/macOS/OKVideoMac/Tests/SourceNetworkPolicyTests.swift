import Foundation
import XCTest
import OKVideoCore
import OKVideoPersistence
@testable import OKVideoMac

@MainActor
final class SourceNetworkPolicyTests: XCTestCase {
    func testNodeNetworkChangePreservesLoginNamespaceButChangesRuntimeScope() throws {
        let id = UUID(), descriptor = try NodeBundleSourceDescriptor(url: URL(string: "https://publisher.invalid/bundle.js.md5")!)
        let a = NodeRuntimeProfileNamespace(configurationID: id, descriptor: descriptor)
        let b = NodeRuntimeProfileNamespace(configurationID: id, descriptor: descriptor,
            networkContext: .init(configurationID: id.uuidString, hosts: ["fixture.invalid=127.0.0.1"], networkPolicy: .system))
        XCTAssertEqual(a.storageKey, b.storageKey)
        XCTAssertNotEqual(a, b)
        XCTAssertNotEqual(b.storageKey, NodeRuntimeProfileNamespace(configurationID: UUID(), descriptor: descriptor).storageKey)
    }

    func testBothNodeContractsInstallNetworkTransportBeforeLoadingBundle() throws {
        let bundled = try XCTUnwrap(Bundle.main.url(forResource: "source-network", withExtension: "js"), "The transport must be in the application, not just the test bundle")
        XCTAssertEqual(NodeBundleRuntimeService.sha256Hex(try Data(contentsOf: bundled)), "1deb669cc988112e144dc2be474d182109e293172fa37c59551cdac4361ac6a9")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let additions = ["OKVIDEO_SOURCE_NETWORK_MODULE": "/fixture/module.js", "OKVIDEO_SOURCE_NETWORK_CONTEXT": "/fixture/context.json"]
        for contract in [NodeRuntimeContractKind.service, .hostIntegrated] {
            let plan = try NodeRuntimeContractFactory.makePlan(contract: contract, runtimeDirectory: root,
                profileURL: root.appendingPathComponent("profile.json"), transferEnvironment: additions)
            XCTAssertEqual(plan.environmentAdditions["OKVIDEO_SOURCE_NETWORK_MODULE"], additions["OKVIDEO_SOURCE_NETWORK_MODULE"])
            let install = try XCTUnwrap(plan.launcherScript.range(of: ".installSourceNetwork(context)"))
            let load = try XCTUnwrap(plan.launcherScript.range(of: "require(bundlePath)"))
            XCTAssertLessThan(install.lowerBound, load.lowerBound)
            let env = try NodeBundleRuntimeService.sanitizedNodeEnvironment(bundlePath: root.appendingPathComponent("index.js"),
                runtimeDirectory: root, temporaryDirectory: root, contractAdditions: plan.environmentAdditions)
            XCTAssertNil(env["HTTP_PROXY"]); XCTAssertNil(env["NODE_OPTIONS"])
        }
    }

    private func record() throws -> StoredConfiguration {
        let configuration = FongMiConfiguration(spider: "https://fixture.invalid/source.jar",
            sites: [.init(key: "site", name: "Fixture", type: 3, api: "csp_Fixture")],
            doh: [.init(name: "DNS", url: "https://dns.invalid/query")],
            proxy: [.init(name: "Proxy", urls: ["http://user:secret@proxy.invalid:8080"], hosts: ["fixture.invalid"])],
            headers: [.init(host: "fixture.invalid", header: .object(["X-Source": .string("fixture")]))])
        return StoredConfiguration(name: "Fixture", sourceKind: .pasted,
            rawData: try JSONEncoder().encode(configuration), isActive: true)
    }
    private func preferences() -> SourceNetworkPreferences {
        let name = "source-network-tests-\(UUID())", defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return .init(defaults: defaults)
    }
    func testLocalSelectionSurvivesReloadAndIsIsolatedByConfigurationID() throws {
        let preferences = preferences(), record = try record(), original = record.rawData
        let choice = ConfigurationNetworkSelection(dohURL: "https://dns.invalid/query", useConfiguredProxies: true)
        try preferences.save(choice, record: record)
        XCTAssertEqual(try SourceNetworkPreferences(defaults: preferences.defaults).load(record.id), choice)
        XCTAssertEqual(try preferences.load(UUID()), .init())
        XCTAssertEqual(record.rawData, original)
        try preferences.save(.init(), record: record)
        XCTAssertEqual(try preferences.load(record.id), .init())
    }
    func testFailedSaveKeepsPreviousChoiceAndRunningSnapshot() throws {
        let preferences = preferences(), record = try record()
        let configuration = try AppState.configurationContent(for: record)
        try preferences.save(.init(useConfiguredProxies: true), record: record)
        let captured = preferences.capture(record: record, configuration: configuration)
        XCTAssertThrowsError(try preferences.save(.init(dohURL: "removed"), record: record))
        XCTAssertTrue(try preferences.load(record.id).useConfiguredProxies)
        try preferences.save(.init(), record: record)
        XCTAssertEqual(try captured.get().proxy.count, 1)
        XCTAssertTrue(try preferences.capture(record: record, configuration: configuration).get().proxy.isEmpty)
    }
    func testCorruptPreferenceFailsExplicitlyAndCanBeRepaired() throws {
        let preferences = preferences(), record = try record()
        preferences.defaults.set("broken", forKey: "configuration.network.v1." + record.id.uuidString.lowercased())
        XCTAssertThrowsError(try preferences.load(record.id))
        XCTAssertThrowsError(try preferences.capture(record: record, configuration: AppState.configurationContent(for: record)).get())
        try preferences.save(.init(), record: record)
        XCTAssertEqual(try preferences.load(record.id), .init())
    }
    func testActiveSettingsSaveUsesTheSamePersistentPreferencesWithoutChangingSourceBytes() throws {
        let preferences = preferences(), record = try record()
        let state = AppState(environment: nil, sourceNetworkPreferences: preferences)
        try state.setSettingsConfigurationsForTesting([record])
        let choice = ConfigurationNetworkSelection(dohURL: "https://dns.invalid/query", useConfiguredProxies: true)
        let active = try state.activeNetworkConfiguration(for: record)
        XCTAssertEqual(active, state.activeConfiguration)
        try state.saveSourceNetworkSelection(choice, record: record)
        XCTAssertThrowsError(try state.saveSourceNetworkSelection(.init(dohURL: "removed"), record: record))
        XCTAssertEqual(try state.sourceNetworkSelection(for: record.id), choice)
        XCTAssertEqual(try preferences.load(record.id), choice)
        XCTAssertEqual(state.activeConfigurationRecord?.rawData, record.rawData)
    }
    func testSettingsRejectReplacedOrInactiveConfigurationWithoutWriting() throws {
        let state = AppState(environment: nil, sourceNetworkPreferences: preferences()), original = try record()
        try state.setSettingsConfigurationsForTesting([original])
        var replaced = original
        replaced.rawData = try JSONEncoder().encode(FongMiConfiguration(sites: [.init(key: "new", name: "New", type: 1, api: "https://fixture.invalid")]))
        try state.setSettingsConfigurationsForTesting([replaced])
        XCTAssertThrowsError(try state.activeNetworkConfiguration(for: original))
        XCTAssertThrowsError(try state.saveSourceNetworkSelection(.init(), record: original))
        try state.setSettingsConfigurationsForTesting([])
        XCTAssertThrowsError(try state.saveSourceNetworkSelection(.init(), record: original))
        XCTAssertEqual(try state.sourceNetworkSelection(for: original.id), .init())
    }
    func testProviderAndStaticDanmakuShareOpaqueNetworkOwnerAndPayload() throws {
        let record = try record(), configuration = try AppState.configurationContent(for: record)
        let policy = try ConfigurationNetworkPolicy.resolve(configuration, selection: .init(useConfiguredProxies: true))
        let bridge = AndroidDexBridgeClient(runtimePrerequisite: { throw AppError.spider("must not launch") })
        let provider = try AndroidDexSpiderSiteProvider(site: configuration.sites[0], configurationID: record.id,
            configurationHosts: [], jarReference: configuration.spider!, baseURL: nil, bridge: bridge, networkPolicy: .success(policy))
        let request = try bridge.danmakuRequest(site: configuration.sites[0], configurationID: record.id.uuidString.lowercased(),
            hosts: [], jarReference: configuration.spider!, baseURL: nil, networkPolicy: policy)
        let body = try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(request.body)).objectValue!
        XCTAssertEqual(body["providerOwnerID"]?.stringValue, provider.cloudAccountScopeID)
        XCTAssertFalse(provider.cloudAccountScopeID!.contains("secret"))
        let sent = try JSONDecoder().decode(ConfigurationNetworkPolicy.self, from: JSONEncoder().encode(body["networkPolicy"]!))
        XCTAssertEqual(sent, policy)
        let base = AndroidDexBridgeClient.providerOwnerID(configurationID: record.id.uuidString, siteKey: "site",
            jarURL: URL(string: configuration.spider!)!, jarMD5: "")
        XCTAssertEqual(try AndroidDexBridgeClient.networkScopedOwnerID(base, policy: .system), base)
        XCTAssertNotEqual(provider.cloudAccountScopeID, base)
    }
    func testInvalidPolicyStopsJavaAndPythonBeforeRuntimeOrPreflight() async throws {
        let bridge = AndroidDexBridgeClient(runtimePrerequisite: { XCTFail("Must not prepare Android"); throw URLError(.unsupportedURL) })
        let failure: Result<ConfigurationNetworkPolicy, Error> = .failure(AppError.configuration("chosen DNS removed"))
        let java = try AndroidDexSpiderSiteProvider(site: .init(key: "java", name: "Java", type: 3, api: "csp_Fixture"),
            configurationID: UUID(), configurationHosts: [], jarReference: "https://fixture.invalid/source.jar",
            baseURL: nil, bridge: bridge, networkPolicy: failure)
        XCTAssertNil(java.cloudAccountScopeID)
        do { _ = try await java.home(); XCTFail("Missing error") }
        catch { XCTAssertTrue(error.localizedDescription.contains("chosen DNS removed")) }
        let python = try PythonSpiderSiteProvider(site: .init(key: "py", name: "Python", type: 3, api: "https://fixture.invalid/root.py"),
            configurationID: UUID(), hosts: [], baseURL: nil, httpClient: NetworkPolicyRejectHTTP(), bridge: bridge, networkPolicy: failure)
        do { try await python.prepareRuntime(); XCTFail("Missing error") }
        catch { XCTAssertTrue(error.localizedDescription.contains("chosen DNS removed")) }
        XCTAssertNil(python.androidBridgeProvider)
    }
    // Controlled fixture only. Production data and login stores are never used.
    private func integrationClient(proxy: Bool = false) throws -> (SourceNetworkHTTPClient, Int) {
        guard let text = ProcessInfo.processInfo.environment["OKVIDEO_SOURCE_NETWORK_FIXTURE_PORT"],
              let port = Int(text) else { throw XCTSkip("Requires the isolated Android HTTP fixture") }
        let configuration = FongMiConfiguration(sites: [],
            proxy: proxy ? [.init(name: "Fixture", urls: ["http://10.0.2.2:\(port)"], hosts: ["fixture.invalid"])] : [],
            headers: [.init(host: "fixture.invalid", header: .object(["X-Source": .string("fixture")]))])
        let context = ConfigurationRequestContext(configurationID: UUID().uuidString,
            hosts: proxy ? [] : ["fixture.invalid=10.0.2.2", "cross.invalid=10.0.2.2"],
            networkPolicy: try .resolve(configuration, selection: .init(useConfiguredProxies: proxy)))
        let client = SourceNetworkHTTPClient(base: NetworkPolicyRejectHTTP(), context: .success(context),
            fallbackProxy: MediaPlaybackNetworkPlan.bridgeConfiguration(enabled: false, settings: [:])) { context in
            let response = try await URLSessionHTTPClient.isolatedLoopback().send(.init(
                url: URL(string: "http://127.0.0.1:19978/v1/source-network")!, method: .post,
                headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(context), retryPolicy: .none))
            let value = try JSONSerialization.jsonObject(with: response.body) as! [String: Any]
            let token = try XCTUnwrap(value["token"] as? String)
            return URL(string: "http://127.0.0.1:19978/v1/source-network/" + token)!
        }
        return (client, port)
    }
    func testNativeToAndroidHeadersCookiesRangeAndBodyLimit() async throws {
        let (client, port) = try integrationClient()
        func url(_ path: String) -> URL { URL(string: "http://fixture.invalid:\(port)" + path)! }
        let first = try await client.send(.init(url: url("/set-cookie"), retryPolicy: .none))
        XCTAssertEqual(first.statusCode, 200)
        let echo = try await client.send(.init(url: url("/echo"), retryPolicy: .none))
        let values = try JSONSerialization.jsonObject(with: echo.body) as! [String: String]
        XCTAssertEqual(values["x-source"], "fixture"); XCTAssertEqual(values["cookie"], "fixture=retained")
        XCTAssertFalse(values.keys.contains { $0.hasPrefix("x-okvideo-") })
        let (other, _) = try integrationClient()
        let isolated = try await other.send(.init(url: url("/echo"), retryPolicy: .none))
        let separate = try JSONSerialization.jsonObject(with: isolated.body) as! [String: String]
        XCTAssertNil(separate["cookie"])
        let ranged = try await client.send(.init(url: url("/range"), headers: ["Range": "bytes=2-4"], retryPolicy: .none))
        XCTAssertEqual(ranged.statusCode, 206); XCTAssertEqual(ranged.headers["Content-Range"], "bytes 2-4/10")
        XCTAssertEqual(ranged.body, Data("CDE".utf8))
        let prefix = try await client.send(.init(url: url("/large"), maximumResponseBytes: 1024,
            responsePrefixBytes: 32, retryPolicy: .none))
        XCTAssertEqual(prefix.body.count, 32)
        do {
            _ = try await client.send(.init(url: url("/large"), maximumResponseBytes: 1024, retryPolicy: .none))
            XCTFail("Oversized body accepted")
        } catch { XCTAssertNotNil(error as? HTTPClientError) }
    }
    func testNativeToAndroidProxyRedirectKeepsPolicyAndStripsCredentials() async throws {
        let (client, port) = try integrationClient(proxy: true)
        let target = URL(string: "http://fixture.invalid:\(port)/cross")!
        let reply = try await client.send(.init(url: target, headers: ["Authorization": "Bearer fixture", "Cookie": "private=fixture"], retryPolicy: .none))
        XCTAssertEqual(reply.url.host, "cross.invalid")
        XCTAssertEqual(reply.diagnostics?.redirects.count, 1)
        let values = try JSONSerialization.jsonObject(with: reply.body) as! [String: String]
        XCTAssertNil(values["authorization"]); XCTAssertNil(values["cookie"]); XCTAssertNil(values["x-source"])
        XCTAssertFalse(values.keys.contains { $0.hasPrefix("x-okvideo-") })
    }

    private func relayContext() throws -> ConfigurationRequestContext {
        let configuration = try AppState.configurationContent(for: record())
        return .init(configurationID: UUID().uuidString, hosts: ["fixture.invalid=127.0.0.1"],
            networkPolicy: try .resolve(configuration, selection: .init()))
    }
    private func reply(_ code: Int = 200, error: String? = nil) -> HTTPResponse {
        var headers: HTTPHeaders = [
            "X-OKVideo-URL": Data("https://fixture.invalid/final".utf8).base64EncodedString(),
            "X-OKVideo-Redirects": Data("[]".utf8).base64EncodedString(), "Content-Type": "text/plain"]
        if let error { headers["X-OKVideo-Error"] = error }
        return .init(url: URL(string: "http://127.0.0.1:19978/v1/source-network/fixture")!, statusCode: code,
            headers: headers, body: Data("fixture".utf8))
    }
    func testNativeRequestUsesCapturedPolicyAndRestoresResponseIdentity() async throws {
        let relay = SourceNetworkRecordingHTTP(responses: [reply()]), context = try relayContext()
        let captured = SourceNetworkPrepareRecorder()
        let client = SourceNetworkHTTPClient(base: NetworkPolicyRejectHTTP(), context: .success(context), relay: relay) {
            await captured.record($0)
            return URL(string: "http://127.0.0.1:19978/v1/source-network/fixture")!
        }
        let target = URL(string: "https://fixture.invalid/script.js")!
        let request = HTTPRequest(url: target, method: .post, headers: ["Authorization": "fixture", "Range": "bytes=0-31"],
            body: Data("payload".utf8), maximumResponseBytes: 64, responsePrefixBytes: 32, redirectPolicy: .noDowngrade, retryPolicy: .none)
        let result = try await client.send(request)
        XCTAssertEqual(result.url.absoluteString, "https://fixture.invalid/final")
        XCTAssertEqual(result.diagnostics?.originalURL, target)
        XCTAssertNil(result.headers["X-OKVideo-URL"])
        let requests = await relay.requests
        let sent = try XCTUnwrap(requests.first)
        XCTAssertEqual(sent.method, .post); XCTAssertEqual(sent.body, request.body)
        XCTAssertEqual(sent.responsePrefixBytes, 32); XCTAssertEqual(sent.earlyResponseLimitBytes, 64)
        XCTAssertEqual(sent.redirectPolicy, .manual); XCTAssertEqual(sent.retryPolicy, .none)
        XCTAssertEqual(sent.headers["Authorization"], "fixture"); XCTAssertEqual(sent.headers["Range"], "bytes=0-31")
        let values = await captured.contexts
        XCTAssertEqual(values, [context])
    }
    func testEmptyPolicyAndLoopbackDoNotStartRuntimeOrApplyRemoteRules() async throws {
        let base = SourceNetworkRecordingHTTP(responses: [reply(), reply()])
        let client = SourceNetworkHTTPClient(base: base, context: .success(.init(configurationID: "fixture", hosts: [], networkPolicy: .system))) { _ in
            XCTFail("Direct requests must not start Android"); throw CancellationError()
        }
        _ = try await client.send(.init(url: URL(string: "https://fixture.invalid/api")!))
        let scoped = SourceNetworkHTTPClient(base: base, context: .success(try relayContext())) { _ in
            XCTFail("Runtime control must stay local"); throw CancellationError()
        }
        _ = try await scoped.send(.init(url: URL(string: "http://127.0.0.1:12345/control")!))
        let requests = await base.requests
        XCTAssertEqual(requests.count, 2); XCTAssertTrue(requests.allSatisfy { $0.headers["X-OKVideo-Options"] == nil })
    }
    func testInvalidNativePolicyFailsBeforeAnyDownloadOrRuntimeStart() async throws {
        let client = SourceNetworkHTTPClient(base: NetworkPolicyRejectHTTP(), context: .failure(AppError.configuration("Invalid selected DNS"))) { _ in
            XCTFail("Must not start runtime"); throw CancellationError()
        }
        do { _ = try await client.send(.init(url: URL(string: "https://fixture.invalid/api")!)); XCTFail("Missing policy error") }
        catch { XCTAssertTrue(error.localizedDescription.contains("Invalid selected DNS")) }
    }
    func testExpiredRelayCapabilityRenewsOnceBeforeUpstreamAction() async throws {
        let relay = SourceNetworkRecordingHTTP(responses: [reply(502, error: "session_expired"), reply()])
        let prepare = SourceNetworkPrepareRecorder()
        let client = SourceNetworkHTTPClient(base: NetworkPolicyRejectHTTP(), context: .success(try relayContext()), relay: relay) {
            await prepare.record($0); return URL(string: "http://127.0.0.1:19978/v1/source-network/" + UUID().uuidString)!
        }
        _ = try await client.send(.init(url: URL(string: "https://fixture.invalid/action")!, method: .post, retryPolicy: .none))
        let requests = await relay.requests, contexts = await prepare.contexts
        XCTAssertEqual(contexts.count, 2); XCTAssertEqual(requests.count, 2)
        XCTAssertNotEqual(requests[0].url, requests[1].url)
    }
    func testAmbiguousActionFailureIsNotRetried() async throws {
        let relay = SourceNetworkRecordingHTTP(responses: [reply(502, error: "transport")])
        let client = SourceNetworkHTTPClient(base: NetworkPolicyRejectHTTP(), context: .success(try relayContext()), relay: relay) { _ in
            URL(string: "http://127.0.0.1:19978/v1/source-network/fixture")!
        }
        do { _ = try await client.send(.init(url: URL(string: "https://fixture.invalid/action")!, method: .post)); XCTFail("Missing error") }
        catch { XCTAssertEqual(error as? HTTPClientError, .transport("源网络请求失败")) }
        let count = await relay.requests.count
        XCTAssertEqual(count, 1)
    }
    func testIdempotentRetryIsBoundedAndKeepsSameContext() async throws {
        let relay = SourceNetworkRecordingHTTP(responses: [reply(503), reply(503), reply()]), prepare = SourceNetworkPrepareRecorder()
        let client = SourceNetworkHTTPClient(base: NetworkPolicyRejectHTTP(), context: .success(try relayContext()), relay: relay) {
            await prepare.record($0); return URL(string: "http://127.0.0.1:19978/v1/source-network/fixture")!
        }
        _ = try await client.send(.init(url: URL(string: "https://fixture.invalid/api")!, retryPolicy: .init(maximumRetries: 2, initialDelay: 0)))
        let requests = await relay.requests, contexts = await prepare.contexts
        XCTAssertEqual(requests.count, 3); XCTAssertEqual(contexts.count, 1)
    }
    func testTotalTimeoutIncludesSharedRuntimePreparation() async throws {
        let client = SourceNetworkHTTPClient(base: NetworkPolicyRejectHTTP(), context: .success(try relayContext()), relay: NetworkPolicyRejectHTTP()) { _ in
            try await Task.sleep(nanoseconds: 1_000_000_000)
            return URL(string: "http://127.0.0.1:19978/v1/source-network/fixture")!
        }
        let started = Date()
        do { _ = try await client.send(.init(url: URL(string: "https://fixture.invalid/api")!, totalTimeout: 0.03, retryPolicy: .none)); XCTFail("Missing timeout") }
        catch { XCTAssertEqual(error as? HTTPClientError, .timeout) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
    }
    func testCancelledWaiterDoesNotCancelAnotherRequestUsingSamePreparation() async throws {
        let relay = SourceNetworkRecordingHTTP(responses: [reply()]), prepare = SourceNetworkPrepareRecorder()
        let client = SourceNetworkHTTPClient(base: NetworkPolicyRejectHTTP(), context: .success(try relayContext()), relay: relay) {
            await prepare.record($0); try await Task.sleep(nanoseconds: 150_000_000)
            return URL(string: "http://127.0.0.1:19978/v1/source-network/fixture")!
        }
        let request = HTTPRequest(url: URL(string: "https://fixture.invalid/api")!, retryPolicy: .none)
        let first = Task { try await client.send(request) }, second = Task { try await client.send(request) }
        try await Task.sleep(nanoseconds: 20_000_000)
        first.cancel()
        do { _ = try await first.value; XCTFail("Cancelled waiter completed") } catch { }
        _ = try await second.value
        let contexts = await prepare.contexts, requests = await relay.requests
        XCTAssertEqual(contexts.count, 1); XCTAssertEqual(requests.count, 1)
    }

}

private struct NetworkPolicyRejectHTTP: HTTPClient {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        XCTFail("Invalid policy must fail before script download"); throw URLError(.unsupportedURL)
    }
}

private actor SourceNetworkRecordingHTTP: HTTPClient {
    private var responses: [HTTPResponse]
    private(set) var requests: [HTTPRequest] = []
    init(responses: [HTTPResponse]) { self.responses = responses }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        guard !responses.isEmpty else { XCTFail("Unexpected extra request"); throw HTTPClientError.invalidResponse }
        return responses.removeFirst()
    }
}
private actor SourceNetworkPrepareRecorder {
    private(set) var contexts: [ConfigurationRequestContext] = []
    func record(_ context: ConfigurationRequestContext) { contexts.append(context) }
}
