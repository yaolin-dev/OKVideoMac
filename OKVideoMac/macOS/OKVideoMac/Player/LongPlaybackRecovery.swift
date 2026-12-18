import Foundation
import OKVideoCore

/// Host decisions use typed transport evidence, never provider log strings.
enum LongPlaybackFailure: Equatable, Sendable {
    case reachable, transport, timeout, http(Int), sessionExpired, plugin, nonMedia, emptyAddress, invalidRange, tls, dns, unsupported, unknown
    var message: String {
        switch self {
        case .http(let status): return "媒体请求失败（HTTP \(status)）"
        case .sessionExpired: return "播放会话已失效，请重新取得播放地址"
        case .plugin: return "源插件处理媒体失败，请重试或检查源配置"
        case .nonMedia: return PlaybackPreparationIssue.nonMedia.localizedDescription
        case .emptyAddress: return PlaybackPreparationIssue.emptyAddress.localizedDescription
        case .invalidRange: return MPVPlaybackErrorPolicy.userFacingMessage(nativeMessage: "", byteSourceFailure: "invalid_range_response")
        case .tls: return "媒体连接的证书验证失败"
        case .dns: return "媒体域名解析失败，请检查源网络设置"
        case .unsupported: return "当前媒体请求不受支持"
        case .timeout: return "媒体连接超时"
        case .transport: return "媒体连接中断"
        case .reachable, .unknown: return "媒体未能恢复播放"
        }
    }
}

enum LongPlaybackRecoveryAction: Equatable { case reconnect, refresh, stop }
enum LongPlaybackRecoveryPolicy {
    static func action(for failure: LongPlaybackFailure, canRefresh: Bool, remoteOriginal: Bool) -> LongPlaybackRecoveryAction {
        switch failure {
        case .reachable, .transport, .timeout: return .reconnect
        case .http(let code):
            if [408, 429, 500, 502, 503, 504].contains(code) { return .reconnect }
            if [401, 403, 404, 410].contains(code), canRefresh { return .refresh }
            return .stop
        case .sessionExpired: return remoteOriginal ? .reconnect : canRefresh ? .refresh : .stop
        case .plugin, .nonMedia, .emptyAddress, .invalidRange, .tls, .dns, .unsupported, .unknown: return .stop
        }
    }
    static func selectedTrack(_ previous: MediaTrack, in tracks: [MediaTrack]) -> MediaTrack? {
        let candidates = tracks.filter { $0.type == previous.type && $0.language == previous.language && $0.title == previous.title }
        if candidates.count == 1 { return candidates[0] }
        return candidates.first { $0.id == previous.id }
    }
}

struct LongPlaybackRecoveryBudget {
    private var session: UUID?
    private var attempts = 0
    private var refreshed = false
    mutating func reset() { session = nil; attempts = 0; refreshed = false }
    mutating func claim(_ owner: UUID, action: LongPlaybackRecoveryAction) -> Int? {
        guard action != .stop else { return nil }
        if session != owner { reset(); session = owner }
        guard attempts < 2, action != .refresh || !refreshed else { return nil }
        attempts += 1
        if action == .refresh { refreshed = true }
        return attempts
    }
}

/// Queries a private media capability, or probes a remote media GET with a
/// one-byte body limit. It never repeats playerContent or a login action.
enum LongPlaybackFailureProbe {
    static func observe(media: ResolvedMedia, prepared: ResolvedMedia?, http: HTTPClient,
                        control: HTTPClient = URLSessionHTTPClient.isolatedLoopback()) async -> LongPlaybackFailure {
        let url = prepared?.url ?? media.url
        if let id = bridgeSessionID(url) {
            do {
                let body = try JSONSerialization.data(withJSONObject: ["sessionID": id])
                let response = try await control.send(.init(url: URL(string: "http://127.0.0.1:19978/v1/media-failure")!,
                    method: .post, headers: ["Content-Type": "application/json"], body: body, timeout: 3,
                    totalTimeout: 4, maximumResponseBytes: 4096, retryPolicy: .none, allowsNonSuccessfulStatus: true))
                guard response.statusCode == 200,
                      let root = try JSONSerialization.jsonObject(with: response.body) as? [String: Any], root["ok"] as? Bool == true else { return .unknown }
                guard let failure = root["failure"] as? [String: Any] else { return .reachable }
                guard let age = failure["ageMilliseconds"] as? Double, age >= 0, age <= 90_000 else { return .unknown }
                switch failure["kind"] as? String {
                case "http": return .http(failure["status"] as? Int ?? 0)
                case "session_expired": return .sessionExpired
                case "transport": return .transport
                case "timeout": return .timeout
                case "dns": return .dns
                case "tls": return .tls
                case "plugin": return .plugin
                case "non_media_response": return .nonMedia
                case "empty_playback_address": return .emptyAddress
                case "invalid_range_response": return .invalidRange
                case "unsupported": return .unsupported
                default: return .unknown
                }
            } catch { return classify(error) }
        }
        guard ["http", "https"].contains(media.url.scheme?.lowercased() ?? ""),
              !SystemMediaProxyResolver.isLoopback(media.url.host ?? "") else { return .unknown }
        do {
            var headers = media.headers; headers["Range"] = "bytes=0-0"
            let response = try await http.send(.init(url: media.url, headers: headers, timeout: 5,
                totalTimeout: 8, maximumResponseBytes: 4096, responsePrefixBytes: 1,
                retryPolicy: .none, allowsNonSuccessfulStatus: true))
            return (200..<300).contains(response.statusCode) ? .reachable : .http(response.statusCode)
        } catch { return classify(error) }
    }
    static func bridgeSessionID(_ url: URL) -> String? {
        guard url.scheme == "http", SystemMediaProxyResolver.isLoopback(url.host ?? ""), url.port == 19978 else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 3, parts[0] == "proxy", parts[1] == "media", UUID(uuidString: String(parts[2])) != nil else { return nil }
        return String(parts[2])
    }
    static func classify(_ error: Error) -> LongPlaybackFailure {
        if let error = error as? HTTPClientError {
            switch error {
            case .timeout: return .timeout
            case .transport: return .transport
            case .statusCode(let status): return .http(status)
            default: return .unknown
            }
        }
        if let error = error as? URLError {
            switch error.code {
            case .timedOut: return .timeout
            case .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost: return .transport
            case .cannotFindHost, .dnsLookupFailed: return .dns
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .secureConnectionFailed: return .tls
            default: return .unknown
            }
        }
        return .unknown
    }
}
