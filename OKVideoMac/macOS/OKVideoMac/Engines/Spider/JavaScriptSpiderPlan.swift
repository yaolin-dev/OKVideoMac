import CryptoKit
import Foundation
import OKVideoCore

/// Immutable source identities accompany every Android request. The bridge
/// verifies these bytes before initialization, so inspection and execution
/// cannot silently use different provider revisions.
struct FongMiJavaScriptDescriptor: Codable, Equatable, Sendable {
    struct Module: Codable, Equatable, Sendable {
        let url: String
        let sha256: String
    }
    let schema: Int
    let rootURL: String
    let modules: [Module]

    var identity: String {
        let values = [rootURL] + modules.sorted { $0.url < $1.url }.map { $0.url + "\u{0}" + $0.sha256 }
        return Self.digest(Data(values.joined(separator: "\u{0}").utf8))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct JavaScriptSpiderPlan: Sendable {
    enum Runtime: String, Sendable { case legacy, fongmi }
    let runtime: Runtime
    let descriptor: FongMiJavaScriptDescriptor
    /// Reuse the inspected bytes for the native runtime instead of fetching
    /// them again. Android independently verifies the descriptor on download.
    let sources: [String: String]
}

struct JavaScriptSpiderPlanner {
    let inspector: JavaScriptSyntaxInspector
    let httpClient: HTTPClient

    func prepare(source: String, sourceURL: URL, runtimeHint: String? = nil) async throws -> JavaScriptSpiderPlan {
        let hint = runtimeHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hint == nil || hint == "" || JavaScriptSpiderPlan.Runtime(rawValue: hint!) != nil else {
            throw AppError.spider("okScriptRuntime 只支持 legacy 或 fongmi")
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        var pending: [(URL, String?)] = [(sourceURL, source)]
        var queued = Set([sourceURL.absoluteString])
        var sources: [String: String] = [:]
        var modules: [FongMiJavaScriptDescriptor.Module] = []
        var totalBytes = 0
        var usesSDK = false
        while !pending.isEmpty {
            try Task.checkCancellation()
            let (url, supplied) = pending.removeLast()
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw AppError.spider("JavaScript 依赖检查超时") }
            let text: String
            if let supplied { text = supplied }
            else {
                let response = try await httpClient.send(.init(url: url, timeout: min(12, remaining),
                    maximumResponseBytes: 5 * 1_024 * 1_024,
                    retryPolicy: .init(maximumRetries: 0)))
                text = try response.text()
            }
            let data = Data(text.utf8)
            totalBytes += data.count
            guard totalBytes <= 20 * 1_024 * 1_024 else {
                throw AppError.spider("JavaScript 静态依赖超过 20 MiB 限制")
            }
            let report = try await inspector.inspect(text)
            sources[url.absoluteString] = text
            modules.append(.init(url: url.absoluteString, sha256: FongMiJavaScriptDescriptor.digest(data)))
            // A dormant dynamic import alone must not turn an old object/global
            // provider into a class-based provider. Explicit hints cover code
            // whose runtime choice depends on a computed module name.
            if report.staticImports.contains(where: Self.isSDK)
                || (url == sourceURL && report.defaultExportKind == "ClassDeclaration"
                    && report.dynamicImports.contains(where: Self.isSDK)) {
                usesSDK = true
            }
            for name in report.staticImports {
                if name.hasPrefix("assets://") || Self.isSDK(name) { continue }
                // Bare imports are handled by the selected runtime. Do not turn
                // them into unrelated HTTP requests during classification.
                guard name.hasPrefix(".") || name.hasPrefix("/")
                    || name.hasPrefix("http://") || name.hasPrefix("https://") else { continue }
                guard let dependency = URL(string: name, relativeTo: url)?.absoluteURL,
                      ["http", "https"].contains(dependency.scheme?.lowercased() ?? "") else {
                    throw AppError.spider("JavaScript 静态模块地址无效")
                }
                if queued.insert(dependency.absoluteString).inserted {
                    guard queued.count <= 64 else { throw AppError.spider("JavaScript 静态依赖超过 64 个模块") }
                    pending.append((dependency, nil))
                }
            }
        }
        try Task.checkCancellation()
        guard ProcessInfo.processInfo.systemUptime <= deadline else { throw AppError.spider("JavaScript 依赖检查超时") }
        return JavaScriptSpiderPlan(runtime: hint.flatMap(JavaScriptSpiderPlan.Runtime.init(rawValue:))
            ?? (usesSDK ? .fongmi : .legacy),
            descriptor: .init(schema: 1, rootURL: sourceURL.absoluteString,
                modules: modules.sorted { $0.url < $1.url }), sources: sources)
    }

    private static func isSDK(_ name: String) -> Bool {
        ["catvod", "catvod:host", "assets://js/lib/catvod.js", "assets://js/lib/net.js",
         "assets://js/lib/dialog.js", "assets://js/lib/spider.js"].contains(name)
    }
}
