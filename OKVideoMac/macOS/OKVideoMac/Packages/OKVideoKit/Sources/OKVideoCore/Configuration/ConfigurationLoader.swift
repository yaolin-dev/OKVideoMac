import Foundation

public struct ConfigurationLoader {
    public typealias DepotSelector = @Sendable (ConfigurationDepot) async throws -> Int
    private let httpClient: HTTPClient
    private let parser: ConfigurationParser
    private let payloadDecoder: ConfigurationPayloadDecoder
    private let now: () -> Date
    private let uptime: () -> TimeInterval

    public init(
        httpClient: HTTPClient,
        parser: ConfigurationParser = ConfigurationParser(),
        payloadDecoder: ConfigurationPayloadDecoder = ConfigurationPayloadDecoder(),
        now: @escaping () -> Date = Date.init,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.httpClient = httpClient
        self.parser = parser
        self.payloadDecoder = payloadDecoder
        self.now = now
        self.uptime = uptime
    }

    public func load(_ source: ConfigurationSource, selectingDepot: DepotSelector? = nil) async throws -> LoadedConfiguration {
        try await load(source, depth: 0, ancestors: [], budget: DepotBudget(deadline: uptime() + 30), selectingDepot: selectingDepot)
    }

    private final class DepotBudget {
        var deadline: TimeInterval
        var requests = 0
        init(deadline: TimeInterval) { self.deadline = deadline }
    }

    private func load(_ source: ConfigurationSource, depth: Int, ancestors: Set<String>, budget: DepotBudget,
                      selectingDepot: DepotSelector?) async throws -> LoadedConfiguration {
        try Task.checkCancellation()
        guard depth <= 4 else { throw AppError.configuration("配置仓库嵌套超过 4 层") }
        guard uptime() < budget.deadline else { throw AppError.configuration("配置仓库加载超过 30 秒") }
        let rawData: Data
        let resolvedBaseURL: URL?
        var visited = ancestors

        switch source {
        case .remote(let url):
            guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                throw AppError.configuration("远程配置仅允许 HTTP/HTTPS")
            }
            guard visited.insert(Self.identity(url)).inserted else { throw AppError.configuration("配置仓库存在循环引用") }
            guard budget.requests < 9 else { throw AppError.configuration("配置仓库最多尝试 8 个子入口") }
            budget.requests += 1
            let timeout = min(20, max(0.1, budget.deadline - uptime()))
            let request = HTTPRequest(
                url: url,
                timeout: timeout,
                totalTimeout: timeout,
                maximumResponseBytes: ConfigurationParser.maximumConfigurationSize,
                earlyResponseLimitBytes: ConfigurationParser.maximumConfigurationSize,
                maximumRedirects: 10,
                retryPolicy: .standard
            )
            let response = try await httpClient.send(request)
            try Task.checkCancellation()
            if Self.identity(response.url) != Self.identity(url),
               !visited.insert(Self.identity(response.url)).inserted {
                throw AppError.configuration("配置仓库重定向形成循环引用")
            }
            rawData = try payloadDecoder.decode(response.body)
            try Task.checkCancellation()
            resolvedBaseURL = response.url.deletingLastPathComponent()

        case .localFile(let url):
            guard url.isFileURL else {
                throw AppError.configuration("本地配置必须是 file URL")
            }
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                if let size = attributes[.size] as? NSNumber,
                   size.intValue > ConfigurationParser.maximumConfigurationSize {
                    throw AppError.configuration("本地配置超过 5 MiB 限制")
                }
                rawData = try payloadDecoder.decode(
                    Data(contentsOf: url, options: .mappedIfSafe)
                )
            } catch let error as AppError {
                throw error
            } catch {
                throw AppError.filesystem("无法读取 \(url.lastPathComponent)：\(error.localizedDescription)")
            }
            resolvedBaseURL = url.deletingLastPathComponent()

        case .pasted(let text, let baseURL):
            guard let data = text.data(using: .utf8) else {
                throw AppError.configuration("粘贴内容不是有效 UTF-8")
            }
            rawData = try payloadDecoder.decode(data)
            try Task.checkCancellation()
            resolvedBaseURL = baseURL
        }

        if let entries = try depotEntries(rawData) {
            let depot = ConfigurationDepot(source: source, baseURL: resolvedBaseURL, values: entries)
            if let selectingDepot {
                guard depth < 4, depot.entries.contains(where: { $0.url != nil }) else {
                    throw AppError.configuration(depth >= 4 ? "配置仓库嵌套超过 4 层" : "配置仓库没有有效的 HTTP/HTTPS 入口")
                }
                let started = uptime()
                let index = try await selectingDepot(depot)
                // Human choice is not network time. The same request-count,
                // ancestry and remaining active-IO budget continue afterward.
                budget.deadline += max(0, uptime() - started)
                try Task.checkCancellation()
                guard let entry = depot.entries.first(where: { $0.id == index }), let url = entry.url else {
                    throw AppError.configuration("所选仓库入口无效，请重新选择")
                }
                let child = try await load(.remote(url), depth: depth + 1, ancestors: visited,
                    budget: budget, selectingDepot: selectingDepot)
                guard !child.configuration.sites.isEmpty || !child.configuration.lives.isEmpty else {
                    throw AppError.configuration("所选仓库入口没有可用站点或直播")
                }
                // An explicit choice never falls through to a different child.
                let selected = ConfigurationDiagnostic(path: "urls[\(index)]", kind: .depotSelection,
                    message: "已加载所选子配置；刷新固定使用该入口，仓库排序变化不会切换配置")
                return LoadedConfiguration(source: child.source, baseURL: child.baseURL, rawData: child.rawData,
                    configuration: child.configuration, loadedAt: child.loadedAt,
                    diagnostics: [selected] + child.diagnostics,
                    depotTrail: [depot.association(entry)] + child.depotTrail)
            }
            var failures: [ConfigurationDiagnostic] = []
            for (index, _) in entries.prefix(8).enumerated() {
                try Task.checkCancellation()
                guard budget.requests < 9, uptime() < budget.deadline else { break }
                do {
                    let entry = depot.entries[index]
                    guard let url = entry.url else {
                        throw AppError.configuration(entry.issue ?? "仓库入口无效")
                    }
                    let child = try await load(.remote(url), depth: depth + 1, ancestors: visited, budget: budget, selectingDepot: nil)
                    guard !child.configuration.sites.isEmpty || !child.configuration.lives.isEmpty else {
                        throw AppError.configuration("仓库子入口没有可用站点或直播")
                    }
                    let selected = ConfigurationDiagnostic(path: "urls[\(index)]", kind: .depotSelection,
                        message: "已加载仓库中首个有效配置；后续刷新固定使用该子入口，不随仓库排序切换")
                    return LoadedConfiguration(source: child.source, baseURL: child.baseURL, rawData: child.rawData,
                        configuration: child.configuration, loadedAt: child.loadedAt,
                        diagnostics: failures + [selected] + child.diagnostics.map {
                            .init(path: "urls[\(index)]." + $0.path, kind: $0.kind, message: $0.message)
                        }, depotTrail: [depot.association(entry)] + child.depotTrail)
                } catch is CancellationError { throw CancellationError() }
                catch {
                    try Task.checkCancellation()
                    failures.append(.init(path: "urls[\(index)]", kind: .invalidEntry,
                        message: "子入口加载失败：" + LogRedactor.text(error.localizedDescription)))
                }
            }
            throw AppError.configuration("配置仓库没有可加载的子入口（最多尝试 8 个入口、4 层、30 秒）；"
                + failures.prefix(3).map { $0.path + "：" + $0.message }.joined(separator: "；"))
        }
        let result = try parser.parseWithDiagnostics(rawData)
        try ConfigurationValidator().validateUsable(result.configuration, diagnostics: result.diagnostics)
        try Task.checkCancellation()
        return LoadedConfiguration(
            source: source,
            baseURL: resolvedBaseURL,
            rawData: rawData,
            configuration: result.configuration,
            loadedAt: now(),
            diagnostics: result.diagnostics
        )
    }

    private func depotEntries(_ data: Data) throws -> [JSONValue]? {
        let normalized = try TVBoxJSONNormalizer.normalize(data)
        try JSONDuplicateKeyDetector.validate(normalized)
        let root = try JSONDecoder().decode([String: JSONValue].self, from: normalized)
        if let message = root["msg"]?.stringValue, !message.isEmpty { throw AppError.configuration(LogRedactor.text(message)) }
        guard let urls = root["urls"], (root["sites"] == nil || root["sites"] == .null || root["sites"] == .array([])),
              (root["lives"] == nil || root["lives"] == .null || root["lives"] == .array([])) else { return nil }
        guard case .array(let entries) = urls, !entries.isEmpty else { throw AppError.configuration("配置仓库 urls 必须是非空数组") }
        return entries
    }

    private static func identity(_ url: URL) -> String {
        var parts = URLComponents(url: url.standardized, resolvingAgainstBaseURL: true)
        parts?.fragment = nil
        return parts?.string ?? url.absoluteString
    }
}
