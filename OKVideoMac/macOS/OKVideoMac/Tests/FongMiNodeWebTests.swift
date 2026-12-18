import Foundation
import Network
import OKVideoCore
import SwiftUI
import WebKit
import XCTest
@testable import OKVideoMac

@MainActor
final class FongMiNodeWebTests: XCTestCase {
    func testWebRequestUsesCompleteChangedGroupOnExactOrigin() throws {
        let request = try NodeProviderWebRequest(.object(["url": .string("https://login.example.test/start"),
            "mode": .string("view"), "cookie": .array([.object(["keys": .array([.string("auth"), .string("csrf")])])])]))
        XCTAssertEqual(request.mode, .view)
        let initial = request.contract.snapshot(headers: [request.url: "auth=old; csrf=stable"])
        XCTAssertFalse(request.isComplete(page: request.url, initial: initial, headers: [request.url: "auth=old; csrf=stable"]))
        XCTAssertFalse(request.isComplete(page: request.url, initial: initial, headers: [request.url: "auth=new"]))
        XCTAssertTrue(request.isComplete(page: request.url, initial: initial, headers: [request.url: "auth=a=b; csrf=stable"]))
        for raw in ["http://login.example.test/start", "https://login.example.test:444/start", "https://else.example.test/start"] {
            XCTAssertFalse(request.isComplete(page: URL(string: raw), initial: initial, headers: [request.url: "auth=new; csrf=stable"]))
        }
        for json in [#"{"url":"file:///tmp/page"}"#, #"{"url":"https://u:p@example.test"}"#,
                     #"{"url":"https://example.test","mode":"external"}"#,
                     #"{"url":"https://example.test","cookie":[{"keys":[]}] }"#,
                     #"{"url":"https://example.test","cookie":[{"keys":["bad;name"]}] }"#] {
            XCTAssertThrowsError(try NodeProviderWebRequest(JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))))
        }
        for raw in ["file:///tmp/page", "javascript:alert(1)", "customapp://authorize", "about:settings"] {
            XCTAssertFalse(NodeProviderWebSession.allowsNavigation(URL(string: raw)!))
        }
        XCTAssertTrue(NodeProviderWebSession.allowsNavigation(URL(string: "https://other.example.test/oauth")!))
    }

    func testActualWebPageSharesOnlyOwnedCookiesAndCompletesOnce() async throws {
        let server = try NodeWebFixtureServer()
        let origin = try await server.start()
        defer { server.close() }
        let profile = try NodeWebProfile.profile(key: NodeWebProfile.storageKey([UUID().uuidString]))
        try await profile.setCookie("native=seed; HttpOnly; Path=/", for: origin)
        try await profile.setCookie("auth=old; HttpOnly; Path=/", for: origin)
        let request = try NodeProviderWebRequest(.object(["url": .string(origin.appendingPathComponent("start").absoluteString),
            "cookie": .array([.object(["keys": .array([.string("auth"), .string("client")])])])]))
        let config = WKWebViewConfiguration()
        config.websiteDataStore = profile.dataStore
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        var completions = 0
        let session = NodeProviderWebSession(profile: profile, request: request) { completions += 1 }
        defer { session.close(); view.stopLoading() }
        await session.load(request.url, in: view)
        try await waitForPage(view, path: "/start")
        let received = try await view.evaluateJavaScript("window.fixtureCookie") as? String
        XCTAssertTrue(received?.contains("native=seed") == true)
        XCTAssertEqual(completions, 0)
        await session.load(origin.appendingPathComponent("login"), in: view)
        try await waitForPage(view, path: "/login")
        for _ in 0..<30 where completions == 0 { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertEqual(completions, 1)
        let cookie = await profile.cookieHeader(for: origin)
        XCTAssertTrue(cookie.contains("auth=new"))
        XCTAssertTrue(cookie.contains("client=ready"))
        let scriptCookie = try await view.evaluateJavaScript("document.cookie") as? String
        XCTAssertFalse(scriptCookie?.contains("auth=") == true)
        let actualUA = try await view.evaluateJavaScript("window.fixtureUA") as? String
        let hostUA = try await profile.userAgent()
        XCTAssertEqual(actualUA, hostUA)
        await session.checkCompletion(page: view.url)
        XCTAssertEqual(completions, 1)

        var staleCompletions = 0
        let stale = NodeProviderWebSession(profile: profile, request: request) { staleCompletions += 1 }
        await stale.load(request.url, in: view)
        stale.close()
        try await profile.setCookie("auth=late; HttpOnly; Path=/", for: origin)
        await stale.checkCompletion(page: request.url)
        XCTAssertEqual(staleCompletions, 0)
    }

    func testClosingOwnedWebViewResolvesJavaScriptPrompts() async throws {
        for (script, expected) in [("confirm('OKVideo fixture confirm')", "false"),
                                   ("prompt('OKVideo fixture input','value')", "null"),
                                   ("alert('OKVideo fixture alert'); 'done'", "done")] {
            let profile = try NodeWebProfile.profile(key: NodeWebProfile.storageKey([UUID().uuidString]))
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = profile.dataStore
            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: configuration)
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.title = "OKVideo Node web compatibility fixture"
            window.contentView = view
            let coordinator = NodeConfigurationWebView.Coordinator(origin: URL(string: "https://fixture.invalid/")!,
                preferredProviderID: nil, pageState: .constant(.ready))
            coordinator.session = NodeProviderWebSession(profile: profile, request: nil) {}
            view.uiDelegate = coordinator.webUI
            view.loadHTMLString("<html><body>OKVideo fixture</body></html>", baseURL: nil)
            for _ in 0..<40 {
                if (try? await view.evaluateJavaScript("document.readyState")) as? String == "complete" { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            let answer = Task { try await view.evaluateJavaScript(script) }
            for _ in 0..<40 where window.sheets.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
            XCTAssertFalse(window.sheets.isEmpty)
            coordinator.dispose()
            let value = try await answer.value
            if expected == "false" { XCTAssertEqual(value as? Bool, false) }
            else if expected == "null" { XCTAssertTrue(value is NSNull) }
            else { XCTAssertEqual(value as? String, expected) }
            coordinator.dispose()
            view.uiDelegate = nil
            view.stopLoading()
            window.orderOut(nil)
        }
    }

    private func waitForPage(_ view: WKWebView, path: String) async throws {
        for _ in 0..<60 {
            if view.url?.path == path,
               (try? await view.evaluateJavaScript("window.fixtureReady === true")) as? Bool == true { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("Local Node web fixture did not load \(path)")
    }

    func testCookieStoresAreIsolatedAndPreserveAttributes() async throws {
        let first = try NodeWebProfile.profile(key: NodeWebProfile.storageKey([UUID().uuidString]))
        let second = try NodeWebProfile.profile(key: NodeWebProfile.storageKey([UUID().uuidString]))
        let url = URL(string: "https://login.example.test/account/start")!
        try await first.setCookie("session=a=b; Path=/account; HttpOnly; Secure; SameSite=Lax; Max-Age=600", for: url)
        let value = await first.cookieHeader(for: url)
        XCTAssertEqual(value, "session=a=b")
        let other = await second.cookieHeader(for: url)
        XCTAssertEqual(other, "")
        let cookies = await first.cookies(for: url)
        let cookie = try XCTUnwrap(cookies.first)
        XCTAssertTrue(cookie.isHTTPOnly)
        XCTAssertTrue(cookie.isSecure)
        XCTAssertEqual(cookie.path, "/account")
        XCTAssertEqual(cookie.sameSitePolicy?.rawValue.lowercased(), "lax")
        XCTAssertEqual(try XCTUnwrap(cookie.expiresDate).timeIntervalSinceNow, 600, accuracy: 10)
        for raw in ["http://login.example.test/account", "https://login.example.test/accounting", "https://sub.login.example.test/account"] {
            let absent = await first.cookieHeader(for: URL(string: raw)!)
            XCTAssertEqual(absent, "", raw)
        }
        try await first.setCookie("session=deleted; Path=/account; Secure; Max-Age=0", for: url)
        let deleted = await first.cookieHeader(for: url)
        XCTAssertEqual(deleted, "")
    }

    func testDomainCookiesAndRejectedWrites() async throws {
        let profile = try NodeWebProfile.profile(key: NodeWebProfile.storageKey([UUID().uuidString]))
        let url = URL(string: "https://login.example.test/")!
        try await profile.setCookie("shared=yes; Domain=example.test; Path=/; Secure", for: url)
        let header = await profile.cookieHeader(for: URL(string: "https://sub.example.test/")!)
        XCTAssertEqual(header, "shared=yes")
        for raw in ["bad=x; Domain=unrelated.test", "bad=x; Partitioned; Secure", "__Host-bad=x; Secure", "broken", "x=y\r\nInjected: true"] {
            do { try await profile.setCookie(raw, for: url); XCTFail(raw) } catch {}
        }
        do { try await profile.setCookie("secure=no; Secure", for: URL(string: "http://login.example.test/")!); XCTFail() } catch {}
        let unchanged = await profile.cookieHeader(for: url)
        XCTAssertEqual(unchanged, "shared=yes")
    }

    func testNativeHostRepliesUseFongMiEnvelopeAndActualWebKitUA() async throws {
        let profile = try NodeWebProfile.profile(key: NodeWebProfile.storageKey([UUID().uuidString]))
        let reply = await profile.respond(action: "getUserAgent", options: .object([:]))
        let object = try XCTUnwrap(reply.objectValue)
        XCTAssertEqual(object["success"], .bool(true))
        XCTAssertEqual(object["code"], .integer(0))
        XCTAssertTrue(object["ua"]?.stringValue?.contains("AppleWebKit") == true)
        for raw in ["javascript:alert(1)", "file:///etc/passwd", "https://user:pass@example.test/"] {
            let failed = await profile.respond(action: "getCookie", options: .object(["url": .string(raw)]))
            XCTAssertEqual(failed.objectValue?["success"], .bool(false))
            XCTAssertEqual(failed.objectValue?["code"], .integer(-1))
        }
        XCTAssertThrowsError(try NodeWebProfile.profile(key: "default"))
        XCTAssertThrowsError(try NodeWebProfile.profile(key: String(repeating: "0", count: 64)))
    }
}

private final class NodeWebFixtureServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "OKVideo.NodeWebFixture")
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }
    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(self.listener.port!.rawValue)")!)
                case .failed(let error):
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                connection.start(queue: self.queue)
                self.read(connection, bytes: Data())
            }
            listener.start(queue: queue)
        }
    }
    private func read(_ connection: NWConnection, bytes: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] next, _, complete, error in
            let bytes = bytes + (next ?? Data())
            guard error == nil, bytes.count <= 65536 else { connection.cancel(); return }
            guard bytes.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if complete { connection.cancel() } else { self?.read(connection, bytes: bytes) }
                return
            }
            let lines = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\r\n")
            func header(_ name: String) -> String {
                let line = lines.first { $0.lowercased().hasPrefix(name.lowercased() + ":") } ?? ""
                return line.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            }
            func json(_ value: String) -> String { String(decoding: try! JSONEncoder().encode(value), as: UTF8.self) }
            let login = lines.first?.hasPrefix("GET /login ") == true
            let body = Data("<html><body>OKVideo Node web fixture<script>window.fixtureCookie=\(json(header("Cookie")));window.fixtureUA=\(json(header("User-Agent")));\(login ? "document.cookie='client=ready; Path=/';" : "")window.fixtureReady=true;</script></body></html>".utf8)
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nCache-Control: no-store\r\n\(login ? "Set-Cookie: auth=new; HttpOnly; Path=/\r\n" : "")Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(response.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
    func close() { listener.cancel() }
}
