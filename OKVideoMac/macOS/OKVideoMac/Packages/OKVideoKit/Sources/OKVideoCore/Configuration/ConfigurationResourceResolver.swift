import Foundation

/// Resolve source-owned references against the final configuration URL, without
/// rewriting arbitrary script text, parser selectors, headers or regular expressions.
public enum ConfigurationResourceResolver {
    public static func reference(_ value: String, baseURL: URL?) -> String {
        guard let baseURL else { return value }
        let parts = value.components(separatedBy: ";md5;")
        guard let first = parts.first,
              let url = URL(string: first, relativeTo: baseURL)?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return value }
        return ([url.absoluteString] + parts.dropFirst()).joined(separator: ";md5;")
    }

    public static func site(_ input: SiteConfiguration, baseURL: URL?) -> SiteConfiguration {
        var site = input
        if !site.api.hasPrefix("csp_") { site.api = reference(site.api, baseURL: baseURL) }
        site.jar = site.jar.map { reference($0, baseURL: baseURL) }
        site.ext = site.ext.map { extensionValue($0, baseURL: baseURL) }
        if let playURL = site.playURL, !playURL.hasPrefix("parse:"), !playURL.hasPrefix("json:") {
            site.playURL = reference(playURL, baseURL: baseURL)
        }
        return site
    }

    public static func parser(_ input: ParseConfiguration, baseURL: URL?) -> ParseConfiguration {
        var parser = input
        if [0, 1].contains(parser.type) { parser.url = reference(parser.url, baseURL: baseURL) }
        return parser
    }

    public static func extensionValue(_ value: JSONValue, baseURL: URL?) -> JSONValue {
        switch value {
        case .string(let text):
            if text.hasPrefix("./") || text.hasPrefix("../") || text.hasPrefix("/") {
                return .string(reference(text, baseURL: baseURL))
            }
            // Some sources encode the ext object as JSON inside a string.
            if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{"),
               let data = text.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(JSONValue.self, from: data),
               case .object = decoded,
               let encoded = try? JSONEncoder().encode(extensionValue(decoded, baseURL: baseURL)),
               let result = String(data: encoded, encoding: .utf8) { return .string(result) }
            return value
        case .object(let object):
            let resourceKeys: Set<String> = ["ext", "url", "api", "json", "script", "jar", "file", "path"]
            return .object(object.reduce(into: [:]) { result, entry in
                if resourceKeys.contains(entry.key.lowercased()) || entry.value.objectValue != nil {
                    result[entry.key] = extensionValue(entry.value, baseURL: baseURL)
                } else { result[entry.key] = entry.value }
            })
        case .array(let values):
            return .array(values.map { extensionValue($0, baseURL: baseURL) })
        default: return value
        }
    }
}
