import AppKit
import SwiftUI
import XCTest
import OKVideoCore
@testable import OKVideoMac

@MainActor
final class ConfigurationDisclosureInteractionTests: XCTestCase {
    private final class Observation {
        var frames: [String: CGRect] = [:]
        var visible: Set<String> = []
    }
    private struct Frames: PreferenceKey {
        static var defaultValue: [String: CGRect] = [:]
        static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }
    private struct Surface: View {
        let observation: Observation
        var disabled = false
        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                row("notices", title: "2 项配置提示", detail: "lives[0]：测试配置提示")
                row("compatibility", title: "查看兼容性详情", detail: "3 synthetic providers: 1 Android Bridge, 1 JavaScript, 1 standard API")
                Spacer()
            }
            .padding(22)
            .coordinateSpace(name: "surface")
            .onPreferenceChange(Frames.self) { observation.frames = $0 }
            .disabled(disabled)
        }
        private func row(_ id: String, title: String, detail: String) -> some View {
            ConfigurationDisclosureGroup(title) {
                Text(detail)
                    .onAppear { observation.visible.insert(id) }
                    .onDisappear { observation.visible.remove(id) }
            }
            .background(GeometryReader { proxy in
                Color.clear.preference(key: Frames.self, value: [id: proxy.frame(in: .named("surface"))])
            })
        }
    }
    private func mounted(disabled: Bool = false) async throws -> (Observation, NSWindow) {
        let observation = Observation()
        let host = NSHostingView(rootView: Surface(observation: observation, disabled: disabled))
        let origin = NSScreen.main?.visibleFrame.origin ?? .zero
        let window = NSWindow(contentRect: .init(x: origin.x + 50, y: origin.y + 50, width: 620, height: 400),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        if #available(macOS 13.0, *) { host.sizingOptions = [] }
        window.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        NSApp.activate(ignoringOtherApps: true)
        for _ in 0..<100 {
            if NSApp.isActive && window.isKeyWindow { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(NSApp.isActive && window.isKeyWindow, "Pointer regression requires an active key window")
        try await Task.sleep(nanoseconds: 150_000_000)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(Set(observation.frames.keys), ["notices", "compatibility"])
        XCTAssertTrue(observation.visible.isEmpty, "Both sections start collapsed")
        return (observation, window)
    }
    private func click(_ id: String, x: CGFloat, observation: Observation, window: NSWindow) async throws {
        let frame = try XCTUnwrap(observation.frames[id])
        let host = try XCTUnwrap(window.contentView)
        // Coordinates come from the mounted production component, not a state toggle.
        let local = NSPoint(x: frame.minX + x, y: frame.minY + 12)
        let point = host.convert(local, to: nil)
        let time = ProcessInfo.processInfo.systemUptime
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: time + 0.01, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        // XCTest's async waiter does not necessarily drain NSApplication's event
        // queue. Pump the real pair: a native tracking loop may consume the up
        // itself; SwiftUI receives it on the next iteration. Do not toggle state.
        NSApp.postEvent(down, atStart: false)
        NSApp.postEvent(up, atStart: false)
        while let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp],
                                         until: Date(timeIntervalSinceNow: 0.02),
                                         inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        host.layoutSubtreeIfNeeded()
    }
    func testNoticeAndCompatibilityTitleClicksExpandAndCollapseIndependently() async throws {
        let (observation, window) = try await mounted()
        defer { window.close() }
        try await click("notices", x: 90, observation: observation, window: window)
        XCTAssertEqual(observation.visible, ["notices"])
        try await click("compatibility", x: 90, observation: observation, window: window)
        XCTAssertEqual(observation.visible, ["notices", "compatibility"])
        try await click("notices", x: 90, observation: observation, window: window)
        XCTAssertEqual(observation.visible, ["compatibility"])
        try await click("compatibility", x: 90, observation: observation, window: window)
        XCTAssertTrue(observation.visible.isEmpty)
    }
    func testTrailingSpaceAndNativeChevronEachToggleExactlyOnce() async throws {
        let (observation, window) = try await mounted()
        defer { window.close() }
        for id in ["notices", "compatibility"] {
            try await click(id, x: 500, observation: observation, window: window)
            XCTAssertEqual(observation.visible, [id], "Trailing space is a button target")
            try await click(id, x: 4, observation: observation, window: window)
            XCTAssertTrue(observation.visible.isEmpty, "The native chevron must not double-toggle")
            try await click(id, x: 4, observation: observation, window: window)
            XCTAssertEqual(observation.visible, [id])
            try await click(id, x: 500, observation: observation, window: window)
            XCTAssertTrue(observation.visible.isEmpty)
        }
    }
    func testDisabledSectionsIgnoreTitleSpaceAndChevronClicks() async throws {
        let (observation, window) = try await mounted(disabled: true)
        defer { window.close() }
        for id in ["notices", "compatibility"] {
            for x: CGFloat in [90, 500, 4] {
                try await click(id, x: x, observation: observation, window: window)
                XCTAssertTrue(observation.visible.isEmpty)
            }
        }
    }
}


final class ProviderFailurePresentationTests: XCTestCase {
    func testOriginalExceptionSurvivesHumanReadableBridgeMapping() {
        let raw = "IllegalStateException: init failed <- JSONException: End of input"
        let message = AndroidDexBridgeClient.userFacingBridgeError(raw)
        XCTAssertTrue(message.contains(raw))
        XCTAssertEqual(ProviderFailureDiagnostic(AppError.spider(message)).code, .emptyResponse)
    }
    func testProviderErrorsKeepDifferentActionsWithoutLeakingRawAddresses() {
        let missing = NodeUserFacingErrorMapper.presentation(for: AppError.spider("SPIDER_CLASS_MISSING: csp_FixtureMissing"))
        let empty = NodeUserFacingErrorMapper.presentation(for: AppError.spider("JSONException: End of input https://private.invalid/path?token=secret"))
        let timeout = NodeUserFacingErrorMapper.presentation(for: AppError.spider("SocketTimeoutException: timeout"))
        XCTAssertNotNil(missing)
        XCTAssertNotEqual(missing?.message, empty?.message)
        XCTAssertNotEqual(empty?.message, timeout?.message)
        XCTAssertFalse(empty?.message.contains("private.invalid") ?? true)
        XCTAssertFalse(empty?.message.contains("secret") ?? true)
    }
}


final class FongMiImageHeaderContractTests: XCTestCase {
    private func url(_ json: String, tail: String = "") throws -> URL {
        let escaped = try XCTUnwrap(json.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        return try XCTUnwrap(URL(string: "https://fixture.invalid/poster.jpg@Headers=" + escaped + tail))
    }
    func testJSONHeadersAliasesQuotedMarkersAndIndividualPrecedence() throws {
        let request = InlineImageRequest.parse(try url(#"{"ua":"Fixture Agent","referer":"https://ref.invalid/","Cookie":"user=a@b; marker=@Referer=inside","X-Token":"value"}"#, tail: "@User-Agent=Explicit%20Agent"))
        XCTAssertEqual(request.url.absoluteString, "https://fixture.invalid/poster.jpg")
        XCTAssertEqual(request.headers["User-Agent"], "Explicit Agent")
        XCTAssertEqual(request.headers["Referer"], "https://ref.invalid/")
        XCTAssertEqual(request.headers["Cookie"], "user=a@b; marker=@Referer=inside")
        XCTAssertEqual(request.headers["X-Token"], "value")
    }
    func testMalformedAndUnsafeHeadersNeverEnterRequestURLOrHeaderFields() throws {
        let broken = InlineImageRequest.parse(try url("{broken"))
        XCTAssertEqual(broken.url.absoluteString, "https://fixture.invalid/poster.jpg")
        XCTAssertTrue(broken.headers.dictionary.isEmpty)
        let unsafe = InlineImageRequest.parse(try url(#"{"Cookie":"a\r\nX: injected","Bad Name":"bad","Accept":"image/*"}"#))
        XCTAssertNil(unsafe.headers["Cookie"]); XCTAssertNil(unsafe.headers["Bad Name"])
        XCTAssertEqual(unsafe.headers["Accept"], "image/*")
    }
    func testHTTPDeliveryAndCacheIdentityRetainHeaderContext() async throws {
        let a = try url(#"{"Cookie":"session=a"}"#), b = try url(#"{"Cookie":"session=b"}"#)
        XCTAssertNotEqual(ImageCacheIdentity(url: a), ImageCacheIdentity(url: b))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = InlineHeaderHTTPProbe()
        let repository = try ImageDataRepository(cacheDirectory: directory, httpClient: client)
        _ = try await repository.downloadedData(for: a)
        let captured = await client.lastRequest
        let request = try XCTUnwrap(captured)
        XCTAssertEqual(request.url.absoluteString, "https://fixture.invalid/poster.jpg")
        XCTAssertEqual(request.headers["Cookie"], "session=a")
    }
}
private actor InlineHeaderHTTPProbe: HTTPClient {
    var lastRequest: HTTPRequest?
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lastRequest = request
        return HTTPResponse(url: request.url, statusCode: 200, headers: [:], body: Data([1]))
    }
}
