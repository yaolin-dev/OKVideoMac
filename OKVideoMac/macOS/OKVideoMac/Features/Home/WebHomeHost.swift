import AppKit
import Foundation
import OKVideoCore
import SwiftUI
@preconcurrency import WebKit

/// The optional homePage contract belongs to the WebHomeTV extension. It is
/// independent of a site's Spider class and does not imply a working Spider.
struct WebHomeDescriptor: Equatable {
    let configurationID: UUID
    let site: SiteConfiguration
    let url: URL
    let configurationURL: URL?
    let revision: String
    var identity: String { NodeWebProfile.storageKey([configurationID.uuidString, site.key, url.absoluteString, revision]) }
    var profileKey: String { NodeWebProfile.storageKey(["web-home", configurationID.uuidString, site.key, Self.origin(url)]) }

    init?(configurationID: UUID, site: SiteConfiguration, baseURL: URL?, revision: String) {
        guard let raw = site.extra["homePage"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, let resolved = URL(string: raw, relativeTo: baseURL)?.absoluteURL,
              NodeWebProfile.httpURL(resolved.absoluteString) != nil else { return nil }
        self.configurationID = configurationID; self.site = site; url = resolved
        configurationURL = baseURL; self.revision = revision
    }
    static func origin(_ url: URL) -> String {
        "\(url.scheme?.lowercased() ?? "")://\(url.host?.lowercased() ?? ""):\(url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80))"
    }
}

enum WebHomeLoadState: Equatable {
    case idle, loading, normalizing, ready, failed(WebHomeFailure)

    var isLoading: Bool { self == .loading || self == .normalizing }
    var failure: WebHomeFailure? {
        if case .failed(let failure) = self { return failure }
        return nil
    }
}

enum WebHomeDocumentError: Error {
    case invalidEncoding, notHTML, foreignOrigin, navigationUnavailable
}

struct WebHomeFailure: Equatable {
    enum Stage: String { case navigation = "网页导航", response = "服务器响应", fetch = "获取网页内容", document = "检查网页内容", render = "显示网页" }
    let message: String
    let detail: String

    init(_ error: Error, stage: Stage) {
        let ns = error as NSError
        let allowedDomains = [NSURLErrorDomain, NSCocoaErrorDomain, WKErrorDomain, "WebKitErrorDomain"]
        var code = "\(allowedDomains.contains(ns.domain) ? ns.domain : "WebHomeError") / \(ns.code)"
        if let http = error as? HTTPClientError {
            switch http {
            case .statusCode(let status): message = "网页服务器返回 HTTP \(status)，请重试或检查站点。"; code = "HTTP \(status)"
            case .timeout: message = "网页请求超时，请重试。"; code = "timeout"
            case .responseTooLarge: message = "网页内容超过允许的大小，无法加载。"; code = "responseTooLarge"
            case .tooManyRedirects: message = "网页跳转次数过多，无法完成加载。"; code = "tooManyRedirects"
            case .redirectRejected: message = "网页跳转到了不允许的地址。"; code = "redirectRejected"
            case .invalidResponse: message = "网页服务器返回了无效响应。"; code = "invalidResponse"
            case .invalidScheme: message = "网页地址使用了不支持的协议。"; code = "invalidScheme"
            case .transport: message = "网页网络传输失败，请检查连接后重试。"; code = "transport"
            case .cancelled: message = "网页请求已取消。"; code = "cancelled"
            }
        } else if let document = error as? WebHomeDocumentError {
            switch document {
            case .invalidEncoding: message = "网页内容不是有效的 UTF-8 文本。"; code = "invalidEncoding"
            case .notHTML: message = "服务器返回的内容不是 HTML 网页。"; code = "notHTML"
            case .foreignOrigin: message = "网页跳转到其他站点，无法安全启用原页面的应用接口。"; code = "foreignOrigin"
            case .navigationUnavailable: message = "网页浏览器未能开始加载，请重试。"; code = "navigationUnavailable"
            }
        } else if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut: message = "网页请求超时，请重试。"
            case NSURLErrorNotConnectedToInternet: message = "网络未连接，无法打开网页。"
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: message = "无法解析网页服务器地址。"
            case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost: message = "无法连接网页服务器，或连接已中断。"
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid: message = "网页安全连接失败，请检查服务器证书和网络。"
            default: message = "网页网络请求失败，请展开诊断详情。"
            }
        } else if ns.domain == "WebKitErrorDomain", ns.code == 102 {
            message = "网页导航被中断，请重试。"
        } else {
            message = "网页加载失败，请展开诊断详情。"
        }
        // Error descriptions/userInfo can contain URLs, cookies and response data.
        // Only typed causes and allowlisted error domains belong in this UI.
        detail = "阶段：\(stage.rawValue)\n错误代码：\(code)\n原因：\(message)"
    }
}

@MainActor
final class WebHomeSession: NSObject, ObservableObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKURLSchemeHandler {
    let descriptor: WebHomeDescriptor
    let profile: NodeWebProfile
    let httpClient: HTTPClient
    private let defaults: UserDefaults
    private let action: (String, [String: Any]) async throws -> Any
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var resourceTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var viewportUpdateScheduled = false
    private lazy var webUI = ProviderWebUIController { [weak self] in self?.active == true }
    @Published private(set) var pageZoom: Double
    private static let zoomKey = "web-home.pageZoom"
    @Published private(set) var chromeMode = "normal"
    private var pageTask: Task<Void, Never>?
    private var pageTaskID: UUID?
    private var loadGeneration = UUID()
    private var currentNavigation: WKNavigation?
    private var interruptedNavigation: WKNavigation?
    private let navigationOwners = NSMapTable<WKNavigation, NSUUID>.weakToStrongObjects()
    private var backObservation: NSKeyValueObservation?
    private var normalizedPage = false
    private var active = true
    private var documentGeneration = UUID()
    private weak var webView: WKWebView?
    @Published private(set) var loadState: WebHomeLoadState = .idle
    var failure: String? { loadState.failure?.message }
    var loading: Bool { loadState.isLoading }
    @Published private(set) var canGoBack = false
    var hasCustomChrome: Bool { chromeMode != "normal" }

    init(descriptor: WebHomeDescriptor, httpClient: HTTPClient = URLSessionHTTPClient.isolatedEphemeral(),
         defaults: UserDefaults = .standard, action: @escaping (String, [String: Any]) async throws -> Any) throws {
        self.descriptor = descriptor; self.httpClient = httpClient; self.defaults = defaults; self.action = action
        let savedZoom = defaults.double(forKey: Self.zoomKey)
        pageZoom = savedZoom.isFinite && (0.5...1.5).contains(savedZoom) ? savedZoom : 0.8
        profile = try NodeWebProfile.profile(key: descriptor.profileKey)
    }

    func makeWebView() -> WKWebView {
        if let webView { return webView }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = profile.dataStore
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "webHome")
        configuration.userContentController.addUserScript(WKUserScript(source: Self.sdk, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.setURLSchemeHandler(self, forURLScheme: "okwebhome-resource")
        let view = WebHomeWebView(frame: .zero, configuration: configuration)
        view.pageZoom = pageZoom
        view.viewportDidChange = { [weak self] in self?.scheduleViewportUpdate() }
        view.navigationDelegate = self; view.uiDelegate = webUI; webView = view
        backObservation = view.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
            let value = view.canGoBack
            Task { @MainActor [weak self] in self?.canGoBack = value }
        }
        return view
    }
    func load() {
        guard active, let webView else { return }
        beginLoad()
        loadState = .loading
        var request = URLRequest(url: descriptor.url)
        for (key, value) in descriptor.site.header { request.setValue(value, forHTTPHeaderField: key) }
        track(webView.load(request))
    }
    private func beginLoad() {
        loadGeneration = UUID()
        pageTask?.cancel(); pageTask = nil; pageTaskID = nil
        currentNavigation = nil; interruptedNavigation = nil; normalizedPage = false
        cancelRequests()
    }
    private func track(_ navigation: WKNavigation?) {
        guard let navigation else {
            loadState = .failed(WebHomeFailure(WebHomeDocumentError.navigationUnavailable, stage: .navigation))
            return
        }
        currentNavigation = navigation
        navigationOwners.setObject(loadGeneration as NSUUID, forKey: navigation)
    }
    private func owns(_ navigation: WKNavigation) -> Bool {
        navigationOwners.object(forKey: navigation) == loadGeneration as NSUUID
    }
    func loadIfNeeded() {
        guard active, currentNavigation == nil, loadState == .idle else { return }
        load()
    }
    func close() {
        guard active else { return }
        active = false; beginLoad()
        // Teardown can run inside a SwiftUI update. Release work synchronously,
        // but publish state only after that update has relinquished its access.
        Task { @MainActor [weak self] in self?.loadState = .idle }
        webUI.close(); backObservation?.invalidate(); backObservation = nil; webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "webHome", contentWorld: .page)
        webView?.navigationDelegate = nil; webView?.uiDelegate = nil
    }
    private func cancelRequests() {
        documentGeneration = UUID()
        tasks.values.forEach { $0.cancel() }; tasks.removeAll()
        resourceTasks.values.forEach { $0.cancel() }; resourceTasks.removeAll()
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        let origin = message.frameInfo.securityOrigin
        let expected = descriptor.url
        guard active, message.frameInfo.isMainFrame,
              origin.protocol.lowercased() == expected.scheme?.lowercased(),
              origin.host.lowercased() == expected.host?.lowercased(),
              (origin.port == 0 ? (origin.protocol == "https" ? 443 : 80) : origin.port)
                == (expected.port ?? (expected.scheme == "https" ? 443 : 80)),
              let body = message.body as? [String: Any], let method = body["method"] as? String,
              let payload = body["payload"] as? [String: Any],
              let size = try? JSONSerialization.data(withJSONObject: body).count, size <= 256 * 1024,
              tasks.count < 16 else { replyHandler(nil, "Web home request is not authorized or exceeds its limit"); return }
        let id = UUID(), generation = documentGeneration
        tasks[id] = Task { @MainActor [weak self] in
            guard let self else { replyHandler(nil, "Web home closed"); return }
            defer { self.tasks[id] = nil }
            do {
                let result = try await self.invoke(method, payload)
                try Task.checkCancellation()
                guard self.active, self.documentGeneration == generation else { throw CancellationError() }
                replyHandler(result, nil)
            } catch { replyHandler(nil, String(LogRedactor.text(error.localizedDescription).prefix(1024))) }
        }
    }

    func invoke(_ method: String, _ payload: [String: Any]) async throws -> Any {
        guard active else { throw CancellationError() }
        switch method {
        case "site.info": return ["key": descriptor.site.key, "name": descriptor.site.name,
            "type": descriptor.site.type, "homePage": descriptor.url.absoluteString,
            "header": descriptor.site.header, "chromeMode": chromeMode, "webHomeChrome": [:]] as [String: Any]
        case "config.info": return ["id": descriptor.configurationID.uuidString, "url": descriptor.configurationURL?.absoluteString ?? "", "desc": "", "driveCheck": false]
        case "device.info": return ["platform": "macOS", "mode": "browser", "isMobile": false, "isLeanback": false, "name": "OKVideoMac"]
        case "ext.info": return ["enabled": false, "matched": 0, "ready": 0]
        case "cache.get", "cache.set", "cache.del":
            guard let key = payload["key"] as? String, !key.isEmpty, key.utf8.count <= 1024 else { throw invalid("cache key") }
            let rule = payload["rule"] as? String ?? ""
            guard rule.utf8.count <= 1024 else { throw invalid("cache rule") }
            let storeKey = "web-home-cache." + descriptor.profileKey
            let itemKey = NodeWebProfile.storageKey([rule, key])
            var values = defaults.dictionary(forKey: storeKey) as? [String: String] ?? [:]
            if method == "cache.get" { return values[itemKey] ?? "" }
            if method == "cache.del" { values[itemKey] = nil }
            else {
                guard let value = payload["value"] as? String, value.utf8.count <= 1024 * 1024 else { throw invalid("cache value") }
                values[itemKey] = value
                guard values.count <= 128, values.reduce(0, { $0 + $1.value.utf8.count }) <= 4 * 1024 * 1024 else { throw invalid("cache capacity") }
            }
            defaults.set(values, forKey: storeKey); return [String: String]()
        case "net.request":
            do {
                let response = try await request(payload)
                let kind = payload["responseType"] as? String ?? "text"
                let body: Any
                if kind == "base64" { body = response.body.base64EncodedString() }
                else if kind == "json" { body = try JSONSerialization.jsonObject(with: response.body, options: .fragmentsAllowed) }
                else { body = String(data: response.body, encoding: .utf8) ?? String(decoding: response.body, as: UTF8.self) }
                return ["ok": (200..<300).contains(response.statusCode), "status": response.statusCode,
                    "url": response.url.absoluteString, "headers": response.headers.dictionary,
                    "cookies": NodeWebProfile.responseCookies(response.headers["Set-Cookie"]), "body": body]
            } catch {
                try Task.checkCancellation()
                return ["ok": false, "status": 0, "body": "", "error": String(LogRedactor.text(error.localizedDescription).prefix(1024))]
            }
        case "navigation.reload": load(); return [String: String]()
        case "navigation.back": goBack(); return [String: String]()
        case "ui.setToolbar":
            guard let visible = payload["visible"] as? Bool else { throw invalid("toolbar visibility") }
            chromeMode = visible ? "normal" : "immersive"
            publishViewport(); return viewport()
        case "ui.setChrome":
            guard let mode = payload["mode"] as? String,
                  ["normal", "edge", "immersive", "tv-normal", "tv-full", "browser"].contains(mode) else { throw invalid("chrome mode") }
            chromeMode = mode
            publishViewport(); return viewport()
        case "ui.restoreChrome":
            restoreChrome(); return viewport()
        case "ui.getViewport": return viewport()
        default: return try await action(method, payload)
        }
    }

    func goBack() {
        guard active else { return }
        if let webView, webView.canGoBack {
            beginLoad(); loadState = .ready // Same-document history need not start a load.
            track(webView.goBack())
        } else { restoreChrome() }
    }

    func restoreChrome() {
        chromeMode = "normal"
        publishViewport()
    }

    func setPageZoom(_ value: Double) {
        guard active, value.isFinite, (0.5...1.5).contains(value) else { return }
        pageZoom = value
        defaults.set(value, forKey: Self.zoomKey)
        webView?.pageZoom = value
        scheduleViewportUpdate()
    }

    private func viewport() -> [String: Any] {
        ["width": Double(webView?.bounds.width ?? 0) / pageZoom, "height": Double(webView?.bounds.height ?? 0) / pageZoom,
         "density": Double(webView?.window?.backingScaleFactor ?? 1),
         "safeTop": 0, "safeRight": 0, "safeBottom": 0, "safeLeft": 0,
         "safeBottomMax": 0, "gestureLeft": 0, "gestureRight": 0, "gestureBottom": 0,
         "statusBarHeight": 0, "navigationBarHeight": 0, "keyboardBottom": 0,
         "chromeMode": chromeMode, "toolbarVisible": webView?.window?.toolbar?.isVisible ?? true,
         "systemBarsHidden": false]
    }
    private func scheduleViewportUpdate() {
        guard active, !viewportUpdateScheduled else { return }
        viewportUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.viewportUpdateScheduled = false
            self.publishViewport()
        }
    }
    private func publishViewport() {
        guard active, let view = webView, view.bounds.width > 0, view.bounds.height > 0,
              let data = try? JSONSerialization.data(withJSONObject: viewport()),
              let json = String(data: data, encoding: .utf8) else { return }
        // Page zoom changes the number of CSS pixels in native bounds. Retina
        // density stays unchanged in WKWebView; native navigation keeps its size.
        view.evaluateJavaScript("""
        (()=>{const v=\(json),s=document.documentElement?.style;if(!s)return;
        const fields={'web-width':'width','web-height':'height','safe-top':'safeTop','safe-right':'safeRight','safe-bottom':'safeBottom','safe-left':'safeLeft','safe-bottom-max':'safeBottomMax','gesture-left':'gestureLeft','gesture-right':'gestureRight','gesture-bottom':'gestureBottom','status-bar-height':'statusBarHeight','navigation-bar-height':'navigationBarHeight','keyboard-bottom':'keyboardBottom'};
        for(const [name,key] of Object.entries(fields))s.setProperty('--fm-'+name,v[key]+'px');
        s.setProperty('--fm-chrome-mode',v.chromeMode);s.setProperty('--fm-system-bars-hidden','0');
        window.__fmViewport=v;window.dispatchEvent(new CustomEvent('fmviewport',{detail:v}));})();
        """, completionHandler: nil)
    }

    func request(_ payload: [String: Any]) async throws -> HTTPResponse {
        guard active, let raw = payload["url"] as? String, let url = NodeWebProfile.httpURL(raw),
              let method = HTTPMethod(rawValue: (payload["method"] as? String ?? "GET").uppercased()) else { throw invalid("HTTP request") }
        var headers = try Self.headers(payload["headers"])
        if headers["User-Agent"] == nil { headers["User-Agent"] = try await profile.userAgent() }
        let include = payload["credentials"] as? String == "include"
        let body = (payload["body"] as? String)?.data(using: .utf8)
        guard (body?.count ?? 0) <= 1024 * 1024 else { throw invalid("HTTP body") }
        let requestedTimeout = (payload["timeout"] as? NSNumber)?.doubleValue ?? 20
        guard requestedTimeout.isFinite else { throw invalid("HTTP timeout") }
        let timeout = min(30, max(1, requestedTimeout))
        try Task.checkCancellation()
        guard active else { throw CancellationError() }
        let response = try await profile.send(HTTPRequest(url: url, method: method, headers: headers,
            body: method == .get || method == .head ? nil : body, timeout: timeout, totalTimeout: timeout,
            maximumResponseBytes: 8 * 1024 * 1024, maximumRedirects: 4, retryPolicy: .none, allowsNonSuccessfulStatus: true), using: httpClient, includeCookies: include)
        try Task.checkCancellation()
        guard active else { throw CancellationError() }
        return response
    }
    static func headers(_ raw: Any?) throws -> HTTPHeaders {
        guard raw == nil || raw is [String: String] else { throw AppError.spider("Invalid web home headers") }
        let values = raw as? [String: String] ?? [:]
        let token = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        guard values.count <= 64, values.allSatisfy({ !$0.key.isEmpty && $0.key.utf8.count <= 256
            && $0.key.unicodeScalars.allSatisfy(token.contains) && $0.value.utf8.count <= 16 * 1024
            && !$0.value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) }) else {
            throw AppError.spider("Invalid web home headers")
        }
        return HTTPHeaders(values)
    }
    private func invalid(_ field: String) -> Error { AppError.spider("Invalid or unsupported web home \(field)") }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard active, resourceTasks.count < 8, let url = urlSchemeTask.request.url,
              let mainURL = urlSchemeTask.request.mainDocumentURL,
              WebHomeDescriptor.origin(mainURL) == WebHomeDescriptor.origin(descriptor.url),
              webView.url.map(WebHomeDescriptor.origin) == WebHomeDescriptor.origin(descriptor.url),
              let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "request" })?.value,
              encoded.utf8.count < 64 * 1024, let data = encoded.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            urlSchemeTask.didFailWithError(invalid("resource request")); return
        }
        let id = ObjectIdentifier(urlSchemeTask)
        resourceTasks[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.resourceTasks[id] = nil }
            do {
                let response = try await self.request(payload)
                guard !Task.isCancelled, self.resourceTasks[id] != nil else { return }
                guard (200..<300).contains(response.statusCode) else { throw HTTPClientError.statusCode(response.statusCode) }
                urlSchemeTask.didReceive(URLResponse(url: url,
                    mimeType: response.headers["Content-Type"]?.components(separatedBy: ";").first ?? "application/octet-stream",
                    expectedContentLength: response.body.count, textEncodingName: nil))
                urlSchemeTask.didReceive(response.body); urlSchemeTask.didFinish()
            } catch { if !Task.isCancelled, self.resourceTasks[id] != nil { urlSchemeTask.didFailWithError(error) } }
        }
    }
    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        resourceTasks.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, NodeProviderWebSession.allowsNavigation(url) else { decisionHandler(.cancel); return }
        decisionHandler(.allow)
    }
    // A declared web home may be hosted as a raw text asset. Normalize only
    // its main document, after checking the response and HTML signature; API
    // responses and arbitrary navigations retain WebKit's normal MIME handling.
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard active, navigationResponse.isForMainFrame,
              let navigation = currentNavigation, owns(navigation) else {
            decisionHandler(.allow); return
        }
        let response = navigationResponse.response
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            // Set ownership before cancelling: WebKit can deliver the policy
            // interruption before the replacement/terminal state is processed.
            interruptedNavigation = navigation
            loadState = .failed(WebHomeFailure(HTTPClientError.statusCode(http.statusCode), stage: .response))
            decisionHandler(.cancel); return
        }
        let mime = response.mimeType?.lowercased() ?? ""
        guard !normalizedPage, let url = response.url,
              WebHomeDescriptor.origin(url) == WebHomeDescriptor.origin(descriptor.url),
              url.path == descriptor.url.path,
              ["", "text/plain", "application/octet-stream"].contains(mime) else {
            decisionHandler(.allow); return
        }
        normalizedPage = true
        interruptedNavigation = navigation
        loadState = .normalizing
        let generation = loadGeneration, taskID = UUID()
        pageTaskID = taskID
        decisionHandler(.cancel)
        pageTask = Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            defer {
                if self.pageTaskID == taskID { self.pageTask = nil; self.pageTaskID = nil }
            }
            var stage = WebHomeFailure.Stage.fetch
            do {
                let result = try await self.request(["url": url.absoluteString,
                    "headers": self.descriptor.site.header, "credentials": "include"])
                try Task.checkCancellation()
                guard self.active, self.loadGeneration == generation, self.pageTaskID == taskID else { return }
                stage = .response
                guard (200..<300).contains(result.statusCode) else { throw HTTPClientError.statusCode(result.statusCode) }
                // A redirect must not acquire the original page's native privileges.
                guard WebHomeDescriptor.origin(result.url) == WebHomeDescriptor.origin(self.descriptor.url) else {
                    throw WebHomeDocumentError.foreignOrigin
                }
                stage = .document
                let html = try Self.normalizedHTML(result)
                self.loadState = .loading
                // Simulated responses preserve real history and the checked origin.
                self.track(webView.loadSimulatedRequest(URLRequest(url: result.url), responseHTML: html))
            } catch {
                guard !Task.isCancelled, self.active, self.loadGeneration == generation,
                      self.pageTaskID == taskID else { return }
                self.loadState = .failed(WebHomeFailure(error, stage: stage))
            }
        }
    }
    static func normalizedHTML(_ response: HTTPResponse) throws -> String {
        guard let html = String(data: response.body, encoding: .utf8) else {
            throw WebHomeDocumentError.invalidEncoding
        }
        let prefix = html.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}"))).prefix(1024).lowercased()
        guard prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html") || prefix.hasPrefix("<head") else {
            throw WebHomeDocumentError.notHTML
        }
        // The configuration explicitly declares this raw text asset as a web
        // application. Like WebHomeTV's RawAdapter, render it as HTML without
        // inheriting the file host's download-only headers (CSP/nosniff). This
        // path is restricted above to the declared, same-origin main document;
        // normal HTML pages and all subresources keep WebKit's response policy.
        return html
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard active, let navigation else { return }
        if navigationOwners.object(forKey: navigation) != nil {
            guard owns(navigation), currentNavigation === navigation else { return }
        } else {
            // Links and page scripts create navigations without calling load().
            beginLoad(); track(navigation)
        }
        cancelRequests(); loadState = .loading
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard active, let navigation, owns(navigation), currentNavigation === navigation,
              interruptedNavigation !== navigation else { return }
        loadState = .ready; publishViewport()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(navigation, error: error, stage: .navigation)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(navigation, error: error, stage: .render)
    }
    private func failed(_ navigation: WKNavigation?, error: Error, stage: WebHomeFailure.Stage) {
        guard active, let navigation, owns(navigation) else { return }
        let ns = error as NSError
        let policyInterruption = ns.domain == "WebKitErrorDomain" && ns.code == 102
        if interruptedNavigation === navigation,
           policyInterruption || AsyncCancellationPolicy.isCancellation(error) { return }
        guard currentNavigation === navigation else { return }
        pageTask?.cancel(); pageTask = nil; pageTaskID = nil
        loadState = AsyncCancellationPolicy.isCancellation(error) ? .idle : .failed(WebHomeFailure(error, stage: stage))
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard active else { return }
        beginLoad()
        loadState = .failed(WebHomeFailure(NSError(domain: WKErrorDomain,
            code: WKError.Code.webContentProcessTerminated.rawValue), stage: .render))
    }
    static let sdk = #"""
    (()=>{
      const invoke=(method,payload={})=>window.webkit.messageHandlers.webHome.postMessage({method,payload:JSON.parse(JSON.stringify(payload||{}))});
      const call=(name)=>payload=>invoke(name,payload||{});
      const net={request:(url,options)=>invoke('net.request',{...(options||{}),url}),resourceUrl:(url,options)=>'okwebhome-resource://asset/?request='+encodeURIComponent(JSON.stringify({...(options||{}),url}))};
      const player={playUrl:(url,title,options)=>invoke('player.playUrl',{...(options||{}),url,title}),playVod:(siteKey,vodId,title,pic,options)=>invoke('player.playVod',{...(options||{}),siteKey,vodId,title,pic}),playVodInline:call('player.playVodInline'),control:action=>invoke('player.control',{action}),status:call('player.status')};
      const cache={get:(key,rule)=>invoke('cache.get',{key,rule}),set:(key,value,rule)=>invoke('cache.set',{key,value,rule}),del:(key,rule)=>invoke('cache.del',{key,rule})};
      const app={search:(keyword,options)=>invoke('app.search',{...(options||{}),keyword}),openVod:call('app.openVod'),openLive:call('app.openLive'),openKeep:call('app.openKeep'),openSetting:call('app.openSetting'),history:call('app.history')};
      const device={info:call('device.info')},site={info:call('site.info')},config={info:call('config.info')};
      const ui={setToolbar:visible=>invoke('ui.setToolbar',{visible}),setChrome:call('ui.setChrome'),restoreChrome:call('ui.restoreChrome'),getViewport:call('ui.getViewport')};
      const pan={check:items=>invoke('pan.check',{items}),play:call('pan.play')};
      const ext={info:call('ext.info'),log:(message,data)=>invoke('ext.log',{message,data}),toast:message=>invoke('ext.toast',{message})};
      const navigation={back:call('navigation.back'),reload:call('navigation.reload')};
      window.fongmiClient={mode:'browser',isMobile:false,isLeanback:false};
      window.fongmi={invoke,net,player,cache,app,device,site,config,ui,pan,ext,navigation};
      window.fm={req:net.request,res:net.resourceUrl,play:player.playUrl,vod:player.playVod,vodInline:player.playVodInline,ctrl:player.control,stat:player.status,search:app.search,openVod:app.openVod,openLive:app.openLive,openKeep:app.openKeep,openSetting:app.openSetting,history:app.history,cache,device:device.info,site:site.info,config:config.info,ui,pan,check:pan.check,ext,navigation,back:navigation.back,reload:navigation.reload};
      document.documentElement?.classList.add('fm-native');
      window.dispatchEvent(new CustomEvent('fmsdk'));
    })();
    """#
}

/// Publish geometry after AppKit layout, without changing the window toolbar.
private final class WebHomeWebView: WKWebView {
    var viewportDidChange: (() -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow(); viewportDidChange?()
    }
    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        super.setFrameSize(newSize)
        if changed { viewportDidChange?() }
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties(); viewportDidChange?()
    }
}

struct WebHomeHost: View {
    @StateObject private var session: WebHomeSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasPresentedContent: Bool
    let backRequest: UInt64
    init(session: WebHomeSession, backRequest: UInt64 = 0) {
        _session = StateObject(wrappedValue: session); self.backRequest = backRequest
        _hasPresentedContent = State(initialValue: session.loadState == .ready)
    }
    private var showsInitialLoading: Bool {
        !hasPresentedContent && (session.loading || session.loadState == .idle)
    }
    var body: some View {
        VStack(spacing: 0) {
            // The document owns its web viewport, not the desktop window controls.
            // Reuse the same AppKit button used by native detail browsing.
            HStack(spacing: 10) {
                BrowserToolbarBackButton(help: L10n.string("common.back-previous", fallback: "Back to the previous page"), identifier: "webHome.back") {
                    session.goBack()
                }.frame(width: PrimaryToolbarMetrics.iconControlSize, height: PrimaryToolbarMetrics.iconControlSize)
                    .disabled(!session.canGoBack && !session.hasCustomChrome)
                Text("网页首页").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if hasPresentedContent && session.loading {
                    HStack(spacing: 6) {
                        AppActivityIndicator(size: .small)
                        Text(L10n.string("common.loading", fallback: "Loading"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("webHome.refreshing")
                }
                Picker("网页缩放", selection: Binding(get: { session.pageZoom }, set: { session.setPageZoom($0) })) {
                    ForEach([0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5], id: \.self) { zoom in
                        Text("\(Int((zoom * 100).rounded()))%").tag(zoom)
                    }
                }.labelsHidden().frame(width: 82)
                    .help("缩放网页内容；选择 100% 恢复原始大小")
                    .accessibilityIdentifier("webHome.zoom")
                if session.hasCustomChrome {
                    Button("恢复默认视图") { session.restoreChrome() }
                        .accessibilityIdentifier("webHome.restoreToolbar")
                }
            }.padding(.horizontal, 12).frame(height: 40)
            Divider()
            if let failure = session.loadState.failure {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text(failure.message); Button("重试") { session.load() } }
                    ConfigurationDisclosureGroup("诊断详情") {
                        Text(failure.detail).font(.caption).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding().accessibilityIdentifier("webHome.failure")
            }
            // Keep the same WKWebView mounted while the first document loads.
            // Refreshes retain its content and use the compact toolbar activity.
            WebHomeSurface(session: session)
                .accessibilityHidden(showsInitialLoading)
                .overlay {
                    if showsInitialLoading {
                        AppActivityLabel(L10n.string("common.loading", fallback: "Loading"))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(nsColor: .windowBackgroundColor))
                            .accessibilityIdentifier("webHome.loading")
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showsInitialLoading)
        }
        .onChange(of: session.loadState) { state in
            if state == .ready { hasPresentedContent = true }
        }
        .onChange(of: backRequest) { _ in session.goBack() }
    }
}
private struct WebHomeSurface: NSViewRepresentable {
    let session: WebHomeSession
    func makeCoordinator() -> WebHomeSession { session }
    func makeNSView(context: Context) -> WKWebView {
        let view = session.makeWebView()
        Task { @MainActor [weak session] in session?.loadIfNeeded() }
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: WebHomeSession) { coordinator.close() }
}
