import Foundation
import OKVideoCore

struct InspectedJavaScriptHost: SpiderHost {
    let base: SpiderHost
    let sources: [String: String]
    func log(siteKey: String, message: String) { base.log(siteKey: siteKey, message: message) }
    func request(_ request: SpiderNetworkRequest) async throws -> SpiderNetworkResponse {
        try await base.request(request)
    }
}

/// Select exactly one runtime before any provider code executes. A failed
/// invocation never falls through to a different engine.
final class JavaScriptSpiderSiteProvider: SiteProvider {
    struct AndroidContext {
        let configurationID: UUID
        let hosts: [String]
        let functionJar: String?
        let bridge: AndroidDexBridgeClient
        var networkPolicy: Result<ConfigurationNetworkPolicy, Error> = .success(.system)
    }

    private final class Selection: @unchecked Sendable {
        private let lock = NSLock()
        private var selected: SiteProvider?
        var value: SiteProvider? { lock.lock(); defer { lock.unlock() }; return selected }
        func set(_ provider: SiteProvider) { lock.lock(); selected = provider; lock.unlock() }
    }
    private struct Prepared: @unchecked Sendable { let provider: SiteProvider }
    private static let bundledInspector = Result { try JavaScriptSyntaxInspector() }
    let site: SiteConfiguration
    let capability: SiteCapability = .javaScriptSpider
    private let selection = Selection()
    private let startup = SharedNodeRuntimeStartup<Prepared>()
    private let startupID = UUID()
    private let prepare: @Sendable () async throws -> Prepared

    var androidBridgeProvider: AndroidDexSpiderSiteProvider? { selection.value as? AndroidDexSpiderSiteProvider }

    init(site: SiteConfiguration, scriptURL: URL, baseURL: URL?, httpClient: HTTPClient,
         runtimeFactory: SpiderRuntimeFactory, vipFlags: [String] = [], runtimeIdentity: String? = nil,
         android: AndroidContext? = nil, inspector: JavaScriptSyntaxInspector? = nil) throws {
        guard site.type == 3, ["http", "https"].contains(scriptURL.scheme?.lowercased() ?? "") else {
            throw AppError.spider("JavaScript Spider 需要 type 3 和 HTTP/HTTPS 脚本地址")
        }
        self.site = site
        let selected = selection
        prepare = {
            try Task.checkCancellation()
            let parser = try inspector ?? Self.bundledInspector.get()
            var response: HTTPResponse?
            var failure: Error?
            for candidate in SpiderSourceURLCandidates.values(for: scriptURL) {
                try Task.checkCancellation()
                do {
                    response = try await httpClient.send(.init(url: candidate, timeout: 20,
                        maximumResponseBytes: 5 * 1_024 * 1_024, retryPolicy: .init(maximumRetries: 2)))
                    break
                } catch is CancellationError { throw CancellationError() }
                catch { failure = error }
            }
            guard let response else { throw failure ?? AppError.spider("无法下载 JavaScript Spider") }
            let plan = try await JavaScriptSpiderPlanner(inspector: parser, httpClient: httpClient)
                .prepare(source: response.text(), sourceURL: response.url,
                    runtimeHint: site.extra["okScriptRuntime"]?.stringValue)
            try Task.checkCancellation()
            let provider: SiteProvider
            switch plan.runtime {
            case .legacy:
                provider = try LegacyJavaScriptSpiderSiteProvider(site: site, scriptURL: response.url,
                    baseURL: baseURL, httpClient: httpClient, runtimeFactory: runtimeFactory,
                    vipFlags: vipFlags, runtimeIdentity: runtimeIdentity, inspectedPlan: plan)
            case .fongmi:
                guard let android else { throw AppError.spider("新版 FongMi JS 源需要配置身份及 Android 兼容运行环境") }
                provider = try AndroidDexSpiderSiteProvider(site: site,
                    configurationID: android.configurationID, configurationHosts: android.hosts,
                    jarReference: android.functionJar ?? "", baseURL: baseURL, bridge: android.bridge,
                    vipFlags: vipFlags, javaScriptDescriptor: plan.descriptor, networkPolicy: android.networkPolicy)
            }
            selected.set(provider)
            return Prepared(provider: provider)
        }
    }

    deinit { let startup = startup; Task { await startup.cancel() } }

    func prepareRuntime() async throws {
        _ = try await resolved()
    }

    private func resolved() async throws -> SiteProvider {
        let result = try await startup.run(sessionID: startupID, prepare)
        try Task.checkCancellation()
        return result.provider
    }

    func videoDecision(_ url: URL) async -> Bool? {
        do {
            let provider = try await resolved()
            if let android = provider as? AndroidDexSpiderSiteProvider { return await android.videoDecision(url) }
            return await (provider as? LegacyJavaScriptSpiderSiteProvider)?.videoDecision(url)
        } catch { return false }
    }
    func liveDanmaku(_ url: URL) async throws -> LiveDanmakuSubscription { try await resolved().liveDanmaku(url) }
    func liveContent(url: String) async throws -> JSONValue { try await resolved().liveContent(url: url) }
    func home() async throws -> SiteHome { try await resolved().home() }
    func category(id: String, page: Int, filters: [String: String]) async throws -> VideoPage {
        try await resolved().category(id: id, page: page, filters: filters)
    }
    func actionCategory(id: String, page: Int, filters: [String: String]) async throws -> VideoPage {
        try await resolved().actionCategory(id: id, page: page, filters: filters)
    }
    func select(id: String) async throws -> SiteSelectionResult { try await resolved().select(id: id) }
    func select(summary: VideoSummary) async throws -> SiteSelectionResult { try await resolved().select(summary: summary) }
    func select(action item: SiteActionItem) async throws -> SiteSelectionResult { try await resolved().select(action: item) }
    func detail(id: String) async throws -> VideoDetail { try await resolved().detail(id: id) }
    func search(keyword: String, page: Int, quick: Bool) async throws -> VideoPage {
        guard site.searchable != 0, !quick || site.quickSearch == 1 else {
            return VideoPage(items: [], pagination: Pagination(page: page, pageCount: 0))
        }
        return try await resolved().search(keyword: keyword, page: page, quick: quick)
    }
    func supportsContent(_ value: String) async throws -> Bool { try await resolved().supportsContent(value) }
    func player(flag: String, episodeURL: String) async throws -> SitePlaybackResult {
        try await resolved().player(flag: flag, episodeURL: episodeURL)
    }
    func refreshPlayback(_ request: PlaybackRefreshRequest) async throws -> RefreshedSitePlayback {
        try await resolved().refreshPlayback(request)
    }
    func action(_ action: String) async throws -> JSONValue { try await resolved().action(action) }
}

extension SiteProvider {
    var androidBridgeProvider: AndroidDexSpiderSiteProvider? {
        if let android = self as? AndroidDexSpiderSiteProvider { return android }
        return (self as? JavaScriptSpiderSiteProvider)?.androidBridgeProvider
            ?? (self as? PythonSpiderSiteProvider)?.androidBridgeProvider
    }
    // Keep the existing capability-based Java contract, including adapters
    // which implement it without being this concrete provider class.
    var usesAndroidBridge: Bool { capability == .javaDexSpider || capability == .pythonSpider || androidBridgeProvider != nil }
    func prepareScriptRuntime() async throws {
        if let provider = self as? JavaScriptSpiderSiteProvider { try await provider.prepareRuntime() }
        if let provider = self as? PythonSpiderSiteProvider { try await provider.prepareRuntime() }
    }
}
