import Foundation

public struct ConfigurationResourceCheck: Equatable, Sendable, Identifiable {
    public enum Outcome: String, Sendable { case reachable, missing, denied, unexpectedContent, unavailable }
    public let id: String
    public let fields: [String]
    public let outcome: Outcome
    public let message: String
}

/// An advisory check of declared script/rule files, never an import gate or a
/// crawler execution. Shared resources are checked once; sources stay intact.
public struct ConfigurationResourcePreflight {
    public struct Resource: Equatable, Sendable {
        public let url: URL
        public var fields: [String]
    }
    private let httpClient: HTTPClient
    public init(httpClient: HTTPClient) { self.httpClient = httpClient }

    public static func resources(in configuration: FongMiConfiguration, baseURL: URL?) -> [Resource] {
        var result: [Resource] = []
        var indices: [URL: Int] = [:]
        func add(_ value: String?, field: String) {
            guard let value, !value.hasPrefix("csp_"),
                  let url = URL(string: value, relativeTo: baseURL)?.absoluteURL,
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  ["js", "py", "json"].contains(url.pathExtension.lowercased()) else { return }
            if let index = indices[url] {
                result[index].fields.append(field)
            } else {
                indices[url] = result.count
                result.append(.init(url: url, fields: [field]))
            }
        }
        for (index, site) in configuration.sites.enumerated() {
            add(site.api, field: "sites[\(index)].api")
            if case .string(let ext)? = site.ext { add(ext, field: "sites[\(index)].ext") }
        }
        return result
    }

    public func check(_ resources: [Resource]) async throws -> [ConfigurationResourceCheck] {
        // The caller discloses omitted entries. Limit both network fanout and
        // work per source; cancellation propagates when its view goes away.
        let selected = Array(resources.prefix(32))
        return try await withThrowingTaskGroup(of: (Int, ConfigurationResourceCheck).self) { group in
            var next = 0, results: [(Int, ConfigurationResourceCheck)] = []
            func enqueue(_ index: Int) {
                group.addTask { (index, try await probe(selected[index])) }
            }
            while next < min(4, selected.count) { enqueue(next); next += 1 }
            while let result = try await group.next() {
                try Task.checkCancellation()
                results.append(result)
                if next < selected.count { enqueue(next); next += 1 }
            }
            return results.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
    }

    private func probe(_ resource: Resource) async throws -> ConfigurationResourceCheck {
        try Task.checkCancellation()
        let outcome: ConfigurationResourceCheck.Outcome
        let message: String
        do {
            // GET a bounded prefix: HEAD alone is not sufficient evidence for
            // script hosts, and ignored Range must not download large files.
            let response = try await httpClient.send(HTTPRequest(url: resource.url,
                headers: ["Range": "bytes=0-1023"], timeout: 4, totalTimeout: 4,
                maximumResponseBytes: 1_024, responsePrefixBytes: 1_024,
                maximumRedirects: 4, retryPolicy: .none, allowsNonSuccessfulStatus: true))
            try Task.checkCancellation()
            switch response.statusCode {
            case 404, 410: outcome = .missing; message = "HTTP \(response.statusCode)：资源不存在，请源作者修正地址。"
            case 401, 403: outcome = .denied; message = "HTTP \(response.statusCode)：拒绝访问，需检查源站授权。"
            case 200...299:
                let prefix = String(decoding: response.body.prefix(256), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if response.body.isEmpty || prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html") {
                    outcome = .unexpectedContent; message = "返回空内容或网页，未确认是可执行脚本或规则。"
                } else {
                    outcome = .reachable; message = "HTTP \(response.statusCode)：资源可访问，尚未验证执行或播放。"
                }
            default: outcome = .unavailable; message = "HTTP \(response.statusCode)：暂未完成资源验证。"
            }
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? HTTPClientError) == .cancelled { throw CancellationError() }
            outcome = .unavailable; message = ProviderFailureDiagnostic(error).message()
        }
        return .init(id: resource.url.absoluteString, fields: resource.fields, outcome: outcome,
                     message: message)
    }
}
