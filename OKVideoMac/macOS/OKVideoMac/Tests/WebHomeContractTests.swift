import AppKit
import Combine
import Foundation
import Network
import OKVideoCore
import OKVideoPersistence
import WebKit
import SwiftUI
import XCTest
@testable import OKVideoMac

@MainActor
final class WebHomeContractTests: XCTestCase {
    // Session creation uses the environment's source HTTP policy. XCTest gives
    // each instance a separate database and caches, including in the RootView test.
    private func sessionState() throws -> AppState {
        try AppState(environment: AppEnvironment.live())
    }

    private func descriptor(_ url: URL, id: UUID = UUID(), key: String = "fixture") throws -> WebHomeDescriptor {
        let json = "{\"sites\":[{\"key\":\"\(key)\",\"name\":\"Fixture\",\"type\":3,\"api\":\"csp_Arbitrary\",\"homePage\":\"\(url.absoluteString)\"}]}"
        let site = try ConfigurationParser().parse(Data(json.utf8)).sites[0]
        return try XCTUnwrap(WebHomeDescriptor(configurationID: id, site: site, baseURL: url, revision: "1"))
    }
    func testDesktopIdentityAndViewportFollowWindowResize() async throws {
        let server = try WebHomeFixtureServer(html: "<html><head><meta name='viewport' content='width=device-width,initial-scale=1'></head><body><button>Fixture</button><script>window.viewportEvents=[];addEventListener('fmviewport',e=>viewportEvents.push(e.detail))</script></body></html>")
        let origin = try await server.start(); defer { server.close() }
        let session = try WebHomeSession(descriptor: descriptor(origin)) { _, _ in [:] as [String: String] }
        let view = session.makeWebView()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1080, height: 720), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.toolbar = NSToolbar(identifier: "desktop.fixture")
        window.contentView = NSHostingView(rootView: WebHomeHost(session: session))
        window.orderFront(nil)
        defer { session.close(); window.contentView = nil; window.close() }
        try await waitForPage(view)
        let info = try await view.callAsyncJavaScript("return {client:window.fongmiClient,device:await fm.device()}", arguments: [:], in: nil, contentWorld: .page) as! [String: Any]
        let client = try XCTUnwrap(info["client"] as? [String: Any])
        let device = try XCTUnwrap(info["device"] as? [String: Any])
        XCTAssertEqual(client["mode"] as? String, "browser")
        XCTAssertEqual(device["mode"] as? String, "browser")
        XCTAssertEqual(client["isMobile"] as? Bool, false)
        XCTAssertEqual(client["isLeanback"] as? Bool, false)
        for size in [NSSize(width: 1080, height: 720), NSSize(width: 820, height: 560)] {
            window.setContentSize(size)
            try await Task.sleep(nanoseconds: 200_000_000)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.bounds.width, size.width, accuracy: 1)
            XCTAssertGreaterThan(view.bounds.height, size.height - 150)
            let observed = try await view.callAsyncJavaScript("return {viewport:await fm.ui.getViewport(),last:viewportEvents[viewportEvents.length-1],width:innerWidth,height:innerHeight,cssHeight:getComputedStyle(document.documentElement).getPropertyValue('--fm-web-height')}", arguments: [:], in: nil, contentWorld: .page) as! [String: Any]
            let viewport = try XCTUnwrap(observed["viewport"] as? [String: Any])
            let last = try XCTUnwrap(observed["last"] as? [String: Any])
            XCTAssertEqual((viewport["width"] as? NSNumber)?.doubleValue ?? -1, (observed["width"] as? NSNumber)?.doubleValue ?? -2, accuracy: 1)
            XCTAssertEqual((last["height"] as? NSNumber)?.doubleValue ?? -1, Double(view.bounds.height) / session.pageZoom, accuracy: 1)
            XCTAssertEqual(Double((observed["cssHeight"] as? String ?? "").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "px", with: "")) ?? -1, Double(view.bounds.height) / session.pageZoom, accuracy: 1)
        }
        for mode in ["immersive", "tv-full", "normal", "edge", "browser"] {
            _ = try await session.invoke("ui.setChrome", ["mode": mode])
            XCTAssertEqual(window.toolbar?.isVisible, true, "A web document cannot hide desktop source selection or navigation")
            window.contentView?.layoutSubtreeIfNeeded()
            let frame = view.convert(view.bounds, to: nil)
            XCTAssertLessThanOrEqual(frame.maxY + 40, window.contentLayoutRect.maxY + 1, "Native back row must remain below the titlebar")
        }
        _ = try await session.invoke("ui.setToolbar", ["visible": false])
        XCTAssertEqual(window.toolbar?.isVisible, true)
    }

    func testPageZoomScalesContentAndViewportAndPersistsUserChoice() async throws {
        let name = "web-home-zoom-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let server = try WebHomeFixtureServer(html: "<html><body><button style='width:200px;height:100px'>Fixture</button></body></html>")
        let origin = try await server.start(); defer { server.close() }
        let d = try descriptor(origin)
        let session = try WebHomeSession(descriptor: d, defaults: defaults) { _, _ in [:] as [String: String] }
        let view = session.makeWebView()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 720), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WebHomeHost(session: session)); window.orderFront(nil)
        defer { session.close(); window.contentView = nil; window.close() }
        try await waitForPage(view)
        XCTAssertEqual(view.pageZoom, 0.8)
        let nativeHeight = view.bounds.height
        for zoom in [0.8, 1.0, 1.25] {
            session.setPageZoom(zoom)
            try await Task.sleep(nanoseconds: 200_000_000)
            let observed = try await view.callAsyncJavaScript("const r=document.querySelector('button').getBoundingClientRect();return {viewport:await fm.ui.getViewport(),width:innerWidth,height:innerHeight,density:devicePixelRatio,buttonWidth:r.width,last:window.__fmViewport}", arguments: [:], in: nil, contentWorld: .page) as! [String: Any]
            let viewport = try XCTUnwrap(observed["viewport"] as? [String: Any])
            let last = try XCTUnwrap(observed["last"] as? [String: Any])
            for key in ["width", "height", "density"] {
                XCTAssertEqual((viewport[key] as? NSNumber)?.doubleValue ?? -1, (observed[key] as? NSNumber)?.doubleValue ?? -2, accuracy: 1e-2 + (key == "density" ? 0 : 1))
                XCTAssertEqual((last[key] as? NSNumber)?.doubleValue ?? -1, (viewport[key] as? NSNumber)?.doubleValue ?? -2, accuracy: 0.01)
            }
            XCTAssertEqual(view.bounds.height, nativeHeight, accuracy: 1)
            XCTAssertEqual((observed["buttonWidth"] as? NSNumber)?.doubleValue ?? -1, 200, accuracy: 0.1)
            XCTAssertEqual(view.pageZoom * 200, zoom * 200, accuracy: 0.1)
        }
        session.setPageZoom(1)
        let restored = try WebHomeSession(descriptor: d, defaults: defaults) { _, _ in [:] as [String: String] }
        defer { restored.close() }
        XCTAssertEqual(restored.makeWebView().pageZoom, 1)
        restored.setPageZoom(.nan); restored.setPageZoom(0); restored.setPageZoom(2)
        XCTAssertEqual(restored.pageZoom, 1)
    }

    func testDesktopRootKeepsNavigationAccessibleAcrossWebRoutesAndResize() async throws {
        let server = try WebHomeFixtureServer(), origin = try await server.start(); defer { server.close() }
        let d = try descriptor(origin), state = try sessionState()
        let record = StoredConfiguration(id: d.configurationID, name: "Fixture", sourceKind: .pasted, baseURL: origin, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: d.site), home: SiteHome(categories: [], recommendations: []))
        let host = NSHostingController(rootView: RootView().environmentObject(state).environmentObject(state.navigation))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 780), styleMask: [.titled, .resizable, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.titlebarAppearsTransparent = true; window.toolbarStyle = .unified
        window.contentViewController = host; window.orderFront(nil)
        defer { window.contentViewController = nil; window.close() }
        for _ in 0..<100 where !BrowserKeyboardView.descendants(of: window.contentView).contains(where: { $0 is WKWebView }) { try await Task.sleep(nanoseconds: 20_000_000) }
        let view = try XCTUnwrap(BrowserKeyboardView.descendants(of: window.contentView).compactMap { $0 as? WKWebView }.first)
        try await waitForPage(view)
        for (width, mode) in [(1200.0, "normal"), (960.0, "immersive"), (1200.0, "browser")] {
            window.setContentSize(NSSize(width: width, height: 780))
            _ = try await view.callAsyncJavaScript("history.pushState({},'', '#detail'); await fm.ui.setChrome({mode:mode}); return true", arguments: ["mode": mode], in: nil, contentWorld: .page)
            try await Task.sleep(nanoseconds: 200_000_000)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(window.toolbar?.isVisible, true)
            XCTAssertEqual(window.contentLayoutRect.width, width, accuracy: 1)
            XCTAssertGreaterThanOrEqual(view.bounds.width, width - 300)
            XCTAssertGreaterThanOrEqual(view.bounds.height, 650)
            let button = try XCTUnwrap(BrowserKeyboardView.descendants(of: window.contentView).compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "webHome.back" })
            let rect = button.convert(button.bounds, to: nil)
            XCTAssertTrue(button.isEnabled)
            XCTAssertLessThanOrEqual(rect.maxY, window.contentLayoutRect.maxY + 1)
            XCTAssertGreaterThan(rect.minY, 0)
            XCTAssertLessThanOrEqual(view.convert(view.bounds, to: nil).maxY, rect.minY + 1)
        }
    }

    func testHistorySDKUsesConfigurationScopeAndLatestNavigationRecord() async throws {
        let server = try WebHomeFixtureServer(), url = try await server.start()
        defer { server.close() }
        let d = try descriptor(url), state = try sessionState()
        let record = StoredConfiguration(id: d.configurationID, name: "Fixture", sourceKind: .pasted, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: d.site), home: SiteHome(categories: [], recommendations: []))
        state.watchHistory.replace([
            HistoryRecord(configurationID: UUID(), siteKey: d.site.key, videoID: "foreign", title: "Private other configuration"),
            HistoryRecord(configurationID: d.configurationID, siteKey: d.site.key, videoID: "video", title: "Older", sourceName: "Line A", watchedAt: Date(timeIntervalSince1970: 10)),
            HistoryRecord(configurationID: d.configurationID, siteKey: d.site.key, videoID: "video", title: "Latest", sourceName: "Line B", episodeName: "Episode 2", mediaReference: "secret-media-url", position: 12.345, duration: 100, watchedAt: Date(timeIntervalSince1970: 20)),
            HistoryRecord(configurationID: d.configurationID, siteKey: "deleted", videoID: "absent", title: "Removed provider")
        ])
        state.watchHistory.replace(state.history + (0..<205).map {
            HistoryRecord(configurationID: d.configurationID, siteKey: "deleted-\($0)", videoID: "absent", title: "Removed provider")
        })
        let session = try state.makeWebHomeSession(XCTUnwrap(state.webHomeDescriptor)), view = session.makeWebView()
        defer { session.close() }
        session.load(); try await waitForPage(view)
        let json = try await view.callAsyncJavaScript("return JSON.stringify(await fm.history())", arguments: [:], in: nil, contentWorld: .page) as! String
        let items = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        XCTAssertEqual(items.count, 1); XCTAssertEqual(items.first?["key"] as? String, "fixture@@@video")
        XCTAssertEqual(items.first?["vodName"] as? String, "Latest")
        XCTAssertEqual(items.first?["position"] as? Int, 12345)
        XCTAssertEqual(items.first?["duration"] as? Int, 100000)
        XCTAssertFalse(json.contains("secret-media-url")); XCTAssertFalse(json.contains("Private other configuration"))
    }

    func testPlayerSDKReportsIdleAndRejectsUnavailableOrUnknownControl() async throws {
        let d = try descriptor(URL(string: "https://home.fixture.invalid/")!), state = try sessionState()
        let record = StoredConfiguration(id: d.configurationID, name: "Fixture", sourceKind: .pasted, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: d.site), home: SiteHome(categories: [], recommendations: []))
        let session = try state.makeWebHomeSession(XCTUnwrap(state.webHomeDescriptor)); defer { session.close() }
        let statusValue = try await session.invoke("player.status", [:])
        let status = try XCTUnwrap(statusValue as? [String: Any])
        XCTAssertEqual(status["status"] as? Int, 200)
        XCTAssertTrue((status["body"] as? [String: Any])?.isEmpty == true)
        for action in ["play", "pause", "stop", "next", "prev", "replay", "loop", "unknown"] {
            do { _ = try await session.invoke("player.control", ["action": action]); XCTFail("No player must not report successful control") }
            catch { XCTAssertTrue(error is AppError) }
        }
    }

    func testRealRedirectCookiesReachNextHopAndExpireBeforeFinalRequest() async throws {
        let server = try WebHomeRedirectServer(), origin = try await server.start()
        defer { server.close() }
        let session = try WebHomeSession(descriptor: descriptor(origin)) { _, _ in [:] as [String: String] }
        defer { session.close() }
        let result = try await session.invoke("net.request", ["url": origin.appendingPathComponent("start").absoluteString,
            "method": "POST", "body": "input=fixture", "headers": ["Content-Type": "application/x-www-form-urlencoded"], "credentials": "include", "responseType": "json"]) as! [String: Any]
        XCTAssertEqual(result["status"] as? Int, 200)
        let body = try XCTUnwrap(result["body"] as? [String: Any])
        XCTAssertEqual(body["cookie"] as? String, "first=yes")
        XCTAssertEqual(body["method"] as? String, "GET")
        XCTAssertEqual(body["contentType"] as? String, "")
        let stored = await session.profile.cookieHeader(for: origin)
        XCTAssertEqual(stored, "first=yes")
        let other = try WebHomeSession(descriptor: descriptor(origin)) { _, _ in [:] as [String: String] }; defer { other.close() }
        let isolated = await other.profile.cookieHeader(for: origin); XCTAssertEqual(isolated, "")
    }

    func testRedirectDropsForeignCredentialsAndOmitDoesNotStoreCookies() async throws {
        let server = try WebHomeRedirectServer(), origin = try await server.start()
        defer { server.close() }
        let session = try WebHomeSession(descriptor: descriptor(origin)) { _, _ in [:] as [String: String] }; defer { session.close() }
        try await session.profile.setCookie("owned=private; Path=/", for: origin)
        let value = try await session.invoke("net.request", ["url": origin.appendingPathComponent("cross").absoluteString,
            "credentials": "include", "headers": ["Authorization": "Bearer private", "Cookie": "explicit=private"], "responseType": "json"]) as! [String: Any]
        let body = try XCTUnwrap(value["body"] as? [String: Any])
        XCTAssertEqual(body["cookie"] as? String, ""); XCTAssertEqual(body["authorization"] as? String, "")
        let other = try WebHomeSession(descriptor: descriptor(origin)) { _, _ in [:] as [String: String] }; defer { other.close() }
        let omitted = try await other.invoke("net.request", ["url": origin.appendingPathComponent("start").absoluteString, "responseType": "json"]) as! [String: Any]
        XCTAssertEqual(omitted["status"] as? Int, 401, "The second hop must not receive cookies without include")
        let stored = await other.profile.cookieHeader(for: origin); XCTAssertEqual(stored, "")
    }

    func testRequestPreservesPathOrderedCookiesAndRefreshesExplicitCredentials() async throws {
        let server = try WebHomeRedirectServer(), origin = try await server.start(); defer { server.close() }
        let session = try WebHomeSession(descriptor: descriptor(origin)) { _, _ in [:] as [String: String] }; defer { session.close() }
        try await session.profile.setCookie("session=root; Path=/", for: origin)
        try await session.profile.setCookie("session=scoped; Path=/echo", for: origin)
        let raw = try await session.invoke("net.request", ["url": origin.appendingPathComponent("echo/final").absoluteString,
            "credentials": "include", "responseType": "json"]) as! [String: Any]
        XCTAssertEqual((raw["body"] as? [String: Any])?["cookie"] as? String, "session=scoped; session=root")
        let explicit = try await session.invoke("net.request", ["url": origin.appendingPathComponent("echo/final").absoluteString,
            "credentials": "include", "headers": ["Cookie": "session=manual; custom=one"], "responseType": "json"]) as! [String: Any]
        XCTAssertEqual((explicit["body"] as? [String: Any])?["cookie"] as? String, "session=manual; custom=one")
        let refreshed = try await session.invoke("net.request", ["url": origin.appendingPathComponent("refresh-explicit").absoluteString,
            "credentials": "include", "headers": ["Cookie": "session=manual; custom=one"], "responseType": "json"]) as! [String: Any]
        let cookie = try XCTUnwrap((refreshed["body"] as? [String: Any])?["cookie"] as? String)
        XCTAssertEqual(cookie, "custom=one; session=fresh; session=root")
    }

    func testManualHTTPTransportReturnsRedirectWithoutFollowingIt() async throws {
        let server = try WebHomeRedirectServer(), origin = try await server.start(); defer { server.close() }
        let response = try await URLSessionHTTPClient.isolatedEphemeral().send(HTTPRequest(
            url: origin.appendingPathComponent("start"), redirectPolicy: .manual, retryPolicy: .none, allowsNonSuccessfulStatus: true))
        XCTAssertEqual(response.statusCode, 303); XCTAssertEqual(response.url.path, "/start")
        XCTAssertEqual(NodeWebProfile.responseCookies(response.headers["Set-Cookie"]).count, 2)
        let count = await server.requestCount(); XCTAssertEqual(count, 1)
    }

    func testRedirectLimitsAndCancellationDoNotReportSuccess() async throws {
        let server = try WebHomeRedirectServer(), origin = try await server.start()
        defer { server.close() }
        let session = try WebHomeSession(descriptor: descriptor(origin)) { _, _ in [:] as [String: String] }; defer { session.close() }
        let value = try await session.invoke("net.request", ["url": origin.appendingPathComponent("loop").absoluteString]) as! [String: Any]
        XCTAssertEqual(value["ok"] as? Bool, false); XCTAssertEqual(value["status"] as? Int, 0)
        let count = await server.requestCount(); XCTAssertEqual(count, 5, "At most four redirects may be followed")
        let started = ProcessInfo.processInfo.systemUptime
        let timed = try await session.invoke("net.request", ["url": origin.appendingPathComponent("slow-one").absoluteString,
            "headers": ["User-Agent": "Synthetic fixture"], "timeout": 1]) as! [String: Any]
        XCTAssertEqual(timed["ok"] as? Bool, false)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 1.45, "All hops share one timeout budget")
        let request = HTTPRequest(url: origin, maximumRedirects: 4, allowsNonSuccessfulStatus: true)
        let task = Task { try await session.profile.send(request, using: URLSessionHTTPClient.isolatedEphemeral(), includeCookies: true) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled redirect chain completed") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(NodeWebProfile.responseCookies("a=1; Expires=Wed, 09 Jun 2038 10:18:14 GMT; Path=/, b=2; Path=/").count, 2)
    }

    func testWebHomeReusesOwnedDialogAndCancelsPendingPromptOnClose() async throws {
        let server = try WebHomeFixtureServer(), url = try await server.start(); defer { server.close() }
        let session = try WebHomeSession(descriptor: descriptor(url)) { _, _ in [:] as [String: String] }
        let view = session.makeWebView(); view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.title = "Synthetic web home dialog fixture"; window.contentView = view
        window.makeKeyAndOrderFront(nil)
        defer { session.close(); window.contentView = nil; window.close() }
        session.load(); try await waitForPage(view)
        let answer = Task { try await view.evaluateJavaScript("confirm('Synthetic confirmation')") }
        for _ in 0..<60 where window.sheets.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        func buttons(_ view: NSView) -> [NSButton] { (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons) }
        var confirmButton: NSButton?
        for _ in 0..<60 {
            if let sheet = window.sheets.first, let content = sheet.contentView {
                content.layoutSubtreeIfNeeded()
                confirmButton = buttons(content).first {
                    $0.title == L10n.string("common.ok", fallback: "OK") && $0.isEnabled
                }
            }
            if confirmButton != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let confirm = try XCTUnwrap(confirmButton, "The presented alert must expose its confirmation button")
        confirm.performClick(nil)
        let value = try await answer.value; XCTAssertEqual(value as? Bool, true)
        let cancelled = Task { try await view.evaluateJavaScript("prompt('Synthetic input','default')") }
        for _ in 0..<60 where window.sheets.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertFalse(window.sheets.isEmpty)
        session.close()
        let result = try await cancelled.value; XCTAssertTrue(result is NSNull)
        session.close()
    }

    func testNewWindowLinkUsesOwnedBrowserProfileAndRetainsBackHistory() async throws {
        let server = try WebHomeFixtureServer(), url = try await server.start(); defer { server.close() }
        let session = try WebHomeSession(descriptor: descriptor(url)) { _, _ in [:] as [String: String] }
        let view = session.makeWebView(); defer { session.close() }
        // Enable programmatic opening only in the fixture; ordinary user
        // clicks reach the same UI delegate without relaxing popup policy.
        view.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        session.load(); try await waitForPage(view)
        try await session.profile.setCookie("owned=yes; Path=/", for: url)
        _ = try await view.evaluateJavaScript("const link=document.createElement('a');link.href='/linked';link.target='_blank';document.body.append(link);link.click();true")
        for _ in 0..<80 {
            if view.url?.path == "/linked", !view.isLoading { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(view.url?.path, "/linked"); XCTAssertTrue(view.canGoBack)
        let cookie = try await view.evaluateJavaScript("document.cookie")
        XCTAssertTrue((cookie as? String)?.contains("owned=yes") == true)
        session.goBack()
        for _ in 0..<80 where view.url?.path != "/" { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(view.url?.path, "/")
    }

    func testDescriptorUsesDeclaredPageAndSeparatesProfiles() throws {
        let url = URL(string: "https://fixture.invalid/config.json")!, id = UUID()
        let a = try descriptor(url, id: id), b = try descriptor(url, id: id, key: "other")
        XCTAssertNotEqual(a.profileKey, b.profileKey)
        XCTAssertNotEqual(a.profileKey, try descriptor(url).profileKey)
        var site = a.site
        site.extra["homePage"] = .string("./pages/home.html")
        XCTAssertEqual(WebHomeDescriptor(configurationID: id, site: site, baseURL: url, revision: "2")?.url.absoluteString,
                       "https://fixture.invalid/pages/home.html")
        for raw in ["file:///tmp/private", "javascript:alert(1)", "https://user:pass@fixture.invalid"] {
            site.extra["homePage"] = .string(raw)
            XCTAssertNil(WebHomeDescriptor(configurationID: id, site: site, baseURL: url, revision: "1"))
        }
    }

    func testRealWebKitSDKRequestCacheAndFrameIsolation() async throws {
        let server = try WebHomeFixtureServer(), origin = try await server.start()
        defer { server.close() }
        let suite = "webhome-fixture-" + UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let probe = WebHomeHTTPProbe(), descriptor = try descriptor(origin)
        let session = try WebHomeSession(descriptor: descriptor, httpClient: probe, defaults: defaults) { method, payload in
            guard method == "app.search", payload["keyword"] as? String == "fixture" else { throw AppError.spider("Unsupported fixture method") }
            return ["accepted": true]
        }
        let view = session.makeWebView(); session.load()
        defer { session.close() }
        try await waitForPage(view)
        let result = try await view.callAsyncJavaScript("""
            await fm.cache.set('key','private value','rule');
            const info=await fm.site();
            const search=await fm.search('fixture');
            const net=await fm.req('https://api.fixture.invalid/data',{credentials:'include',responseType:'json'});
            return JSON.stringify({key:info.key,cache:await fm.cache.get('key','rule'),search,net});
            """, arguments: [:], in: nil, contentWorld: .page)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data((result as! String).utf8)) as? [String: Any])
        XCTAssertEqual(object["key"] as? String, "fixture"); XCTAssertEqual(object["cache"] as? String, "private value")
        let net = try XCTUnwrap(object["net"] as? [String: Any])
        XCTAssertEqual(net["status"] as? Int, 403); XCTAssertEqual(net["ok"] as? Bool, false)
        XCTAssertEqual((net["body"] as? [String: String])?["message"], "fixture")
        let cookie = await session.profile.cookieHeader(for: URL(string: "https://api.fixture.invalid/data")!)
        XCTAssertEqual(cookie, "owned=yes")
        let imageWidth = try await view.callAsyncJavaScript("""
            return await new Promise((resolve,reject)=>{
              const image=new Image(); image.onload=()=>resolve(image.naturalWidth); image.onerror=()=>reject(new Error('resource failed'));
              image.src=fm.res('https://api.fixture.invalid/image',{credentials:'include'});
              document.body.append(image);
            });
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(imageWidth as? Int, 1)
        let imageRequest = await probe.lastRequest
        XCTAssertEqual(imageRequest?.headers["Cookie"], "owned=yes")
        let foreign = try WebHomeSession(descriptor: self.descriptor(origin), defaults: defaults) { _, _ in [:] as [String: String] }
        defer { foreign.close() }
        let absent = try await foreign.invoke("cache.get", ["key": "key", "rule": "rule"])
        XCTAssertEqual(absent as? String, "")
        let frameResult = try await view.callAsyncJavaScript("""
            return await new Promise(resolve=>{
              window.addEventListener('message',e=>resolve(e.data),{once:true});
              const frame=document.createElement('iframe');
              frame.srcdoc='<script>window.webkit.messageHandlers.webHome.postMessage({method:"site.info",payload:{}}).then(()=>parent.postMessage("unexpected","*"),()=>parent.postMessage("denied","*"))<\\/script>';
              document.body.append(frame);
            });
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(frameResult as? String, "denied")
        let unsupported = try await view.callAsyncJavaScript("try { await fm.pan.check([]); return 'unexpected'; } catch(e) { return 'unsupported'; }", arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(unsupported as? String, "unsupported")
    }

    func testDeclaredWebHomeBypassesAnUnavailableSpiderAndSupportsRefresh() async throws {
        let descriptor = try descriptor(URL(string: "https://home.fixture.invalid/page")!)
        let state = AppState(environment: nil)
        let record = StoredConfiguration(id: descriptor.configurationID, name: "Fixture", sourceKind: .pasted,
            sourceValue: "{}", baseURL: descriptor.configurationURL, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: descriptor.site),
            home: SiteHome(categories: [], recommendations: []))
        let revision = state.webHomeReloadRevision
        let loaded = await state.loadSelectedSiteHome(refreshConfigurationIfNeeded: false, forceHomeRefresh: true)
        XCTAssertTrue(loaded)
        XCTAssertNotNil(state.webHomeDescriptor)
        XCTAssertEqual(state.supportedSites.map(\.key), [descriptor.site.key])
        XCTAssertEqual(state.webHomeReloadRevision, revision + 1)
        XCTAssertNil(state.homeLoadErrorMessage)
    }

    func testClosedSessionRejectsLateWorkAndDoesNotShareCookies() async throws {
        let probe = WebHomeHTTPProbe(), url = URL(string: "https://home.fixture.invalid/")!
        let first = try WebHomeSession(descriptor: descriptor(url), httpClient: probe) { _, _ in [:] as [String: String] }
        let second = try WebHomeSession(descriptor: descriptor(url), httpClient: probe) { _, _ in [:] as [String: String] }
        defer { first.close(); second.close() }
        try await first.profile.setCookie("owned=one; Secure; Path=/", for: url)
        let cookie = await second.profile.cookieHeader(for: url)
        XCTAssertEqual(cookie, "")
        first.close()
        do { _ = try await first.invoke("net.request", ["url": url.absoluteString]); XCTFail("closed session accepted") }
        catch { XCTAssertTrue(error is CancellationError) }
        let count = await probe.count; XCTAssertEqual(count, 0)
    }
    func testTypedNetworkFailuresKeepUsefulReasonsWithoutRawTransportDetails() {
        let timeout = WebHomeFailure(HTTPClientError.timeout, stage: .fetch)
        XCTAssertTrue(timeout.message.contains("超时")); XCTAssertTrue(timeout.detail.contains("timeout"))
        let transport = WebHomeFailure(HTTPClientError.transport("Cookie: secret; https://private.invalid/path?token=secret"), stage: .fetch)
        XCTAssertTrue(transport.message.contains("网络传输"))
        for privateValue in ["Cookie", "secret", "private.invalid", "token"] { XCTAssertFalse(transport.detail.contains(privateValue)) }
    }

    func testDelayedRawDocumentNeverPublishesTransientFailure() async throws {
        let server = try WebHomeFixtureServer(mime: "text/plain"), origin = try await server.start()
        defer { server.close() }
        let client = WebHomeControlledClient()
        let session = try WebHomeSession(descriptor: descriptor(origin), httpClient: client) { _, _ in [:] as [String: String] }
        let view = session.makeWebView(); defer { session.close() }
        let window = NSWindow(contentRect: CGRect(x: -3000, y: -3000, width: 1180, height: 780),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: WebHomeHost(session: session))
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        var states: [WebHomeLoadState] = []
        let observation = session.$loadState.dropFirst().sink { states.append($0) }
        defer { observation.cancel() }
        session.load(); try await waitForRequests(client, count: 1)
        try await Task.sleep(nanoseconds: 250_000_000) // Let the real policy-cancel callback arrive.
        XCTAssertEqual(session.loadState, .normalizing)
        XCTAssertTrue(states.allSatisfy { $0.isLoading }, "No error or idle state may flash during recovery")
        if let output = ProcessInfo.processInfo.environment["OKVIDEO_WEBHOME_VISUAL_OUTPUT"] {
            for (name, width, appearance) in [("wide-light", 1180.0, NSAppearance.Name.aqua),
                                              ("compact-light", 640.0, .aqua),
                                              ("wide-dark", 1180.0, .darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                window.setContentSize(NSSize(width: width, height: 780))
                try await Task.sleep(nanoseconds: 80_000_000)
                host.layoutSubtreeIfNeeded()
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("loading-" + name + ".png"))
            }
        }
        await client.complete(0)
        try await waitForLoad(session, state: .ready)
        XCTAssertTrue(states.allSatisfy { $0.isLoading || $0 == .ready })
        let title = try await view.evaluateJavaScript("document.title") as? String
        XCTAssertEqual(title, "Recovered fixture")
        XCTAssertTrue(view === session.makeWebView(), "Loading presentation must not recreate the web document")
        session.load()
        try await waitForRequests(client, count: 2)
        let retainedTitle = try await view.evaluateJavaScript("document.title") as? String
        XCTAssertEqual(retainedTitle, "Recovered fixture", "Refresh should retain the previous document while fetching its replacement")
        await client.complete(1)
        try await waitForLoad(session, state: .ready)
    }

    func testRawRecoveryReportsRealFailureStageAndSafeCause() async throws {
        let server = try WebHomeFixtureServer(mime: "text/plain"), origin = try await server.start()
        defer { server.close() }
        for scenario in 0..<4 {
            let client = WebHomeControlledClient()
            let session = try WebHomeSession(descriptor: descriptor(origin), httpClient: client) { _, _ in [:] as [String: String] }
            let view = session.makeWebView(); defer { session.close(); _ = view }
            session.load(); try await waitForRequests(client, count: 1)
            switch scenario {
            case 0: await client.complete(0, error: URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: "secret-cookie https://private.invalid/path"]))
            case 1: await client.complete(0, status: 503)
            case 2: await client.complete(0, body: Data("private non-html body".utf8))
            default: await client.complete(0, body: Data([0xff, 0xfe, 0xff]))
            }
            for _ in 0..<200 where session.failure == nil { try await Task.sleep(nanoseconds: 10_000_000) }
            let failure = try XCTUnwrap(session.loadState.failure)
            XCTAssertFalse(session.loading)
            let expected = ["超时", "503", "HTML", "UTF-8"][scenario]
            XCTAssertTrue(failure.message.contains(expected))
            XCTAssertTrue(failure.detail.contains(scenario < 2 ? (scenario == 0 ? "获取网页内容" : "服务器响应") : "检查网页内容"))
            for secret in ["private.invalid", "secret-cookie", "private non-html body"] { XCTAssertFalse(failure.detail.contains(secret)) }
        }
    }

    func testMainDocumentHTTPFailureKeepsStatusInsteadOfPolicyError() async throws {
        for status in [404, 500] {
            let server = try WebHomeFixtureServer(mime: "text/plain", status: status), origin = try await server.start()
            defer { server.close() }
            let client = WebHomeControlledClient()
            let session = try WebHomeSession(descriptor: descriptor(origin), httpClient: client) { _, _ in [:] as [String: String] }
            let view = session.makeWebView(); defer { session.close(); _ = view }
            session.load()
            for _ in 0..<200 where session.failure == nil { try await Task.sleep(nanoseconds: 10_000_000) }
            try await Task.sleep(nanoseconds: 100_000_000)
            let failure = try XCTUnwrap(session.loadState.failure)
            XCTAssertTrue(failure.detail.contains("HTTP \(status)"))
            XCTAssertTrue(failure.detail.contains("服务器响应"))
            let count = await client.count; XCTAssertEqual(count, 0)
        }
    }

    func testReloadKeepsNewRecoveryWhenCancelledRequestFinishesLate() async throws {
        let server = try WebHomeFixtureServer(mime: "text/plain"), origin = try await server.start()
        defer { server.close() }
        let client = WebHomeControlledClient()
        let session = try WebHomeSession(descriptor: descriptor(origin), httpClient: client) { _, _ in [:] as [String: String] }
        let view = session.makeWebView(); defer { session.close(); _ = view }
        var failures: [WebHomeFailure] = []
        let observation = session.$loadState.sink { if let failure = $0.failure { failures.append(failure) } }
        defer { observation.cancel() }
        session.load(); try await waitForRequests(client, count: 1)
        session.load(); try await waitForRequests(client, count: 2)
        await client.complete(0, error: URLError(.timedOut))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(session.loadState, .normalizing)
        await client.complete(1); try await waitForLoad(session, state: .ready)
        XCTAssertTrue(failures.isEmpty)
    }

    func testClosingRecoveryRejectsLateCompletion() async throws {
        let server = try WebHomeFixtureServer(mime: "text/plain"), origin = try await server.start()
        defer { server.close() }
        let client = WebHomeControlledClient()
        let session = try WebHomeSession(descriptor: descriptor(origin), httpClient: client) { _, _ in [:] as [String: String] }
        let view = session.makeWebView()
        session.load(); try await waitForRequests(client, count: 1); session.close()
        await client.complete(0, error: URLError(.cannotConnectToHost))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(session.loadState, .idle); XCTAssertNil(session.failure); _ = view
    }

    func testOldNavigationCannotPublishFailureAndUnownedPolicyFailureRemainsVisible() async throws {
        let server = try WebHomeFixtureServer(), origin = try await server.start(); defer { server.close() }
        let session = try WebHomeSession(descriptor: descriptor(origin)) { _, _ in [:] as [String: String] }
        let view = session.makeWebView(); defer { session.close() }
        let old = try XCTUnwrap(view.load(URLRequest(url: origin)))
        try await waitForLoad(session, state: .ready)
        let current = try XCTUnwrap(view.load(URLRequest(url: origin.appendingPathComponent("next"))))
        for _ in 0..<100 where view.isLoading { try await Task.sleep(nanoseconds: 20_000_000) }
        try await waitForLoad(session, state: .ready)
        session.webView(view, didFailProvisionalNavigation: old, withError: URLError(.timedOut))
        XCTAssertEqual(session.loadState, .ready)
        session.webView(view, didFailProvisionalNavigation: current, withError: NSError(domain: "WebKitErrorDomain", code: 102))
        XCTAssertTrue(try XCTUnwrap(session.loadState.failure).detail.contains("WebKitErrorDomain / 102"))
        session.webView(view, didFinish: old)
        XCTAssertNotNil(session.failure)
    }

    private func waitForRequests(_ client: WebHomeControlledClient, count: Int) async throws {
        for _ in 0..<300 {
            if await client.count >= count { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Web homepage did not request the expected recovery document")
    }
    private func waitForLoad(_ session: WebHomeSession, state: WebHomeLoadState) async throws {
        for _ in 0..<300 {
            if session.loadState == state { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Web homepage did not reach the expected load state")
    }

    func testRawHTMLMainDocumentRendersAndKeepsNativeOrigin() async throws {
        let html = "<!doctype html><html><head><title>Raw fixture</title></head><body><h1 id='heading'>Rendered</h1><script>window.pageScriptRan=true</script></body></html>"
        let server = try WebHomeFixtureServer(mime: "text/plain", html: html, responseHeaders: "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; sandbox\r\nX-Content-Type-Options: nosniff\r\n"), url = try await server.start()
        defer { server.close() }
        let session = try WebHomeSession(descriptor: descriptor(url)) { _, _ in [:] as [String: String] }
        let view = session.makeWebView(); view.frame = CGRect(x: 0, y: 0, width: 1000, height: 700); session.load()
        defer { session.close() }
        for _ in 0..<200 {
            if (try? await view.evaluateJavaScript("window.pageScriptRan===true")) as? Bool == true { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNil(session.failure)
        let title = try await view.evaluateJavaScript("document.title")
        XCTAssertEqual(title as? String, "Raw fixture")
        let info = try await view.callAsyncJavaScript("return (await fm.site()).key", arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(info as? String, "fixture", "MIME recovery must preserve the checked origin")
        let rendered = try await view.evaluateJavaScript("document.querySelector('h1').textContent")
        XCTAssertEqual(rendered as? String, "Rendered")
        _ = try await view.evaluateJavaScript("history.pushState({page:'detail'},'', '#detail'); true")
        let page = try await view.evaluateJavaScript("history.state.page")
        XCTAssertEqual(page as? String, "detail")
        XCTAssertTrue(view.canGoBack, "Raw HTML normalization must create a real navigation item")
        view.goBack()
        for _ in 0..<80 {
            if (try? await view.evaluateJavaScript("location.hash")) as? String == "" { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let hash = try await view.evaluateJavaScript("location.hash")
        XCTAssertEqual(hash as? String, "")
    }

    func testHTMLResponseKeepsServerPolicyAndRawFallbackRejectsNonHTML() async throws {
        let url = URL(string: "https://fixture.invalid/")!
        XCTAssertThrowsError(try WebHomeSession.normalizedHTML(HTTPResponse(url: url, statusCode: 200,
            headers: [:], body: Data("server error".utf8))))
        let server = try WebHomeFixtureServer(html: "<html><head><title>Policy fixture</title></head><body><script>window.pageScriptRan=true</script></body></html>", responseHeaders: "Content-Security-Policy: script-src 'none'\r\n")
        let origin = try await server.start(); defer { server.close() }
        let session = try WebHomeSession(descriptor: descriptor(origin)) { _, _ in [:] as [String: String] }
        let view = session.makeWebView(); session.load(); defer { session.close() }
        try await waitForPage(view)
        let title = try await view.evaluateJavaScript("document.title")
        XCTAssertEqual(title as? String, "Policy fixture")
        let executed = try await view.evaluateJavaScript("window.pageScriptRan===true")
        XCTAssertEqual(executed as? Bool, false, "A normal HTML response must retain its script policy")
    }

    func testDesktopChromePreservesUserToolbarChoiceAndCloseIsInert() async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.toolbar = NSToolbar(identifier: "webhome.fixture")
        defer { window.close() }
        for originallyVisible in [false, true] {
            window.toolbar?.isVisible = originallyVisible
            let session = try WebHomeSession(descriptor: descriptor(URL(string: "https://fixture.invalid/")!)) { _, _ in [:] as [String: String] }
            window.contentView = session.makeWebView()
            for mode in ["normal", "immersive", "tv-full", "edge"] {
                let result = try await session.invoke("ui.setChrome", ["mode": mode]) as! [String: Any]
                XCTAssertEqual(result["toolbarVisible"] as? Bool, originallyVisible)
                XCTAssertEqual(window.toolbar?.isVisible, originallyVisible)
                XCTAssertEqual(result["systemBarsHidden"] as? Bool, false)
            }
            session.restoreChrome(); session.close()
            XCTAssertEqual(window.toolbar?.isVisible, originallyVisible)
        }
    }

    // An opt-in acceptance probe uses user-provided URLs outside the repository.
    // The normal suite remains offline and contains no source identities.
    func testExternalDeclaredPageRendersWhenConfigured() async throws {
        guard let path = ProcessInfo.processInfo.environment["OKVIDEO_WEBHOME_ACCEPTANCE_INPUT"] else {
            throw XCTSkip("External acceptance input not supplied")
        }
        let input = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: String]
        let url = try XCTUnwrap(URL(string: try XCTUnwrap(input["url"])))
        let page = try descriptor(url), state = try sessionState()
        let record = StoredConfiguration(id: page.configurationID, name: "Synthetic acceptance host", sourceKind: .pasted, baseURL: url, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: page.site), home: SiteHome(categories: [], recommendations: []))
        let session = try state.makeWebHomeSession(XCTUnwrap(state.webHomeDescriptor))
        var transientFailures: [WebHomeFailure] = []
        let observation = session.$loadState.sink { if let failure = $0.failure { transientFailures.append(failure) } }
        defer { observation.cancel() }
        let view = session.makeWebView()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 820), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.toolbar = NSToolbar(identifier: "webhome.external.fixture")
        window.contentView = NSHostingView(rootView: WebHomeHost(session: session).frame(width: 1180, height: 820))
        window.orderFront(nil)
        defer { window.contentView = nil; window.close() }
        view.configuration.userContentController.addUserScript(WKUserScript(source: "window.acceptanceErrors=[];window.addEventListener('error',e=>acceptanceErrors.push(String(e.message)));window.addEventListener('unhandledrejection',e=>acceptanceErrors.push(String(e.reason)));", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        session.load()
        defer { session.close() }
        for _ in 0..<300 {
            if (try? await view.evaluateJavaScript("document.readyState==='complete' && document.querySelectorAll('button').length>0")) as? Bool == true { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertGreaterThanOrEqual(view.bounds.width, 1000)
        XCTAssertGreaterThanOrEqual(view.bounds.height, 700)
        XCTAssertTrue(transientFailures.isEmpty, "A recovered page must not flash an error during loading")
        XCTAssertNil(session.failure)
        let result = try await view.callAsyncJavaScript("return JSON.stringify({title:document.title,body:document.body.innerText,buttons:document.querySelectorAll('button').length,site:await fm.site(),origin:location.origin})", arguments: [:], in: nil, contentWorld: .page)
        let data = Data((result as! String).utf8)
        let value = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertGreaterThan(value["buttons"] as? Int ?? 0, 0)
        XCTAssertFalse((value["body"] as? String ?? "").hasPrefix("<!doctype"))
        if let probe = input["probe"] {
            let extra = try await view.callAsyncJavaScript(probe, arguments: [:], in: nil, contentWorld: .page)
            let probeData = Data((extra as! String).utf8)
            if let output = input["output"] { try probeData.write(to: URL(fileURLWithPath: output).appendingPathComponent("webhome-flow.json")) }
            let report = try JSONSerialization.jsonObject(with: probeData) as! [String: Any]
            XCTAssertEqual(report["passed"] as? Bool, true, "External page flow did not reach its acceptance condition; inspect private evidence")
        }
        XCTAssertEqual(window.toolbar?.isVisible, true)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(view.convert(view.bounds, to: nil).maxY + 40, window.contentLayoutRect.maxY + 1)
        if let output = input["output"] {
            let snapshot = try await view.takeSnapshot(configuration: nil)
            if let tiff = snapshot.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("webhome-detail.png"))
            }
            let originalZoom = session.pageZoom
            var zoomEvidence: [[String: Any]] = []
            for zoom in [originalZoom, 1.0] {
                session.setPageZoom(zoom)
                try await Task.sleep(nanoseconds: 250_000_000)
                let measured = try await view.callAsyncJavaScript("return {width:innerWidth,height:innerHeight,density:devicePixelRatio,viewport:await fm.ui.getViewport()}", arguments: [:], in: nil, contentWorld: .page) as! [String: Any]
                zoomEvidence.append(["zoom": zoom, "nativeWidth": view.bounds.width, "nativeHeight": view.bounds.height, "page": measured])
                if zoom == 1.0 {
                    let image = try await view.takeSnapshot(configuration: nil)
                    if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("webhome-detail-original-size.png"))
                    }
                }
            }
            session.setPageZoom(originalZoom)
            try JSONSerialization.data(withJSONObject: zoomEvidence).write(to: URL(fileURLWithPath: output).appendingPathComponent("webhome-zoom.json"))
        }
        if let probe = input["backProbe"] {
            XCTAssertTrue(session.canGoBack, "The external detail must create a usable navigation entry")
            session.goBack()
            let result = try await view.callAsyncJavaScript(probe, arguments: [:], in: nil, contentWorld: .page)
            let evidence = Data((result as! String).utf8)
            if let output = input["output"] { try evidence.write(to: URL(fileURLWithPath: output).appendingPathComponent("webhome-back.json")) }
            let report = try JSONSerialization.jsonObject(with: evidence) as! [String: Any]
            XCTAssertEqual(report["passed"] as? Bool, true)
        }
        if let output = input["output"] {
            try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("webhome-render.json"))
            let snapshot = try await view.takeSnapshot(configuration: nil)
            if let tiff = snapshot.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("webhome-render.png"))
            }
        }
    }


    func testPanUsesDeclaredPushReceiverAndKeepsOpaqueShareID() async throws {
        let d = try descriptor(URL(string: "https://fixture.invalid/home")!)
        let state = try sessionState(), receiver = WebHomePushProbe()
        let record = StoredConfiguration(id: d.configurationID, name: "Fixture", sourceKind: .pasted, baseURL: d.configurationURL, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: d.site),
            home: SiteHome(categories: [], recommendations: []), additionalProviders: [receiver.site.key: receiver])
        let session = try state.makeWebHomeSession(XCTUnwrap(state.webHomeDescriptor)); defer { session.close() }
        _ = try await session.invoke("pan.play", ["url": "PuSh://https://share.fixture.invalid/opaque?id=one%2Ftwo", "title": "Fixture"])
        for _ in 0..<100 where state.selectedDetail == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        let calls = await receiver.calls
        XCTAssertEqual(calls, ["https://share.fixture.invalid/opaque?id=one%2Ftwo"])
        XCTAssertEqual(state.selectedDetail?.summary.siteKey, "push_agent")
        XCTAssertEqual(state.selectedDetail?.summary.videoID, "provider-resolved-id", "A receiver may normalize its returned detail ID")
        XCTAssertEqual(state.selectedDetail?.playSources.first?.episodes.first?.url, "opaque-episode")
        XCTAssertNil(state.detailFailureDetails)
    }

    func testDetailFailureHasRedactedDiagnosticsAndCanRecover() async throws {
        let d = try descriptor(URL(string: "https://fixture.invalid/home")!)
        let state = try sessionState(), receiver = WebHomePushProbe(fails: true)
        let record = StoredConfiguration(id: d.configurationID, name: "Fixture", sourceKind: .pasted, baseURL: d.configurationURL, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: d.site),
            home: SiteHome(categories: [], recommendations: []), additionalProviders: [receiver.site.key: receiver])
        let session = try state.makeWebHomeSession(XCTUnwrap(state.webHomeDescriptor)); defer { session.close() }
        _ = try await session.invoke("pan.play", ["url": "https://share.fixture.invalid/one"])
        session.close() // The accepted native handoff survives document disposal.
        for _ in 0..<100 where state.detailFailureDetails == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(state.detailFailureDetails?.contains("detail · emptyResponse") == true)
        XCTAssertFalse(state.detailFailureDetails?.contains("secret-value") == true)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DetailRequestStatusView().environmentObject(state))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.contentView = nil; window.close() }
        await receiver.setFails(false)
        await state.refreshDetail()
        XCTAssertNotNil(state.selectedDetail); XCTAssertNil(state.detailFailureDetails)
    }

    func testWebHomeRejectsInvalidPushInputAndExpiredConfiguration() async throws {
        let d = try descriptor(URL(string: "https://fixture.invalid/home")!)
        let state = try sessionState(), receiver = WebHomePushProbe()
        func seed(_ id: UUID) {
            let record = StoredConfiguration(id: id, name: "Fixture", sourceKind: .pasted, baseURL: d.configurationURL, rawData: Data("{}".utf8))
            state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: d.site), home: SiteHome(categories: [], recommendations: []), additionalProviders: [receiver.site.key: receiver])
        }
        seed(d.configurationID)
        let session = try state.makeWebHomeSession(XCTUnwrap(state.webHomeDescriptor)); defer { session.close() }
        for value in ["", "push://", "https://fixture.invalid/\nprivate"] {
            do { _ = try await session.invoke("pan.play", ["url": value]); XCTFail("invalid input accepted") } catch { }
        }
        seed(UUID())
        do { _ = try await session.invoke("pan.play", ["url": "https://fixture.invalid/share"]); XCTFail("stale request accepted") }
        catch { XCTAssertTrue(error is CancellationError) }
        let calls = await receiver.calls; XCTAssertTrue(calls.isEmpty)
    }

    func testNativeBackSurvivesImmersiveChromeAndPopsWebHistory() async throws {
        let server = try WebHomeFixtureServer(), origin = try await server.start(); defer { server.close() }
        let session = try WebHomeSession(descriptor: descriptor(origin)) { _, _ in [:] as [String: String] }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.toolbar = NSToolbar(identifier: "webhome.back.fixture")
        let view = session.makeWebView()
        window.contentView = NSHostingView(rootView: WebHomeHost(session: session))
        defer { session.close(); window.contentView = nil; window.close() }
        session.load(); try await waitForPage(view)
        _ = try await view.callAsyncJavaScript("history.pushState({detail:true},'', '#detail'); await fm.ui.setChrome({mode:'immersive'}); return true", arguments: [:], in: nil, contentWorld: .page)
        for _ in 0..<60 where !session.canGoBack { try await Task.sleep(nanoseconds: 30_000_000) }
        XCTAssertTrue(session.canGoBack); XCTAssertTrue(session.hasCustomChrome)
        func backButton(_ view: NSView) -> NSButton? {
            if let b = view as? NSButton, b.accessibilityIdentifier() == "webHome.back" { return b }
            return view.subviews.compactMap(backButton).first
        }
        window.contentView?.layoutSubtreeIfNeeded()
        for _ in 0..<40 where backButton(window.contentView!) == nil { try await Task.sleep(nanoseconds: 30_000_000) }
        let button = try XCTUnwrap(backButton(window.contentView!))
        XCTAssertTrue(button.isEnabled); button.performClick(nil)
        for _ in 0..<80 {
            if (try? await view.evaluateJavaScript("location.hash")) as? String == "" { break }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        let hash = try await view.evaluateJavaScript("location.hash"); XCTAssertEqual(hash as? String, "")
        _ = try await view.callAsyncJavaScript("await fm.back(); return true", arguments: [:], in: nil, contentWorld: .page)
        XCTAssertFalse(session.hasCustomChrome, "At the root the existing native toolbar must be restored")
    }

    func testExistingBackShortcutDispatchesToWebHome() async throws {
        let d = try descriptor(URL(string: "https://fixture.invalid/home")!)
        let state = AppState(environment: nil)
        let record = StoredConfiguration(id: d.configurationID, name: "Fixture", sourceKind: .pasted, baseURL: d.configurationURL, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: d.site), home: SiteHome(categories: [], recommendations: []))
        state.setBrowserWindowKey(true)
        let revision = state.webHomeBackRevision
        await state.performBackShortcut()
        XCTAssertEqual(state.webHomeBackRevision, revision + 1)
    }


    func testRealWebRequestHandsOffToNativeDetailAfterDocumentCloses() async throws {
        let server = try WebHomeFixtureServer(), origin = try await server.start(); defer { server.close() }
        let d = try descriptor(origin), state = try sessionState(), receiver = WebHomePushProbe()
        let record = StoredConfiguration(id: d.configurationID, name: "Fixture", sourceKind: .pasted, baseURL: origin, rawData: Data("{}".utf8))
        state.seedCategoryHomeForTesting(record: record, provider: UnsupportedSiteProvider(site: d.site), home: SiteHome(categories: [], recommendations: []), additionalProviders: [receiver.site.key: receiver])
        let session = try state.makeWebHomeSession(XCTUnwrap(state.webHomeDescriptor)), view = session.makeWebView()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WebHomeHandoffFixture(state: state, session: session))
        defer { session.close(); window.contentView = nil; window.close() }
        window.contentView?.layoutSubtreeIfNeeded(); session.load(); try await waitForPage(view)
        _ = try await view.evaluateJavaScript("void fm.pan.play({url:'push://https://share.fixture.invalid/item',title:'Fixture'}); true")
        for _ in 0..<150 where state.selectedDetail == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(state.isDetailPagePresented)
        XCTAssertEqual(state.selectedDetail?.summary.siteKey, "push_agent")
        for _ in 0..<50 where view.superview != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNil(view.superview, "The web view must actually be unmounted by native navigation")
        XCTAssertNil(state.detailFailureDetails)
    }

    private func waitForPage(_ view: WKWebView) async throws {
        for _ in 0..<100 {
            if let value = try? await view.evaluateJavaScript("document.readyState === 'complete' && !!window.fm"), value as? Bool == true { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("fixture web page did not load")
    }
}
private actor WebHomeHTTPProbe: HTTPClient {
    var count = 0
    var lastRequest: HTTPRequest?
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        count += 1; lastRequest = request
        if request.url.path == "/image" {
            return HTTPResponse(url: request.url, statusCode: 200, headers: ["Content-Type": "image/png"],
                body: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")!)
        }
        return HTTPResponse(url: request.url, statusCode: 403, headers: ["Set-Cookie": "owned=yes; Secure; HttpOnly; Path=/"],
            body: Data(#"{"message":"fixture"}"#.utf8))
    }
}
private final class WebHomeFixtureServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "OKVideo.WebHomeFixture")
    private let mime: String
    private let html: String
    private let responseHeaders: String
    private let status: Int
    init(mime: String = "text/html", status: Int = 200, html: String = "<html><body>Web home protocol fixture</body></html>", responseHeaders: String = "") throws {
        self.mime = mime; self.status = status; self.html = html; self.responseHeaders = responseHeaders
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
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(self.listener.port!.rawValue)/")!)
                case .failed(let error): self.listener.stateUpdateHandler = nil; continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                connection.start(queue: self.queue); self.read(connection, bytes: Data())
            }
            listener.start(queue: queue)
        }
    }
    private func read(_ connection: NWConnection, bytes: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] next, _, complete, error in
            let bytes = bytes + (next ?? Data())
            guard error == nil, bytes.count <= 65536 else { connection.cancel(); return }
            guard bytes.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if complete { connection.cancel() } else { self?.read(connection, bytes: bytes) }; return
            }
            let body = Data((self?.html ?? "").utf8)
            let header = "HTTP/1.1 \(self?.status ?? 200) Fixture\r\nContent-Type: \(self?.mime ?? "text/plain"); charset=utf-8\r\n\(self?.responseHeaders ?? "")Cache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
    func close() { listener.cancel() }
}

private actor WebHomePushProbe: SiteProvider {
    nonisolated let site = SiteConfiguration(key: "push_agent", name: "Synthetic receiver", type: 3, api: "csp_ArbitraryReceiver")
    nonisolated let capability: SiteCapability = .standardJSON
    var calls: [String] = []
    var fails: Bool
    init(fails: Bool = false) { self.fails = fails }
    func setFails(_ value: Bool) { fails = value }
    func home() async throws -> SiteHome { SiteHome(categories: [], recommendations: []) }
    func category(id: String, page: Int, filters: [String: String]) async throws -> VideoPage { VideoPage(items: [], pagination: Pagination(page: 1, pageCount: 1)) }
    func search(keyword: String, page: Int, quick: Bool) async throws -> VideoPage { try await category(id: keyword, page: page, filters: [:]) }
    func detail(id: String) async throws -> VideoDetail {
        calls.append(id)
        if fails { throw AppError.spider("JSONException: End of input at character 0 token=secret-value") }
        return VideoDetail(summary: VideoSummary(siteKey: site.key, siteName: site.name, videoID: "provider-resolved-id", title: "Fixture"),
            playSources: [PlaySource(name: "Receiver line", episodes: [PlayEpisode(name: "Episode", url: "opaque-episode")])])
    }
    func player(flag: String, episodeURL: String) async throws -> SitePlaybackResult { throw AppError.site("No media environment in routing test") }
}

@MainActor
private struct WebHomeHandoffFixture: View {
    @ObservedObject var state: AppState
    let session: WebHomeSession
    var body: some View {
        if state.isDetailPagePresented { DetailRequestStatusView().environmentObject(state) }
        else { WebHomeHost(session: session) }
    }
}

/// A real loopback HTTP server exercises Foundation's redirect delegate and
/// WebKit cookie storage, including cookies on intermediate responses.
private final class WebHomeRedirectServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "WebHomeRedirectFixture")
    private var handledRequests = 0
    func requestCount() async -> Int {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: self.handledRequests) } }
    }
    init() throws { listener = try NWListener(using: .tcp, on: .any) }
    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(self.listener.port!.rawValue)/")!)
                case .failed(let error): self.listener.stateUpdateHandler = nil; continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                connection.start(queue: self?.queue ?? .global()); self?.read(connection, data: Data())
            }
            listener.start(queue: queue)
        }
    }
    private func read(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] next, _, complete, error in
            let data = data + (next ?? Data())
            guard let self, error == nil, data.count < 65536 else { connection.cancel(); return }
            guard let boundary = data.range(of: Data("\r\n\r\n".utf8)) else {
                if complete { connection.cancel() } else { self.read(connection, data: data) }; return
            }
            let text = String(decoding: data[..<boundary.lowerBound], as: UTF8.self)
            let lines = text.components(separatedBy: "\r\n")
            let request = (lines.first ?? "").split(separator: " ")
            let path = request.count > 1 ? String(request[1]) : "/"
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                let pair = line.split(separator: ":", maxSplits: 1)
                if pair.count == 2 { headers[pair[0].lowercased()] = pair[1].trimmingCharacters(in: .whitespaces) }
            }
            let length = Int(headers["content-length"] ?? "0") ?? 0
            if data.count - boundary.upperBound < length { self.read(connection, data: data); return }
            self.handledRequests += 1
            var status = "200 OK", extra = "", delay = 0.0
            var body: [String: String] = ["cookie": headers["cookie"] ?? "", "authorization": headers["authorization"] ?? "",
                "method": request.first.map(String.init) ?? "", "contentType": headers["content-type"] ?? ""]
            switch path {
            case "/start":
                status = "303 See Other"; extra = "Location: /second\r\nSet-Cookie: first=yes; Path=/\r\nSet-Cookie: second=yes; Expires=Wed, 09 Jun 2038 10:18:14 GMT; Path=/\r\n"
            case "/second":
                if (headers["cookie"] ?? "").contains("first=yes") && (headers["cookie"] ?? "").contains("second=yes") {
                    status = "307 Temporary Redirect"; extra = "Location: /final\r\nSet-Cookie: second=gone; Max-Age=0; Path=/\r\n"
                } else { status = "401 Unauthorized" }
            case "/cross": status = "302 Found"; extra = "Location: http://localhost:\(self.listener.port!.rawValue)/final\r\n"
            case "/refresh-explicit": status = "302 Found"; extra = "Location: /echo/final\r\nSet-Cookie: session=fresh; Path=/echo\r\n"
            case "/loop": status = "302 Found"; extra = "Location: /loop\r\n"
            case "/slow-one": status = "302 Found"; extra = "Location: /slow-two\r\n"; delay = 0.8
            case "/slow-two": delay = 0.8
            default: break
            }
            if status != "200 OK" { body["redirect"] = path }
            let bytes = try! JSONSerialization.data(withJSONObject: body)
            let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\n\(extra)Content-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
            self.queue.asyncAfter(deadline: .now() + delay) {
                connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
    func close() { listener.cancel() }
}

private actor WebHomeControlledClient: HTTPClient {
    private var pending: [(URL, CheckedContinuation<HTTPResponse, Error>?)] = []
    var count: Int { pending.count }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        // Deliberately allow a late response after cancellation to exercise ownership.
        try await withCheckedThrowingContinuation { pending.append((request.url, $0)) }
    }
    func complete(_ index: Int, status: Int = 200, body: Data? = nil, error: URLError? = nil) {
        guard pending.indices.contains(index), let continuation = pending[index].1 else { return }
        pending[index].1 = nil
        if let error { continuation.resume(throwing: error) }
        else { continuation.resume(returning: HTTPResponse(url: pending[index].0, statusCode: status,
            headers: ["Content-Type": "text/plain"], body: body ?? Data("<!doctype html><html><head><title>Recovered fixture</title></head><body>Ready</body></html>".utf8))) }
    }
}
