import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A local choice, independent of the publisher's original configuration bytes.
public struct ConfigurationNetworkSelection: Codable, Equatable, Sendable {
    public var dohURL: String?
    public var useConfiguredProxies: Bool
    public init(dohURL: String? = nil, useConfiguredProxies: Bool = false) {
        self.dohURL = dohURL; self.useConfiguredProxies = useConfiguredProxies
    }
    private enum CodingKeys: String, CodingKey { case dohURL, useConfiguredProxies }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        dohURL = try values.decodeIfPresent(String.self, forKey: .dohURL)
        useConfiguredProxies = try values.decodeIfPresent(Bool.self, forKey: .useConfiguredProxies) ?? false
    }
}

/// Immutable request context. A running operation retains its own policy even
/// when the user selects another configuration or edits its network choice.
public struct ConfigurationNetworkPolicy: Codable, Equatable, Sendable {
    public let doh: DohConfiguration?
    public let proxy: [ProxyConfiguration]
    public let headers: [HeaderRuleConfiguration]
    public static let system = ConfigurationNetworkPolicy(doh: nil, proxy: [], headers: [])
    public var isEmpty: Bool { doh == nil && proxy.isEmpty && headers.isEmpty }

    private init(doh: DohConfiguration?, proxy: [ProxyConfiguration], headers: [HeaderRuleConfiguration]) {
        self.doh = doh; self.proxy = proxy; self.headers = headers
    }

    public static func resolve(_ configuration: FongMiConfiguration,
                               selection: ConfigurationNetworkSelection,
                               baseURL: URL? = nil) throws -> Self {
        var selected: DohConfiguration?
        if let chosen = selection.dohURL {
            guard let item = configuration.doh.first(where: { $0.url == chosen }) else {
                throw AppError.configuration("所选 DNS 已不在当前配置中，请重新选择网络选项")
            }
            guard let url = try? ResourceResolver.resolve(item.url, relativeTo: baseURL),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil, url.user == nil, url.password == nil, url.fragment == nil,
                  item.ips.count <= 64 else { throw invalid("DNS 地址") }
            let ips = item.ips.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard ips.allSatisfy(isIPAddress) else { throw invalid("DNS 引导 IP") }
            selected = .init(name: "", url: url.absoluteString, ips: ips)
        }
        let configured = selection.useConfiguredProxies ? configuration.proxy : []
        if selection.useConfiguredProxies && configured.isEmpty {
            throw AppError.configuration("此源已没有可用的代理规则，请重新选择网络选项")
        }
        guard configured.count <= 64, configuration.headers.count <= 256 else { throw invalid("网络规则数量") }
        var proxies: [ProxyConfiguration] = []
        for item in configured {
            guard !item.urls.isEmpty, item.urls.count <= 32,
                  !item.hosts.isEmpty, item.hosts.count <= 128,
                  item.hosts.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 1024 }) else { throw invalid("代理规则") }
            for value in item.urls {
                guard value.utf8.count <= 8192, let url = URLComponents(string: value),
                      let scheme = url.scheme?.lowercased(), scheme.hasPrefix("http") || scheme.hasPrefix("socks"),
                      let host = url.host, !host.isEmpty, let port = url.port, (1...65535).contains(port),
                      url.query == nil, url.fragment == nil else { throw invalid("代理地址") }
            }
            proxies.append(.init(name: "", urls: item.urls, hosts: item.hosts))
        }
        var rules: [HeaderRuleConfiguration] = []
        for item in configuration.headers {
            // Match the native host's established empty-rule behavior.
            guard !item.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let values = item.headerDictionary
            guard item.host.utf8.count <= 1024, values.count <= 128,
                  values.allSatisfy({ !$0.key.isEmpty && $0.key.utf8.count <= 256
                      && $0.value.utf8.count <= 16_384
                      && !$0.key.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" })
                      && !$0.value.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\0" }) }) else {
                throw invalid("请求头规则")
            }
            rules.append(.init(host: item.host, header: .object(values.mapValues(JSONValue.string))))
        }
        let result = Self(doh: selected, proxy: proxies, headers: rules)
        guard try JSONEncoder().encode(result).count <= 256 * 1024 else { throw invalid("网络策略大小") }
        return result
    }

    private static func invalid(_ field: String) -> AppError {
        .configuration("配置中的\(field)无效或超过限制；未改用其他网络策略")
    }
    private static func isIPAddress(_ value: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        return value.withCString { inet_pton(AF_INET, $0, &v4) == 1 || inet_pton(AF_INET6, $0, &v6) == 1 }
    }
}

/// A value captured before asynchronous work; never persisted in playback history.
public struct ConfigurationRequestContext: Codable, Equatable, Sendable {
    public let configurationID: String
    public let hosts: [String]
    public let networkPolicy: ConfigurationNetworkPolicy
    public init(configurationID: String, hosts: [String], networkPolicy: ConfigurationNetworkPolicy) {
        self.configurationID = configurationID
        self.hosts = hosts
        self.networkPolicy = networkPolicy
    }
    public var requiresRelay: Bool { !hosts.isEmpty || !networkPolicy.isEmpty }
}
