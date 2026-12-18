import Foundation
import OKVideoCore

struct FongMiPythonDescriptor: Codable, Equatable, Sendable {
    let schema: Int
    let rootURL: String
    let sha256: String

    var identity: String {
        FongMiJavaScriptDescriptor.digest(Data((rootURL + "\u{0}" + sha256).utf8))
    }

    static func inspect(_ response: HTTPResponse) throws -> Self {
        guard ["http", "https"].contains(response.url.scheme?.lowercased() ?? ""),
              (200..<300).contains(response.statusCode), !response.body.isEmpty,
              response.body.count <= 5 * 1_024 * 1_024 else {
            throw AppError.spider("Python 脚本响应无效或超过 5 MiB 限制")
        }
        // Preserve Python's encoding declarations; hash bytes, not decoded text.
        return .init(schema: 1, rootURL: response.url.absoluteString,
            sha256: FongMiJavaScriptDescriptor.digest(response.body))
    }
}

/// HTTP preflight never executes Python on macOS. The Android owner verifies
/// the same root bytes before loading Python and its lazily imported modules.
final class PythonSpiderSiteProvider: SiteProvider {
    let site: SiteConfiguration
    let capability: SiteCapability = .pythonSpider
    private final class Selection: @unchecked Sendable {
        private let lock = NSLock()
        private var selected: AndroidDexSpiderSiteProvider?
        var value: AndroidDexSpiderSiteProvider? { lock.lock(); defer { lock.unlock() }; return selected }
        func set(_ value: AndroidDexSpiderSiteProvider) { lock.lock(); selected = value; lock.unlock() }
    }
    private struct Prepared: @unchecked Sendable { let provider: AndroidDexSpiderSiteProvider }
    private let selection = Selection()
    private let startup = SharedNodeRuntimeStartup<Prepared>()
    private let startupID = UUID()
    private let prepare: @Sendable () async throws -> Prepared
    var androidBridgeProvider: AndroidDexSpiderSiteProvider? { selection.value }

    static func sourceURL(site: SiteConfiguration, baseURL: URL?) -> URL? {
        guard site.type == 3,
              let url = URL(string: site.api, relativeTo: baseURL)?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.path.lowercased().hasSuffix(".py") else { return nil }
        return url
    }

    init(site: SiteConfiguration, configurationID: UUID, hosts: [String], baseURL: URL?,
         httpClient: HTTPClient, bridge: AndroidDexBridgeClient, vipFlags: [String] = [],
         networkPolicy: Result<ConfigurationNetworkPolicy, Error> = .success(.system)) throws {
        guard let url = Self.sourceURL(site: site, baseURL: baseURL) else {
            throw AppError.spider("Python Spider 需要 type 3 和 HTTP/HTTPS 的 .py 地址")
        }
        self.site = site
        let selection = selection
        prepare = {
            try Task.checkCancellation()
            _ = try networkPolicy.get()
            let response = try await httpClient.send(.init(url: url, timeout: 20,
                maximumResponseBytes: 5 * 1_024 * 1_024, retryPolicy: .init(maximumRetries: 2)))
            let descriptor = try FongMiPythonDescriptor.inspect(response)
            try Task.checkCancellation()
            let provider = try AndroidDexSpiderSiteProvider(site: site, configurationID: configurationID,
                configurationHosts: hosts, jarReference: "", baseURL: baseURL, bridge: bridge,
                vipFlags: vipFlags, pythonDescriptor: descriptor, networkPolicy: networkPolicy)
            selection.set(provider)
            return Prepared(provider: provider)
        }
    }

    deinit { let startup = startup; Task { await startup.cancel() } }
    func prepareRuntime() async throws { _ = try await resolved() }
    private func resolved() async throws -> AndroidDexSpiderSiteProvider {
        let value = try await startup.run(sessionID: startupID, prepare)
        try Task.checkCancellation()
        return value.provider
    }
    func videoDecision(_ url: URL) async -> Bool? {
        do {
            let provider = try await resolved()
            return await provider.videoDecision(url)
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
