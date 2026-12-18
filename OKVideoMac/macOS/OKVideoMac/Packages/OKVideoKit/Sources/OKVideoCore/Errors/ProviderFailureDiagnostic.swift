import Foundation

/// Stable reasons shared by provider UI and resource checks. Raw provider text
/// is diagnostic evidence, not a trusted user-facing instruction.
public struct ProviderFailureDiagnostic: Equatable, Sendable {
    public enum Code: String, Sendable {
        case missingClass, missingComponent, incompatibleAPI
        case resourceMissing, accessDenied, emptyResponse, timeout, tls, invalidResponse
    }
    public let code: Code
    public let detail: String

    public init(_ error: Error) {
        let raw = error.localizedDescription
        let text = raw.lowercased()
        if text.contains("spider_class_missing") || text.contains("classnotfoundexception") || text.contains("spider 类不在") {
            code = .missingClass
        } else if text.contains("catvod_component_missing") || text.contains("module is not installed") || text.contains("尚未提供的 android") {
            code = .missingComponent
        } else if text.contains("nosuchmethoderror") || text.contains("nosuchfielderror") || text.contains("宿主尚未实现") {
            code = .incompatibleAPI
        } else if text.range(of: #"(?:http(?:\s+状态码)?|status(?:\s*code)?|response\s+code)\s*[:=]?\s*(404|410)\b"#, options: .regularExpression) != nil {
            code = .resourceMissing
        } else if text.range(of: #"(?:http(?:\s+状态码)?|status(?:\s*code)?)\s*[:=]?\s*(401|403)\b"#, options: .regularExpression) != nil || text.contains("访问受限") {
            code = .accessDenied
        } else if text.contains("end of input") || text.contains("返回空响应") || text.contains("empty response") {
            code = .emptyResponse
        } else if text.contains("timed out") || text.contains("timeout") || text.contains("超时") {
            code = .timeout
        } else if text.contains("ssl") || text.contains("tls") || text.contains("certificate") || text.contains("证书") {
            code = .tls
        } else {
            code = .invalidResponse
        }
        detail = String(LogRedactor.text(raw).prefix(2_048))
    }

    public func message(english: Bool = false) -> String {
        switch code {
        case .missingClass: return english ? "The configured plugin does not contain this provider. Update the matching plugin or choose another provider." : "当前插件中没有此站点所需的类，请更新配套插件或更换站点。"
        case .missingComponent: return english ? "A runtime component required by this provider is unavailable." : "此站点所需的运行组件尚未就绪，请查看诊断详情。"
        case .incompatibleAPI: return english ? "This plugin requires a host interface that is not implemented by this version." : "此插件使用了当前版本尚未实现的宿主接口。"
        case .resourceMissing: return english ? "The provider resource returned HTTP 404 or 410. Ask its author to update the resource address." : "站点资源返回 HTTP 404 或 410，请源作者修正资源地址。"
        case .accessDenied: return english ? "The provider denied access. Check its authorization requirements or try another provider." : "源站拒绝访问，请检查该源的授权要求或更换站点。"
        case .emptyResponse: return english ? "This provider call returned no parseable content. Open diagnostics for the cause." : "当前调用没有返回可解析内容，请展开诊断详情查看原因。"
        case .timeout: return english ? "The provider request timed out. Retry or choose another provider." : "站点请求超时，请重试或更换站点。"
        case .tls: return english ? "A secure connection to the provider failed. Check its certificate and network connection." : "与源站建立安全连接失败，请检查源站证书和网络连接。"
        case .invalidResponse: return english ? "The provider returned an invalid result. Open diagnostics for details." : "站点返回的结果无法处理，可展开诊断详情查看原因。"
        }
    }
}
