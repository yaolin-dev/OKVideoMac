import Foundation

/// Diagnostics describe the source field, never its potentially credential-bearing value.
public struct ConfigurationDiagnostic: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case emptyPlaceholder, invalidEntry, duplicateEntry, unsupportedRuntime, capabilityBoundary, depotSelection }
    public let path: String
    public let kind: Kind
    public let message: String
    public var id: String { path + ":" + kind.rawValue }

    public init(path: String, kind: Kind, message: String) {
        self.path = path; self.kind = kind; self.message = message
    }
}

public struct ConfigurationParseResult: Equatable, Sendable {
    public let configuration: FongMiConfiguration
    public let diagnostics: [ConfigurationDiagnostic]
}

/// Isolate optional/individual provider failures before decoding the complete model.
/// The original bytes remain the persisted/exported representation.
enum ConfigurationEntryDecoder {
    static func decode(_ data: Data, decoder: JSONDecoder) throws -> ConfigurationParseResult {
        var root = try decoder.decode([String: JSONValue].self, from: data)
        if let message = root["msg"]?.stringValue, !message.isEmpty {
            throw AppError.configuration(LogRedactor.text(message))
        }
        if root["urls"] != nil, root["sites"] == nil, root["lives"] == nil {
            throw AppError.configuration("这是配置仓库，请通过远程配置入口加载仓库中的配置")
        }
        var diagnostics: [ConfigurationDiagnostic] = []
        let originalSiteCount: Int
        if case .array(let values)? = root["sites"] { originalSiteCount = values.count }
        else { originalSiteCount = 0 }
        func entries<T: Codable>(
            _ field: String, _ type: T.Type,
            identity: ((T) -> String)? = nil,
            validate: (T) throws -> Void = { _ in }
        ) throws -> [T] {
            guard let value = root[field], value != .null else { return [] }
            guard case .array(let values) = value else {
                if field == "sites" { throw AppError.configuration("sites 必须是数组") }
                diagnostics.append(.init(path: field, kind: .invalidEntry, message: "应为数组，已忽略此可选字段"))
                return []
            }
            var result: [T] = [], seen = Set<String>()
            for (index, value) in values.enumerated() {
                let path = "\(field)[\(index)]"
                if value == .null || value == .object([:]) {
                    diagnostics.append(.init(path: path, kind: .emptyPlaceholder, message: "已忽略空占位项"))
                    continue
                }
                do {
                    let item = try decoder.decode(T.self, from: JSONEncoder().encode(value))
                    try validate(item)
                    if let identity, !seen.insert(identity(item)).inserted {
                        diagnostics.append(.init(path: path, kind: .duplicateEntry, message: "标识重复，保留第一次出现的项目"))
                        continue
                    }
                    result.append(item)

                } catch {
                    let message: String
                    if case AppError.configuration(let reason) = error {
                        message = reason.replacingOccurrences(of: field + "[0].", with: "")
                            .replacingOccurrences(of: field + "[0] ", with: "")
                    }
                    else { message = "字段类型或内容无效" }
                    diagnostics.append(.init(path: path, kind: .invalidEntry, message: "已忽略此项：" + LogRedactor.text(message)))
                }
            }
            return result
        }
        let validator = ConfigurationValidator()
        let sites = try entries("sites", SiteConfiguration.self, identity: { $0.key }) {
            try validator.validate(FongMiConfiguration(sites: [$0]))
        }
        let parses = try entries("parses", ParseConfiguration.self, identity: { $0.name }) {
            try validator.validate(FongMiConfiguration(parses: [$0]))
        }
        let lives = try entries("lives", LiveConfiguration.self, identity: { $0.name }) {
            try validator.validate(FongMiConfiguration(lives: [$0]))
        }
        // Never replace a working source with an accidentally empty result.
        if originalSiteCount > 0, sites.isEmpty, lives.isEmpty {
            throw AppError.configuration("配置中的站点均无效；" + (diagnostics.first.map { $0.path + "：" + $0.message } ?? "请检查站点字段"))
        }
        root["sites"] = try value(sites)
        root["parses"] = try value(parses)
        root["lives"] = try value(lives)
        root["doh"] = try value(entries("doh", DohConfiguration.self))
        root["proxy"] = try value(entries("proxy", ProxyConfiguration.self))
        root["rules"] = try value(entries("rules", NetworkRuleConfiguration.self))
        root["headers"] = try value(entries("headers", HeaderRuleConfiguration.self))
        let configuration = try decoder.decode(FongMiConfiguration.self, from: JSONEncoder().encode(root))
        if !configuration.doh.isEmpty {
            diagnostics.append(.init(path: "doh", kind: .capabilityBoundary,
                message: "可在源网络设置中为 Android 兼容环境选择 DoH；Mac 原生、Node、脚本首次检查及直接播放仍使用各自网络设置"))
        }
        if !configuration.proxy.isEmpty {
            diagnostics.append(.init(path: "proxy", kind: .capabilityBoundary,
                message: "可在源网络设置中启用 Android 兼容环境的代理规则；Mac 原生、Node、脚本首次检查及直接播放不受此选项控制"))
        }
        return .init(configuration: configuration, diagnostics: diagnostics)
    }

    private static func value<T: Encodable>(_ value: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }
}
