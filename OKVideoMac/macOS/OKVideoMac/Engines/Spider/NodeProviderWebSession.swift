import Foundation
import OKVideoCore
import WebKit

@MainActor
final class NodeProviderWebSession {
    let profile: NodeWebProfile
    let request: NodeProviderWebRequest?
    private(set) var active = true
    private(set) var completed = false
    private var initial: ProviderWebRequest.CookieSnapshot?
    private var pollTask: Task<Void, Never>?
    private let onCompleted: () -> Void

    init(profile: NodeWebProfile, request: NodeProviderWebRequest?, onCompleted: @escaping () -> Void) {
        self.profile = profile
        self.request = request
        self.onCompleted = onCompleted
    }

    func load(_ url: URL, in webView: WKWebView) async {
        guard active else { return }
        if initial == nil, let request {
            let snapshot = await request.contract.snapshot(headers: request.headers(in: profile))
            guard active, !Task.isCancelled else { return }
            if initial == nil { initial = snapshot }
        }
        guard active, !Task.isCancelled else { return }
        webView.load(URLRequest(url: url))
        guard let request, !request.groups.isEmpty, pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self, weak webView] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
                guard let self, let webView, self.active, !self.completed else { return }
                let page = webView.url
                await self.checkCompletion(page: page, stillCurrent: { [weak webView] in webView?.url == page })
            }
        }
    }

    func checkCompletion(page: URL?, stillCurrent: () -> Bool = { true }) async {
        guard active, !completed, let request, let initial else { return }
        let values = await request.headers(in: profile)
        guard active, !completed, !Task.isCancelled, stillCurrent(),
              request.isComplete(page: page, initial: initial, headers: values) else { return }
        completed = true
        onCompleted()
    }

    func close() {
        active = false
        pollTask?.cancel()
        pollTask = nil
    }

    nonisolated static func allowsNavigation(_ url: URL) -> Bool {
        NodeWebProfile.httpURL(url.absoluteString) != nil
            || ["about:blank", "about:srcdoc"].contains(url.absoluteString)
    }
}
