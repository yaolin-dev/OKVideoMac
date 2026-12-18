import AppKit
import WebKit

/// Shared by provider configuration pages and declared web home pages.
/// Links requesting another window stay in the owned browser and its profile.
@MainActor
final class ProviderWebUIController: NSObject, WKUIDelegate {
    private let isActive: () -> Bool
    private var closed = false
    private var prompts: [UUID: (NSAlert, (NSApplication.ModalResponse) -> Void)] = [:]
    init(isActive: @escaping () -> Bool) { self.isActive = isActive }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard !closed, isActive(), navigationAction.targetFrame == nil,
              let url = navigationAction.request.url, NodeProviderWebSession.allowsNavigation(url) else { return nil }
        // Reuse the request WebKit provides instead of rebuilding a GET.
        webView.load(navigationAction.request)
        return nil
    }

    func close() {
        closed = true
        for (alert, finish) in Array(prompts.values) {
            alert.window.sheetParent?.endSheet(alert.window, returnCode: .cancel)
            finish(.cancel)
        }
        prompts.removeAll()
    }

    private func prompt(_ alert: NSAlert, webView: WKWebView,
                        completion: @escaping (NSApplication.ModalResponse) -> Void) {
        guard !closed, isActive(), let window = webView.window, prompts.count < 4 else {
            completion(.cancel); return
        }
        let id = UUID()
        var finished = false
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard !finished else { return }
            finished = true
            self?.prompts.removeValue(forKey: id)
            completion(self?.closed == false && self?.isActive() == true ? response : .cancel)
        }
        prompts[id] = (alert, finish)
        alert.beginSheetModal(for: window, completionHandler: finish)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = String(message.prefix(8192))
        alert.addButton(withTitle: L10n.string("common.ok", fallback: "OK"))
        prompt(alert, webView: webView) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = String(message.prefix(8192))
        alert.addButton(withTitle: L10n.string("common.ok", fallback: "OK"))
        alert.addButton(withTitle: L10n.string("common.cancel", fallback: "Cancel"))
        prompt(alert, webView: webView) { completionHandler($0 == .alertFirstButtonReturn) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt message: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = String(message.prefix(8192))
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        input.stringValue = String((defaultText ?? "").prefix(8192))
        alert.accessoryView = input
        alert.addButton(withTitle: L10n.string("common.ok", fallback: "OK"))
        alert.addButton(withTitle: L10n.string("common.cancel", fallback: "Cancel"))
        prompt(alert, webView: webView) { completionHandler($0 == .alertFirstButtonReturn ? input.stringValue : nil) }
    }
}
