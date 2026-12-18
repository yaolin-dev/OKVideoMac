import CryptoKit
import Foundation
import OKVideoCore
import WebKit

/// One browser store per configuration/source/publisher namespace. All modules
/// in a Node bundle already share its process and profile; another configuration
/// must never inherit that bundle's browser credentials.
@MainActor
final class NodeWebProfile {
    private static var profiles: [String: NodeWebProfile] = [:]
    let key: String
    let dataStore: WKWebsiteDataStore
    private var cachedUserAgent: String?

    static func profile(key: String) throws -> NodeWebProfile {
        guard key.count == 64, key.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              key.prefix(32).contains(where: { $0 != "0" }) else {
            throw AppError.spider("Node 网页存储缺少有效的源身份")
        }
        if let existing = profiles[key] { return existing }
        // Fail explicitly instead of falling back to the global WebKit store.
        guard profiles.count < 64 else { throw AppError.spider("Node 网页会话数量已达上限，请重启应用") }
        let profile = NodeWebProfile(key: key)
        profiles[key] = profile
        return profile
    }

    nonisolated static func storageKey(_ components: [String]) -> String {
        SHA256.hash(data: Data(components.map { "\($0.utf8.count):\($0)" }.joined().utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private init(key: String) {
        self.key = key
        if #available(macOS 14.0, *) {
            let raw = Array(key.prefix(32))
            let identifier = [String(raw[0..<8]), String(raw[8..<12]), String(raw[12..<16]),
                              String(raw[16..<20]), String(raw[20..<32])].joined(separator: "-")
            dataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: identifier)!)
        } else {
            // macOS 12/13 have no public API for separate persistent stores.
            // Keep credentials in this process rather than using shared state.
            dataStore = .nonPersistent()
        }
    }

    nonisolated static func httpURL(_ raw: String) -> URL? {
        guard !raw.isEmpty, raw.utf8.count <= 8192,
              !raw.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    func userAgent() async throws -> String {
        if let cachedUserAgent { return cachedUserAgent }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        let view = WKWebView(frame: .zero, configuration: configuration)
        let value = try await view.evaluateJavaScript("navigator.userAgent")
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= 4096,
              !text.contains("\r"), !text.contains("\n") else { throw AppError.spider("无法读取网页 User-Agent") }
        cachedUserAgent = text
        return text
    }

    func cookies(for url: URL) async -> [HTTPCookie] {
        let values = await dataStore.httpCookieStore.allCookies()
        return values.filter { Self.matches($0, url: url) }.sorted {
            if $0.path.count != $1.path.count { return $0.path.count > $1.path.count }
            return $0.name < $1.name
        }
    }

    nonisolated static func matches(_ cookie: HTTPCookie, url: URL, now: Date = Date()) -> Bool {
        guard httpURL(url.absoluteString) != nil, let host = url.host?.lowercased(),
              cookie.expiresDate.map({ $0 > now }) ?? true,
              !cookie.isSecure || url.scheme?.lowercased() == "https" else { return false }
        let domain = cookie.domain.lowercased()
        let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        guard host == bare || (domain.hasPrefix(".") && host.hasSuffix("." + bare)) else { return false }
        let path = url.path.isEmpty ? "/" : url.path
        guard path == cookie.path || (path.hasPrefix(cookie.path)
            && (cookie.path.hasSuffix("/") || path.dropFirst(cookie.path.count).hasPrefix("/"))) else { return false }
        // Never turn an explicitly partitioned cookie into an unpartitioned
        // request header when a newer SDK exposes that metadata.
        return !(cookie.properties ?? [:]).keys.contains {
            $0.rawValue.lowercased().contains("partition")
        }
    }

    func cookieHeader(for url: URL) async -> String {
        await cookies(for: url).map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    func setCookie(_ raw: String, for url: URL) async throws {
        guard Self.httpURL(url.absoluteString) != nil, raw.utf8.count <= 4096,
              !raw.contains("\r"), !raw.contains("\n"), !raw.contains("\0") else {
            throw AppError.spider("Node Cookie 格式无效")
        }
        let attributes = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard let first = attributes.first, let separator = first.firstIndex(of: "="), separator != first.startIndex else {
            throw AppError.spider("Node Cookie 缺少名称")
        }
        let name = String(first[..<separator]).trimmingCharacters(in: .whitespaces)
        let tokenCharacters = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        guard !name.isEmpty, name.unicodeScalars.allSatisfy(tokenCharacters.contains) else {
            throw AppError.spider("Node Cookie 名称无效")
        }
        var attrs: [String: String] = [:]
        for item in attributes.dropFirst() {
            let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = (parts.first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            attrs[key] = parts.count == 2 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
        }
        guard attrs["partitioned"] == nil else { throw AppError.spider("当前 Cookie 接口不支持分区 Cookie") }
        let host = url.host!.lowercased()
        if let domain = attrs["domain"] {
            let bare = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard !bare.isEmpty, host == bare || host.hasSuffix("." + bare) else {
                throw AppError.spider("Node Cookie 的域与地址不匹配")
            }
        }
        guard attrs["secure"] == nil || url.scheme?.lowercased() == "https",
              !name.hasPrefix("__Secure-") || attrs["secure"] != nil,
              !name.hasPrefix("__Host-") || (attrs["secure"] != nil && attrs["domain"] == nil && attrs["path"] == "/") else {
            throw AppError.spider("Node Cookie 的安全属性无效")
        }
        guard let parsed = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": raw], for: url).first,
              var properties = parsed.properties else { throw AppError.spider("无法解析 Node Cookie") }
        // Foundation's parser behavior differs across macOS versions. Preserve
        // host-only/domain distinction and Max-Age's precedence explicitly.
        properties[.domain] = attrs["domain"].map { "." + $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) } ?? host
        if let age = attrs["max-age"], let seconds = Double(age), seconds.isFinite {
            properties[.expires] = Date().addingTimeInterval(min(seconds, 400 * 86400))
            properties.removeValue(forKey: .maximumAge)
        }
        guard let cookie = HTTPCookie(properties: properties) else { throw AppError.spider("无法创建 Node Cookie") }
        if cookie.expiresDate.map({ $0 <= Date() }) == true {
            // Delete by identity, including a previous persistent/session value.
            for existing in await dataStore.httpCookieStore.allCookies() where
                existing.name == cookie.name && existing.domain == cookie.domain && existing.path == cookie.path {
                await dataStore.httpCookieStore.deleteCookie(existing)
            }
        } else {
            await dataStore.httpCookieStore.setCookie(cookie)
        }
    }

    /// Follow each hop through the existing bounded transport, using only
    /// this profile's browser cookies. Never let URLSession use a global jar.
    func send(_ initial: HTTPRequest, using client: HTTPClient, includeCookies: Bool) async throws -> HTTPResponse {
        var request = initial
        let deadline = ProcessInfo.processInfo.systemUptime + (initial.totalTimeout ?? initial.timeout)
        var remainingBytes = initial.maximumResponseBytes
        var explicitCookie = initial.headers["Cookie"]
        for hop in 0...initial.maximumRedirects {
            try Task.checkCancellation()
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw HTTPClientError.timeout }
            guard remainingBytes > 0 else { throw HTTPClientError.responseTooLarge(limit: initial.maximumResponseBytes, actual: initial.maximumResponseBytes + 1) }
            request.timeout = min(initial.timeout, remaining); request.totalTimeout = remaining
            request.maximumResponseBytes = remainingBytes
            request.earlyResponseLimitBytes = remainingBytes
            request.redirectPolicy = .manual
            request.headers["Cookie"] = explicitCookie
            if includeCookies, explicitCookie != "" {
                let stored = await cookies(for: request.url)
                let explicitPairs = (explicitCookie ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
                let names = Set(explicitPairs.compactMap { $0.split(separator: "=", maxSplits: 1).first.map(String.init) })
                // Keep same-name cookies at different paths in browser order.
                // An explicit caller value wins until a response replaces it.
                let pairs = explicitPairs + stored.filter { !names.contains($0.name) }.map { $0.name + "=" + $0.value }
                request.headers["Cookie"] = pairs.isEmpty ? nil : pairs.joined(separator: "; ")
            }
            try Task.checkCancellation()
            let response = try await client.send(request)
            try Task.checkCancellation()
            remainingBytes -= response.body.count
            if includeCookies {
                for cookie in Self.responseCookies(response.headers["Set-Cookie"]) {
                    try Task.checkCancellation()
                    do {
                        try await setCookie(cookie, for: response.url)
                        if let explicit = explicitCookie, let name = cookie.split(separator: "=", maxSplits: 1).first {
                            let updatedName = name.trimmingCharacters(in: .whitespaces)
                            let remaining = explicit.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
                                .filter { $0.split(separator: "=", maxSplits: 1).first.map(String.init) != updatedName }
                            explicitCookie = remaining.isEmpty ? nil : remaining.joined(separator: "; ")
                        }
                    } catch { /* Ignore an invalid response cookie without changing caller credentials. */ }
                }
            }
            guard [301, 302, 303, 307, 308].contains(response.statusCode),
                  let location = response.headers["Location"] else { return response }
            guard hop < initial.maximumRedirects else { throw HTTPClientError.tooManyRedirects(initial.maximumRedirects) }
            guard let next = URL(string: location, relativeTo: response.url)?.absoluteURL,
                  Self.httpURL(next.absoluteString) != nil,
                  !(response.url.scheme?.lowercased() == "https" && next.scheme?.lowercased() == "http") else {
                throw HTTPClientError.redirectRejected
            }
            let origin: (URL) -> String = { url in
                "\(url.scheme?.lowercased() ?? "")://\(url.host?.lowercased() ?? ""):\(url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80))"
            }
            if origin(next) != origin(response.url) {
                explicitCookie = nil
                request.headers["Authorization"] = nil
                request.headers["Proxy-Authorization"] = nil
            }
            if (response.statusCode == 303 && request.method != .head)
                || ([301, 302].contains(response.statusCode) && request.method == .post) {
                request.method = .get; request.body = nil
                request.headers["Content-Type"] = nil; request.headers["Content-Length"] = nil
            }
            request.url = next
        }
        throw HTTPClientError.tooManyRedirects(initial.maximumRedirects)
    }

    nonisolated static func responseCookies(_ raw: String?) -> [String] {
        guard let raw, raw.utf8.count <= 64 * 4096 else { return [] }
        // Foundation may combine repeated Set-Cookie fields with a comma.
        // An Expires date contains a comma too, but is not followed by name=.
        let delimiter = try! NSRegularExpression(pattern: #",(?=\s*[!#$%&'*+\-.^_`|~0-9A-Za-z]+\s*=)"#)
        let split = delimiter.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "\n")
        return split.components(separatedBy: "\n").prefix(64).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    func respond(action: String, options: JSONValue) async -> JSONValue {
        let failure: JSONValue = .object(["ok": .bool(false), "success": .bool(false), "code": .integer(-1)])
        var result: [String: JSONValue] = ["ok": .bool(true), "success": .bool(true), "code": .integer(0)]
        do {
            try Task.checkCancellation()
            if action == "getUserAgent" { result["ua"] = .string(try await userAgent()) }
            else {
                guard let values = options.objectValue, let rawURL = values["url"]?.stringValue,
                      let url = Self.httpURL(rawURL) else { return failure }
                switch action {
                case "getCookie":
                    let header = await cookieHeader(for: url)
                    guard header.utf8.count <= 48 * 1024 else { return failure }
                    result["cookie"] = .string(header)
                case "setCookie":
                    guard let cookie = values["cookie"]?.stringValue else { return failure }
                    try await setCookie(cookie, for: url)
                default: return failure
                }
            }
            try Task.checkCancellation()
            return .object(result)
        } catch { return failure }
    }
}
