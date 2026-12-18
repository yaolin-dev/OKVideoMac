import Foundation
import CFNetwork
import OKVideoCore

/// One immutable configuration scope shared by all calls through this client.
/// Provider/runtime loopback control stays local; policy applies to upstream I/O.
final class SourceNetworkHTTPClient: HTTPClient, @unchecked Sendable {
    private let base: HTTPClient
    private let context: Result<ConfigurationRequestContext?, Error>
    private let session: SourceNetworkSession
    private let relay: HTTPClient
    private let fallbackProxy: String

    init(base: HTTPClient, context: Result<ConfigurationRequestContext?, Error>,
         relay: HTTPClient = URLSessionHTTPClient.isolatedLoopback(),
         fallbackProxy: String = MediaPlaybackNetworkPlan.bridgeConfiguration(enabled: true,
             settings: CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] ?? [:]),
         prepare: @escaping @Sendable (ConfigurationRequestContext) async throws -> URL) {
        self.base = base
        self.context = context
        self.relay = relay
        self.fallbackProxy = fallbackProxy
        self.session = SourceNetworkSession(prepare: prepare)
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try Task.checkCancellation()
        guard let context = try context.get(), context.requiresRelay,
              !SystemMediaProxyResolver.isLoopback(request.url.host ?? "") else {
            return try await base.send(request)
        }
        guard ["http", "https"].contains(request.url.scheme?.lowercased() ?? "") else {
            throw HTTPClientError.invalidScheme(request.url.scheme)
        }
        if let budget = request.totalTimeout {
            return try await withThrowingTaskGroup(of: HTTPResponse.self) { group in
                group.addTask { try await self.sendScoped(request, context: context) }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(budget * 1_000_000_000))
                    throw HTTPClientError.timeout
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        }
        return try await sendScoped(request, context: context)
    }

    private func sendScoped(_ request: HTTPRequest, context: ConfigurationRequestContext) async throws -> HTTPResponse {
        let started = Date()
        var attempt = 0
        var delay = request.retryPolicy.initialDelay
        while true {
            try Task.checkCancellation()
            var bounded = request
            if let budget = request.totalTimeout {
                let remaining = budget - Date().timeIntervalSince(started)
                guard remaining > 0 else { throw HTTPClientError.timeout }
                bounded.totalTimeout = remaining
                bounded.timeout = min(bounded.timeout, remaining)
            }
            do { return try await sendOnce(bounded, context: context, started: started) }
            catch {
                if Task.isCancelled { throw HTTPClientError.cancelled }
                guard request.method.isIdempotent, attempt < request.retryPolicy.maximumRetries,
                      Self.retryable(error) else { throw error }
                attempt += 1
                if let budget = request.totalTimeout, Date().timeIntervalSince(started) + delay >= budget {
                    throw HTTPClientError.timeout
                }
                try await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                delay *= request.retryPolicy.multiplier
            }
        }
    }

    private func sendOnce(_ request: HTTPRequest, context: ConfigurationRequestContext,
                          started: Date) async throws -> HTTPResponse {
        // A missing capability is rejected before any upstream action. Recreate
        // that capability once; never replay a request after an ambiguous error.
        for renewal in 0...1 {
            let endpoint = try await session.endpoint(for: context)
            try Task.checkCancellation()
            var routed = request
            routed.url = endpoint
            routed.redirectPolicy = .manual
            routed.retryPolicy = .none
            routed.allowsNonSuccessfulStatus = true
            routed.headers = HTTPHeaders(request.headers.dictionary.filter {
                !$0.key.lowercased().hasPrefix("x-okvideo-") && $0.key.lowercased() != "host"
            })
            let target = Data(request.url.absoluteString.utf8).base64EncodedString()
            guard target.utf8.count <= 16000 else { throw HTTPClientError.invalidResponse }
            let chunks = stride(from: 0, to: target.count, by: 4000).map { offset -> String in
                let start = target.index(target.startIndex, offsetBy: offset)
                let end = target.index(start, offsetBy: min(4000, target.count - offset))
                return String(target[start..<end])
            }
            for (index, chunk) in chunks.enumerated() { routed.headers["X-OKVideo-Target-\(index)"] = chunk }
            let mode: String
            switch request.redirectPolicy {
            case .manual: mode = "manual"
            case .follow: mode = "follow"
            case .noDowngrade: mode = "noDowngrade"
            case .sameOriginNoDowngrade: mode = "sameOriginNoDowngrade"
            }
            routed.headers["X-OKVideo-Options"] = try JSONSerialization.data(withJSONObject: [
                "redirect": mode, "maximumRedirects": request.maximumRedirects, "cookies": true, "fallbackProxy": fallbackProxy,
                "timeout": min(3600, max(0.001, request.timeout))
            ]).base64EncodedString()
            // All source responses are bounded in transit, including scripts.
            routed.earlyResponseLimitBytes = request.earlyResponseLimitBytes ?? request.maximumResponseBytes
            let response = try await relay.send(routed)
            if let failure = response.headers["X-OKVideo-Error"] {
                if failure == "session_expired", renewal == 0 {
                    await session.invalidate(endpoint)
                    continue
                }
                switch failure {
                case "timeout": throw HTTPClientError.timeout
                case "redirect_limit": throw HTTPClientError.tooManyRedirects(request.maximumRedirects)
                case "redirect_rejected": throw HTTPClientError.redirectRejected
                case "dns": throw AppError.network("所选源 DNS 解析失败；请检查源网络设置")
                case "unsupported_proxy": throw AppError.network("当前系统代理类型无法用于源网络转发；请使用 HTTP/HTTPS 代理或调整源网络设置")
                case "tls": throw AppError.network("源连接的证书验证失败")
                case "cookie_storage": throw AppError.network("源登录状态保存失败，请重试")
                default: throw HTTPClientError.transport("源网络请求失败")
                }
            }
            guard let encodedURL = response.headers["X-OKVideo-URL"], let urlData = Data(base64Encoded: encodedURL),
                  let text = String(data: urlData, encoding: .utf8), let finalURL = URL(string: text),
                  ["http", "https"].contains(finalURL.scheme?.lowercased() ?? ""),
                  let encodedHops = response.headers["X-OKVideo-Redirects"], let hopsData = Data(base64Encoded: encodedHops),
                  let hops = try JSONSerialization.jsonObject(with: hopsData) as? [[String: Any]] else {
                throw HTTPClientError.invalidResponse
            }
            let redirects = try hops.map { hop -> HTTPRedirectHop in
                guard let code = hop["status"] as? Int, let source = hop["source"] as? String,
                      let destination = hop["destination"] as? String,
                      let from = URL(string: source), let to = URL(string: destination) else { throw HTTPClientError.invalidResponse }
                return .init(statusCode: code, sourceURL: from, destinationURL: to)
            }
            let headers = HTTPHeaders(response.headers.dictionary.filter { !$0.key.lowercased().hasPrefix("x-okvideo-") })
            guard request.allowsNonSuccessfulStatus || (200...299).contains(response.statusCode) else {
                throw HTTPClientError.statusCode(response.statusCode)
            }
            return HTTPResponse(url: finalURL, statusCode: response.statusCode, headers: headers, body: response.body,
                diagnostics: .init(originalURL: request.url, redirects: redirects, finalURL: finalURL,
                    statusCode: response.statusCode, contentType: headers["Content-Type"], contentLength: response.body.count,
                    duration: Date().timeIntervalSince(started)))
        }
        throw HTTPClientError.invalidResponse
    }

    private static func retryable(_ error: Error) -> Bool {
        guard let error = error as? HTTPClientError else { return false }
        switch error {
        case .timeout, .transport: return true
        case .statusCode(let code): return code == 408 || code == 429 || (500...599).contains(code)
        default: return false
        }
    }
}

private actor SourceNetworkSession {
    private let prepare: @Sendable (ConfigurationRequestContext) async throws -> URL
    private let startup = SharedNodeRuntimeStartup<URL>()
    private var generation = UUID()
    private var current: URL?
    init(prepare: @escaping @Sendable (ConfigurationRequestContext) async throws -> URL) { self.prepare = prepare }
    func endpoint(for context: ConfigurationRequestContext) async throws -> URL {
        if let current { return current }
        let captured = generation
        do {
            let endpoint = try await startup.run(sessionID: captured) { [prepare] in try await prepare(context) }
            guard generation == captured else { throw CancellationError() }
            current = endpoint
            return endpoint
        } catch {
            if !(error is CancellationError), generation == captured { generation = UUID() }
            throw error
        }
    }
    func invalidate(_ endpoint: URL) {
        if current == endpoint { current = nil; generation = UUID() }
    }
}
