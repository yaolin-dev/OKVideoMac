import Foundation

public struct ConfigurationSniffingPolicy: Equatable, Sendable {
    public var rules: [NetworkRuleConfiguration]
    public var ads: [String]
    public init(rules: [NetworkRuleConfiguration] = [], ads: [String] = []) { self.rules = rules; self.ads = ads }

    public func rule(for url: URL) -> NetworkRuleConfiguration? {
        let nested = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "url" }?.value
        let hosts = [url.host, nested.flatMap { URL(string: $0)?.host }].compactMap { $0 }.joined(separator: ",")
        return rules.first { rule in rule.hosts.contains { Self.matches(hosts, $0) } }
    }
    public func isAd(_ url: URL) -> Bool { ads.contains { Self.matches(url.host ?? "", $0) } }
    public func excludes(_ url: URL) -> Bool {
        isAd(url) || (rule(for: url)?.exclude.contains { Self.matches(url.absoluteString, $0) } ?? false)
    }
    public func recognizesMedia(_ url: URL) -> Bool {
        guard !excludes(url) else { return false }
        return rule(for: url)?.regex.contains { Self.matches(url.absoluteString, $0) } ?? false
    }
    public func scripts(for url: URL) -> [String] {
        guard let rule = rule(for: url) else { return [] }
        let clicks = rule.extra["click"]?.stringArrayValue ?? []
        return rule.script + clicks.map { selector in
            let encoded = (try? JSONEncoder().encode(selector)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
            return "document.querySelector(\(encoded))?.click();"
        }
    }
    private static func matches(_ value: String, _ expression: String) -> Bool {
        guard !expression.isEmpty, expression.utf8.count <= 4096 else { return false }
        return value.contains(expression) || value.range(of: expression, options: .regularExpression) != nil
    }
}
