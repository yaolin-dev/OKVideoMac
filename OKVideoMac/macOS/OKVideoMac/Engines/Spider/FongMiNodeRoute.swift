import Foundation
import OKVideoCore

/// NodeRoute/NodeConfigMapper from the pinned FongMi protocol. A `node:`
/// reference is a route on the selected runtime, never a network authority.
enum FongMiNodeRoute {
    static func catalogAPI(_ reference: String, key: String, type: Int) -> String {
        if reference.isEmpty {
            let name = key.hasPrefix("nodejs_") ? String(key.dropFirst(7)) : key
            return name.isEmpty ? "" : "node:/spider/\(name)/\(type)"
        }
        if reference.hasPrefix("node:") { return reference }
        if let parts = URLComponents(string: reference),
           ["http", "https"].contains(parts.scheme?.lowercased() ?? "") {
            return (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath)
                + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        }
        return reference.hasPrefix("/") ? reference : "/" + reference
    }

    static func url(api: String, endpoint: String = "", baseURL: URL) throws -> URL {
        guard var base = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              base.scheme == "http", base.user == nil, base.password == nil,
              ["127.0.0.1", "localhost", "::1", "[::1]"].contains(base.host?.lowercased() ?? ""),
              !api.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
            throw AppError.spider("Node 路由需要当前运行时的本地端点")
        }
        var value = api.hasPrefix("node:") ? String(api.dropFirst(5)) : api
        if let absolute = URLComponents(string: value), absolute.scheme != nil {
            guard absolute.scheme == base.scheme, absolute.host == base.host,
                  absolute.port == base.port, absolute.user == nil, absolute.password == nil else {
                throw AppError.spider("Node 路由不属于当前运行时")
            }
            value = absolute.percentEncodedPath + (absolute.percentEncodedQuery.map { "?" + $0 } ?? "")
        }
        if !value.hasPrefix("/") { value = "/" + value }
        guard let route = URLComponents(string: "http://route.invalid" + value) else {
            throw AppError.spider("Node 路由格式无效")
        }
        var path = route.percentEncodedPath
        while path.hasSuffix("/") && path.count > 1 { path.removeLast() }
        let child = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !child.contains("?"), !child.contains("#"), !child.contains("/") else {
            throw AppError.spider("Node 子接口格式无效")
        }
        if !child.isEmpty { path = (path == "/" ? "" : path) + "/" + child }
        base.percentEncodedPath = path
        base.percentEncodedQuery = route.percentEncodedQuery
        base.fragment = nil
        guard let result = base.url else { throw AppError.spider("Node 路由格式无效") }
        return result
    }

    static func extensionString(_ value: JSONValue?) throws -> String {
        guard let value, value != .null else { return "" }
        if case .string(let text) = value { return text }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
