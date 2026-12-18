import Foundation
import OKVideoCore
import OKVideoPersistence

/// The API selects a provider. A live URL is an opaque argument to that
/// provider, never a fallback HTTP address when provider startup fails.
enum ProviderLiveSourcePolicy {
    static func hasProvider(_ live: LiveConfiguration) -> Bool {
        live.api?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    static func canResolve(_ live: LiveConfiguration, baseURL: URL?) -> Bool {
        let api = live.api?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if api.hasPrefix("csp_") || api.hasPrefix("node:") { return true }
        guard let url = URL(string: api, relativeTo: baseURL)?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        return ["js", "mjs", "cjs", "py"].contains(url.pathExtension.lowercased())
    }

    static func reference(_ source: StoredLiveSource) -> ProviderLiveReference? {
        try? LiveSourceDocument.provider(in: source.rawData)
    }

    static func canRefresh(_ source: StoredLiveSource) -> Bool {
        source.sourceKind == .remote || reference(source) != nil
    }

    static func validate(_ reference: ProviderLiveReference, record: StoredConfiguration) throws {
        try reference.validate()
        guard reference.configurationID == record.id,
              reference.configurationRevision == CategoryConfigurationRevision.make(record: record),
              try AppState.configurationContent(for: record).lives.contains(reference.live) else {
            throw AppError.live("所属配置已改变，请重新同步其中的动态直播源；原频道列表已保留")
        }
    }

    static func site(_ live: LiveConfiguration, baseURL: URL?) throws -> SiteConfiguration {
        guard !live.name.isEmpty, canResolve(live, baseURL: baseURL) else {
            throw AppError.live("动态直播接口类型暂不支持或缺少名称")
        }
        return ConfigurationResourceResolver.site(.init(key: live.name, name: live.name, type: 3,
            api: live.api!.trimmingCharacters(in: .whitespacesAndNewlines), ext: live.ext,
            jar: live.jar.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 },
            timeout: live.timeout, header: EmbeddedLiveSourcePolicy.defaultHeaders(for: live), extra: live.extra), baseURL: baseURL)
    }
}

@MainActor
enum ProviderLiveSourceLoader {
    static func load(record: StoredConfiguration, live: LiveConfiguration,
                     environment: AppEnvironment,
                     networkPolicy: Result<ConfigurationNetworkPolicy, Error> = .success(.system)) async throws -> LoadedLiveSource {
        let configuration = try AppState.configurationContent(for: record)
        let site = try ProviderLiveSourcePolicy.site(live, baseURL: record.baseURL)
        let context = ConfigurationRequestContext(configurationID: record.id.uuidString.lowercased(),
            hosts: configuration.hosts, networkPolicy: try networkPolicy.get())
        let bridge = environment.androidDexBridge
        let http = SourceNetworkHTTPClient(base: environment.httpClient, context: .success(context),
            prepare: { try await bridge.sourceNetworkEndpoint(for: $0) })
        var baseURL = record.baseURL
        let provider: SiteProvider
        if SiteProviderRoutingPolicy.hasExclusiveNodeRuntimeOwnership(site) {
            guard record.sourceKind == .remote, let source = record.sourceValue.flatMap(URL.init(string:)),
                  NodeBundleRuntimeService.supports(source) else {
                throw AppError.live("Node 动态直播需要所属 Node 配置的运行环境")
            }
            let runtime = environment.nodeBundleRuntime
            let endpoint = try await runtime.ensureReady(from: source, configurationID: record.id, networkContext: context)
            baseURL = endpoint
            provider = try NodeHTTPSpiderSiteProvider(site: site, baseURL: endpoint, httpClient: http,
                ensureRuntimeReady: { try await runtime.ensureReady(from: source, configurationID: record.id, networkContext: context) },
                configurationIdentity: record.id.uuidString,
                configurationSemanticRevision: NodeConfigurationSemanticRevision.make(record: record),
                vipFlags: configuration.flags)
        } else if PythonSpiderSiteProvider.sourceURL(site: site, baseURL: baseURL) != nil {
            provider = try PythonSpiderSiteProvider(site: site, configurationID: record.id,
                hosts: configuration.hosts, baseURL: baseURL, httpClient: http,
                bridge: environment.androidDexBridge, vipFlags: configuration.flags, networkPolicy: networkPolicy)
        } else if let script = SiteProviderRoutingPolicy.localJavaScriptURL(site: site,
                    configurationSpider: nil, baseURL: baseURL) {
            guard let factory = environment.spiderRuntimeFactory else {
                throw AppError.live("JavaScript 运行环境不可用")
            }
            var functions = site; functions.api = "csp_JSFunction"
            provider = try JavaScriptSpiderSiteProvider(site: site, scriptURL: script,
                baseURL: baseURL, httpClient: http, runtimeFactory: factory, vipFlags: configuration.flags,
                runtimeIdentity: "\(record.id.uuidString):\(site.key)",
                android: .init(configurationID: record.id, hosts: configuration.hosts,
                    functionJar: SiteProviderRoutingPolicy.javaDexJarReference(site: functions,
                        configurationSpider: configuration.spider, baseURL: baseURL), bridge: environment.androidDexBridge, networkPolicy: networkPolicy))
        } else if let jar = SiteProviderRoutingPolicy.javaDexJarReference(site: site,
                    configurationSpider: configuration.spider, baseURL: baseURL) {
            provider = try AndroidDexSpiderSiteProvider(site: site, configurationID: record.id,
                configurationHosts: configuration.hosts, jarReference: jar, baseURL: baseURL,
                bridge: environment.androidDexBridge, vipFlags: configuration.flags, networkPolicy: networkPolicy)
        } else {
            throw AppError.live("动态直播缺少可用的脚本或 JAR，请检查 api、ext 和 jar 配置")
        }
        try Task.checkCancellation()
        let value: JSONValue
        if let node = provider as? NodeHTTPSpiderSiteProvider {
            let response = try await node.liveContentResponse(url: live.url ?? "")
            value = response.value; baseURL = response.baseURL
        } else {
            value = try await provider.liveContent(url: live.url ?? "")
        }
        try Task.checkCancellation()
        var content = try ProviderLiveContent(value: value, configuration: live, baseURL: baseURL)
        if let android = provider.androidBridgeProvider {
            let overrides = try await android.liveMediaOverrides(content.playlist)
            if !overrides.isEmpty {
                content = try ProviderLiveContent(value: value, configuration: live, baseURL: baseURL, mediaURLs: overrides)
            }
        }
        try Task.checkCancellation()
        return LoadedLiveSource(source: .pasted(text: "", baseURL: baseURL), baseURL: baseURL,
            rawData: content.rawData, playlist: content.playlist, loadedAt: Date())
    }
}
