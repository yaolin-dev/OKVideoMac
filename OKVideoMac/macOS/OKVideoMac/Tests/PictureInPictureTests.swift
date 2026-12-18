import AppKit
import Combine
import SwiftUI
import XCTest
import OKVideoCore
import OKVideoPersistence
@testable import OKVideoMac

final class PictureInPictureOwnershipTests: XCTestCase {
    func testRetiredCallbacksCannotAdvanceOrControlReplacement() {
        var session = PictureInPictureSession()
        let first = UUID(), second = UUID()
        let old = session.begin(owner: first)!
        session.advance(.active, token: old)
        XCTAssertNil(session.begin(owner: first), "Double entry must not create another presentation")
        XCTAssertFalse(session.owns(old, owner: second))
        session.finish()
        let current = session.begin(owner: second)!
        session.advance(.returning, token: old)
        XCTAssertEqual(session.phase, .preparing)
        XCTAssertFalse(session.owns(old, owner: first))
        XCTAssertTrue(session.owns(current, owner: second))
        session.finish()
        session.advance(.active, token: current)
        XCTAssertFalse(session.isPresented)
    }
}

@MainActor final class PictureInPictureNativeTests: XCTestCase {
    private func waitFor(_ predicate: () -> Bool, timeout: Double = 8, line: UInt = #line) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("PiP native condition timed out", line: line)
        throw NSError(domain: "PiPNativeGate", code: 1)
    }
    func testUnavailableSurfaceCannotEnter() {
        let coordinator = PlayerPictureInPictureCoordinator { _, _ in XCTFail("No player may be controlled") }
        coordinator.toggle()
        XCTAssertFalse(coordinator.canEnter)
        XCTAssertFalse(coordinator.isPresented)
        coordinator.end(); coordinator.returnToPlayer()
        XCTAssertFalse(coordinator.isPresented)
    }
    func testSameDimensionsReloadRestoresReadinessAfterMediaReset() async throws {
        guard let fixture = ProcessInfo.processInfo.environment["OKVIDEO_PIP_FIXTURE"] else {
            throw XCTSkip("Requires the synthetic PiP fixture")
        }
        let player = try MPVPlayerClient(teardownMode: .fullDestroy, audioPreference: .init(muted: true), mediaProxyResolver: { _ in .direct })
        try await player.enableLocalRenderDiagnosticsForTesting()
        let coordinator = PlayerPictureInPictureCoordinator { _, _ in }
        var latest = PlayerSnapshot(), latestRequest: UUID?
        let reader = Task { @MainActor in
            for await event in player.events {
                if case .snapshot(let snapshot, let request) = event {
                    latest = snapshot; latestRequest = request
                    coordinator.update(snapshot: snapshot, title: "Same-size media reload")
                }
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 140, y: 160, width: 640, height: 360),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = MPVRenderHostView(player: player, pictureInPicture: coordinator,
            onError: { XCTFail($0.localizedDescription) }, onSurfaceReady: { _ in }, onSurfaceUnavailable: { _ in })
        window.contentView = host; window.makeKeyAndOrderFront(nil)
        do {
            try await waitFor { host.surface.isReadyForPictureInPicture }
            for site in ["pip-fixture", "live", "live", "live-catchup"] {
                let request = UUID()
                let media = ResolvedMedia(url: URL(fileURLWithPath: fixture), headers: [:], siteKey: site, sourceName: "Synthetic", episodeName: site)
                try await player.load(media, startPosition: nil, requestID: request)
                try await waitFor { latestRequest == request && latest.status == .playing && latest.position > 0.1 }
                XCTAssertGreaterThan(latest.videoWidth, 0, "Same-size \(site) reload must repopulate display width")
                XCTAssertGreaterThan(latest.videoHeight, 0)
                try await waitFor { coordinator.canEnter }
                try await player.pause()
                try await waitFor { latest.status == .paused }
                XCTAssertTrue(coordinator.canEnter, "Readiness must also survive pausing the new channel")
            }
            coordinator.end(); host.tearDown(); window.close(); reader.cancel(); await player.shutdown()
        } catch {
            NSLog("[PiP-TEST] reload failure: request=%@ status=%@ position=%f dimensions=%dx%d visible=%d occlusion=%lu render=%@", String(describing: latestRequest), String(describing: latest.status), latest.position, latest.videoWidth, latest.videoHeight, window.isVisible, window.occlusionState.rawValue, host.surface.readinessDiagnosticsForTesting)
            coordinator.end(); host.tearDown(); window.close(); reader.cancel(); await player.shutdown(); throw error
        }
    }

    private func renderHost(in view: NSView?) -> MPVRenderHostView? {
        if let host = view as? MPVRenderHostView { return host }
        for child in view?.subviews ?? [] {
            if let found = renderHost(in: child) { return found }
        }
        return nil
    }
    private struct HostedPlayer: View {
        @ObservedObject var state: AppState
        let player: MPVPlayerClient
        var body: some View {
            ZStack {
                MPVRenderView(player: player, onError: { XCTFail($0.localizedDescription) },
                    onSurfaceReady: { _ in }, onSurfaceUnavailable: { _ in },
                    pictureInPicture: state.pictureInPicture)
                PlayerPictureInPictureButton(coordinator: state.pictureInPicture)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    func testSwiftUIWindowTeardownCannotPublishIntoDestroyingViewGraph() async throws {
        guard let fixture = ProcessInfo.processInfo.environment["OKVIDEO_PIP_FIXTURE"] else {
            throw XCTSkip("Requires the synthetic PiP fixture and an unlocked desktop")
        }
        let player = try MPVPlayerClient(teardownMode: .fullDestroy, audioPreference: .init(muted: true), mediaProxyResolver: { _ in .direct })
        try await player.enableLocalRenderDiagnosticsForTesting()
        let state = AppState(environment: nil)
        let coordinator = state.pictureInPicture // Keep the real AppState forwarding subscription.
        guard coordinator.isAvailable else { await player.shutdown(); throw XCTSkip("Native PiP unavailable") }
        let reader = Task { @MainActor in
            for await event in player.events {
                if case .snapshot(let snapshot, _) = event { coordinator.update(snapshot: snapshot, title: "SwiftUI lifecycle fixture") }
            }
        }
        var inTeardown = false, synchronousNotifications = 0, notifications = 0
        let observation = state.objectWillChange.sink {
            notifications += 1
            if inTeardown { synchronousNotifications += 1 }
        }
        defer { observation.cancel(); reader.cancel() }
        let media = ResolvedMedia(url: URL(fileURLWithPath: fixture), headers: [:], siteKey: "pip-fixture", sourceName: "Synthetic", episodeName: "Synthetic")
        for _ in 0..<3 {
            let window = NSWindow(contentRect: NSRect(x: 120, y: 140, width: 640, height: 360),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            var hosting: NSHostingView<AnyView>? = NSHostingView(rootView: AnyView(HostedPlayer(state: state, player: player)))
            hosting?.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
            hosting?.autoresizingMask = [.width, .height]
            window.contentView = hosting
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            do {
                try await waitFor { self.renderHost(in: hosting)?.surface.isReadyForPictureInPicture == true }
                try await player.load(media, startPosition: nil, requestID: UUID())
                try await waitFor { coordinator.canEnter }
                coordinator.toggle()
                try await waitFor { coordinator.session.phase == .active }
                coordinator.returnToPlayer()
                try await waitFor { !coordinator.isPresented }
                // Match the production crash: the hosting tree owns the representable,
                // and dismantling it changes readiness while AppState is observed.
                try await waitFor { coordinator.canEnter }
                weak var retiredSurface = self.renderHost(in: hosting)
                let before = notifications
                inTeardown = true
                autoreleasepool {
                    // Explicitly destroy the SwiftUI subtree before releasing the
                    // window; AppKit can otherwise retain a closed hosting view.
                    hosting?.rootView = AnyView(EmptyView())
                    hosting?.layoutSubtreeIfNeeded()
                    window.close(); window.contentView = nil; hosting = nil
                }
                inTeardown = false
                do {
                    try await waitFor { retiredSurface == nil && !coordinator.canEnter && notifications > before }
                } catch {
                    XCTFail("Teardown state: surfaceRetained=\(retiredSurface != nil) canEnter=\(coordinator.canEnter) notifications=\(notifications) before=\(before)")
                    throw error
                }
                XCTAssertEqual(synchronousNotifications, 0, "Never notify SwiftUI synchronously during NSViewRepresentable teardown")
                XCTAssertFalse(coordinator.isPresented)
                XCTAssertNil(coordinator.errorMessage)
            } catch {
                inTeardown = false; coordinator.end(); window.contentView = nil; hosting = nil; window.close()
                reader.cancel(); await player.shutdown(); throw error
            }
        }
        reader.cancel(); await player.shutdown()
    }
    func testSameRendererPlaybackPauseReplacementAndTeardown() async throws {
        guard let fixture = ProcessInfo.processInfo.environment["OKVIDEO_PIP_FIXTURE"] else {
            throw XCTSkip("Requires an explicit synthetic PiP fixture and an unlocked desktop")
        }
        let player = try MPVPlayerClient(teardownMode: .fullDestroy, audioPreference: .init(muted: true), mediaProxyResolver: { _ in .direct })
        try await player.enableLocalRenderDiagnosticsForTesting()
        let coordinator = PlayerPictureInPictureCoordinator { playing, _ in
            Task { if playing { try await player.play() } else { try await player.pause() } }
        }
        guard coordinator.isAvailable else { await player.shutdown(); throw XCTSkip("Native PiP is unavailable on this OS") }
        var latest = PlayerSnapshot(), errors: [String] = []
        let reader = Task { @MainActor in
            for await event in player.events {
                if case .snapshot(let snapshot, _) = event {
                    latest = snapshot; coordinator.update(snapshot: snapshot, title: "Synthetic PiP acceptance")
                }
            }
        }
        let state = AppState(environment: nil)
        state.pictureInPicture = coordinator
        state.isPlayerPresented = true
        let windowController = PlayerPlaybackWindowController(appState: state)
        windowController.prewarm()
        let window = try XCTUnwrap(windowController.windowForTesting)
        window.setContentSize(NSSize(width: 640, height: 360))
        let host = MPVRenderHostView(player: player, pictureInPicture: coordinator,
            onError: { errors.append($0.localizedDescription) }, onSurfaceReady: { _ in }, onSurfaceUnavailable: { _ in })
        window.contentView = host
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        do {
            try await waitFor { host.surface.isReadyForPictureInPicture }
            var media = ResolvedMedia(url: URL(fileURLWithPath: fixture), headers: [:], siteKey: "pip-fixture", sourceName: "Synthetic", episodeName: "Synthetic")
            try await player.load(media, startPosition: nil, requestID: UUID())
            try await waitFor { coordinator.canEnter && latest.position > 0.5 }
            let subtitles = FileManager.default.temporaryDirectory.appendingPathComponent("PiP-fixture-\(UUID()).srt")
            try "1\n00:00:00,000 --> 00:00:12,000\nPiP synthetic subtitle\n".write(to: subtitles, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: subtitles) }
            try await player.addSubtitle(url: subtitles)
            try await waitFor { latest.tracks.contains { $0.type == .subtitle && $0.isSelected } }
            let selectedSubtitle = latest.tracks.first { $0.type == .subtitle && $0.isSelected }?.id
            let gl = host.surface.openGLContext
            try await waitFor { coordinator.canEnter }
            coordinator.toggle()
            try await waitFor { coordinator.session.phase == .active }
            XCTAssertTrue(host.surface.window !== window)
            let before = latest.position
            let framesBefore = host.surface.renderedFramesForTesting
            window.miniaturize(nil)
            try await waitFor { latest.position > before + 1 && host.surface.renderedFramesForTesting > framesBefore + 10 }
            XCTAssertTrue(window.isMiniaturized)
            XCTAssertTrue(coordinator.isPresented)
            XCTAssertTrue(host.surface.openGLContext === gl)
            coordinator.returnToPlayer()
            try await waitFor { !coordinator.isPresented && host.surface.window === window }
            XCTAssertFalse(window.isMiniaturized)
            XCTAssertEqual(latest.tracks.first { $0.type == .subtitle && $0.isSelected }?.id, selectedSubtitle)
            try await waitFor { coordinator.canEnter }
            coordinator.toggle()
            try await waitFor { coordinator.session.phase == .active }
            let framesBeforeClose = host.surface.renderedFramesForTesting
            window.performClose(nil)
            XCTAssertFalse(window.isVisible)
            XCTAssertTrue(state.isPlayerPresented, "Closing the main window must retain PiP playback")
            try await waitFor { host.surface.renderedFramesForTesting > framesBeforeClose + 10 }
            coordinator.returnToPlayer()
            try await waitFor { !coordinator.isPresented && window.isVisible }
            try await player.pause()
            try await waitFor { latest.status == .paused }
            let paused = latest.position
            try await waitFor { coordinator.canEnter }
            coordinator.toggle()
            try await waitFor { coordinator.session.phase == .active }
            coordinator.returnToPlayer()
            try await waitFor { !coordinator.isPresented }
            XCTAssertEqual(latest.position, paused, accuracy: 0.1)
            XCTAssertTrue(host.surface.openGLContext === gl)
            window.toggleFullScreen(nil)
            try await waitFor { WindowTransitionCoordinator.state(for: window).phase == .fullScreen }
            try await waitFor { coordinator.canEnter }
            coordinator.toggle()
            try await waitFor { coordinator.session.phase == .active }
            XCTAssertFalse(window.styleMask.contains(.fullScreen))
            // Source changes using the same client keep the same native PiP view.
            media.siteKey = "live"
            try await player.load(media, startPosition: nil, requestID: UUID())
            try await waitFor { latest.status == .playing && latest.position > 0.5 }
            XCTAssertTrue(coordinator.isPresented)
            XCTAssertTrue(host.surface.openGLContext === gl)
            media.siteKey = "live-catchup"; media.playbackDurationLimit = 2
            try await player.load(media, startPosition: nil, requestID: UUID())
            try await waitFor { latest.status == .ended }
            XCTAssertTrue(coordinator.isPresented)
            // Client replacement retires callbacks and restores the old surface first.
            coordinator.playerWillChange(to: UUID())
            XCTAssertFalse(coordinator.isPresented)
            XCTAssertTrue(host.surface.superview === host)
            XCTAssertTrue(host.surface.openGLContext === gl)
            host.tearDown()
            XCTAssertFalse(coordinator.canEnter)
            XCTAssertNil(coordinator.errorMessage)
            XCTAssertTrue(errors.isEmpty, errors.joined(separator: "; "))
            reader.cancel(); window.close(); await player.shutdown()
        } catch {
            NSLog("[PiP-TEST] native failure: status=%@ position=%f dimensions=%dx%d canEnter=%d visible=%d occlusion=%lu render=%@", String(describing: latest.status), latest.position, latest.videoWidth, latest.videoHeight, coordinator.canEnter, window.isVisible, window.occlusionState.rawValue, host.surface.readinessDiagnosticsForTesting)
            coordinator.end(); host.tearDown(); reader.cancel(); window.close(); await player.shutdown(); throw error
        }
    }
}

/// Isolated native feasibility gate. The production coordinator is deliberately
/// unchanged here: one existing render surface and overlay enter one PiP host.
@MainActor final class PictureInPictureDanmakuPrototypeTests: XCTestCase {
    private func wait(line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw NSError(domain: "PiPDanmakuPrototype", code: Int(line), userInfo: [NSLocalizedDescriptionKey: "Native condition timed out at line \(line)"])
    }
    private func captureComposition(_ name: String) async throws {
        // The system PiP belongs to PIPAgent. Keep cross-process visual
        // inspection in the external acceptance runner, not in the app.
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["OKVIDEO_PLAYER_UI_VISUAL_OUTPUT"])
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let result = directory.appendingPathComponent(name + ".json")
        try? FileManager.default.removeItem(at: result)
        try JSONSerialization.data(withJSONObject: ["name": name]).write(to: directory.appendingPathComponent("request.json"), options: .atomic)
        try await wait { FileManager.default.fileExists(atPath: result.path) }
        let evidence = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: result)) as? [String: Any])
        XCTAssertEqual(evidence["verified"] as? Bool, true, "External system-PiP pixel gate must verify both video and overlay")
        let image = try Data(contentsOf: directory.appendingPathComponent(name + ".png"))
        let attachment = XCTAttachment(data: image, uniformTypeIdentifier: "public.png")
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testOriginalVideoAndDanmakuInSystemPictureInPicture() async throws {
        guard let fixture = ProcessInfo.processInfo.environment["OKVIDEO_PIP_FIXTURE"],
              ProcessInfo.processInfo.environment["OKVIDEO_PLAYER_UI_VISUAL_OUTPUT"] != nil else {
            throw XCTSkip("Requires the synthetic fixture and external system-PiP visual acceptance runner")
        }
        let player = try MPVPlayerClient(teardownMode: .fullDestroy, audioPreference: .init(muted: true), mediaProxyResolver: { _ in .direct })
        try await player.enableLocalRenderDiagnosticsForTesting()
        let coordinator = PlayerPictureInPictureCoordinator { _, _ in }
        let window = NSWindow(contentRect: .init(x: 150, y: 180, width: 640, height: 360), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = MPVRenderHostView(player: player, pictureInPicture: coordinator, onError: { XCTFail($0.localizedDescription) }, onSurfaceReady: { _ in }, onSurfaceUnavailable: { _ in })
        let overlay = DanmakuOverlayNSView(frame: host.bounds)
        overlay.autoresizingMask = [.width, .height]
        let timeline = DanmakuTimeline(comments: (0..<120).map { i in
            DanmakuComment(id: "synthetic-\(i)", time: Double(i) * 0.5 + 0.1, mode: .scrolling, fontSize: 25, color: 0x00ffff, text: "同步弹幕 · PiP \(i)")
        })
        // Prototype-only scheduling lets us evaluate native composition before
        // changing the production occlusion/lifecycle policy.
        let driver = DanmakuDisplayDriver { overlay.renderFrame(at: $0) }
        var latest = PlayerSnapshot()
        let reader = Task { @MainActor in
            for await event in player.events { if case .snapshot(let snapshot, _) = event {
                latest = snapshot
                overlay.update(timeline: timeline, timelineRevision: 1, snapshot: snapshot, offset: 0, fontScale: 1, opacity: 1, displayArea: .full, density: .high)
                overlay.stopSchedulingForTesting()
            } }
        }
        let bridge = OKNativePiPBridge(), content = NSViewController()
        var returned = false
        bridge.onDidClose = { returned = true }
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        host.surface.frame = host.bounds
        window.contentView = host; overlay.frame = host.bounds; host.addSubview(overlay)
        host.layoutSubtreeIfNeeded(); host.surface.synchronizeDrawableAfterWindowLayout()
        NSApp.setActivationPolicy(.regular); NSApp.unhide(nil); NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        do {
            try await wait {
                if !window.isKeyWindow || !window.occlusionState.contains(.visible) {
                    NSApp.unhide(nil); NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
                }
                host.surface.frame = host.bounds
                host.surface.synchronizeDrawableAfterWindowLayout()
                return host.surface.isReadyForPictureInPicture
            }
            try await player.load(ResolvedMedia(url: URL(fileURLWithPath: fixture), headers: [:], siteKey: "synthetic", sourceName: "Synthetic", episodeName: "PiP Composition"), startPosition: nil, requestID: UUID())
            driver.start(displayID: CGMainDisplayID())
            try await wait { latest.position > 1 && overlay.activeCommentCount > 0 }
            let gl = host.surface.openGLContext
            let composition = NSView(frame: host.bounds); composition.wantsLayer = true
            host.surface.setPictureInPicturePresentation(true)
            host.surface.removeFromSuperview(); overlay.removeFromSuperview()
            composition.addSubview(host.surface); composition.addSubview(overlay)
            host.surface.frame = composition.bounds; overlay.frame = composition.bounds
            content.view = composition
            XCTAssertNil(bridge.present(content, window: window, rect: host.bounds, aspect: .init(width: 640, height: 360), playing: true, title: "Synthetic PiP Danmaku"))
            try await wait { host.surface.window != nil && host.surface.window !== window }
            host.surface.synchronizeDrawableAfterWindowLayout()
            window.orderOut(nil)
            let position = latest.position, frames = host.surface.renderedFramesForTesting
            try await wait { latest.position > position + 1 && host.surface.renderedFramesForTesting > frames + 10 && overlay.activeCommentCount > 0 }
            XCTAssertTrue(host.surface.openGLContext === gl)
            let now = ProcessInfo.processInfo.systemUptime
            let expected = latest.position + max(0, now - (latest.positionSampleUptime ?? now)) * latest.speed
            XCTAssertEqual(overlay.animationMediaTime(at: now), expected, accuracy: 0.35)
            try await captureComposition("prototype-playing")
            try await player.pause(); try await wait { latest.status == .paused }
            let paused = overlay.animationMediaTime(at: ProcessInfo.processInfo.systemUptime)
            try await Task.sleep(nanoseconds: 400_000_000)
            XCTAssertEqual(overlay.animationMediaTime(at: ProcessInfo.processInfo.systemUptime), paused, accuracy: 0.02)
            try await captureComposition("prototype-paused")
            try await player.play(); try await wait { latest.status == .playing && overlay.animationMediaTime(at: ProcessInfo.processInfo.systemUptime) > paused + 0.6 }
            try await captureComposition("prototype-resumed")
            window.makeKeyAndOrderFront(nil)
            XCTAssertNil(bridge.dismiss(content, window: window, rect: host.bounds))
            try await wait { returned }
            bridge.invalidate(); driver.stop(); host.surface.setPictureInPicturePresentation(false); host.restoreSurface()
            overlay.removeFromSuperview(); overlay.frame = host.bounds; host.addSubview(overlay)
            XCTAssertTrue(host.surface.openGLContext === gl)
            host.tearDown(); overlay.stopSchedulingForTesting(); reader.cancel(); window.close(); await player.shutdown()
        } catch {
            NSLog("[PiP-DANMAKU] failure status=%@ position=%f windowVisible=%d hidden=%d occlusion=%lu surface=%@ hostBounds=%@ surfaceBounds=%@", String(describing: latest.status), latest.position, window.isVisible, NSApp.isHidden, window.occlusionState.rawValue, host.surface.readinessDiagnosticsForTesting, NSStringFromRect(host.bounds), NSStringFromRect(host.surface.bounds))
            bridge.invalidate(); driver.stop(); host.surface.setPictureInPicturePresentation(false); host.restoreSurface()
            host.tearDown(); overlay.stopSchedulingForTesting(); reader.cancel(); window.close(); await player.shutdown(); throw error
        }
    }
}

@MainActor final class PictureInPictureDanmakuGeometryTests: XCTestCase {
    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<250 { if condition() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        throw NSError(domain: "PiPDanmakuGeometry", code: 1)
    }
    private func fixture() -> (NSWindow, NSView, PlayerDanmakuViewport, DanmakuOverlayNSView) {
        let window = NSWindow(contentRect: .init(x: 100, y: 100, width: 800, height: 450), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = window.contentView!
        let videoHost = NSView(frame: root.bounds), video = NSView(frame: root.bounds)
        videoHost.addSubview(video); root.addSubview(videoHost)
        let viewport = PlayerDanmakuViewport(frame: root.bounds)
        let overlay = DanmakuOverlayNSView(frame: viewport.bounds)
        overlay.autoresizingMask = [.width, .height]; viewport.addSubview(overlay); root.addSubview(viewport)
        root.addSubview(NSView(frame: root.bounds))
        return (window, video, viewport, overlay)
    }
    private func update(_ overlay: DanmakuOverlayNSView, status: PlayerStatus = .paused,
                        buffering: Bool = false, seeking: Bool = false) {
        var snapshot = PlayerSnapshot(status: status, position: 1)
        snapshot.positionSampleUptime = ProcessInfo.processInfo.systemUptime
        snapshot.isPausedForCache = buffering; snapshot.isSeeking = seeking
        overlay.update(timeline: .init(comments: [.init(id: "same", time: 1, mode: .scrolling, fontSize: 25, color: 0x00ffff, text: "Retained moving comment")]), timelineRevision: 1,
            snapshot: snapshot, offset: 0, fontScale: 1, opacity: 1, displayArea: .full, density: .medium)
    }
    func testResizeAndReturnKeepExistingCommentClockAndRestoreOrder() async throws {
        let (source, video, viewport, overlay) = fixture()
        let parent = try XCTUnwrap(viewport.superview), originalIndex = parent.subviews.firstIndex(of: viewport)
        let remote = NSWindow(contentRect: .init(x: 100, y: 100, width: 320, height: 180), styleMask: [], backing: .buffered, defer: false)
        remote.isReleasedWhenClosed = false
        defer { overlay.stopSchedulingForTesting(); source.close(); remote.close() }
        update(overlay); try await wait { overlay.activeCommentCount == 1 }
        let root = try XCTUnwrap(overlay.layer?.sublayers?.first), glyph = try XCTUnwrap(root.sublayers?.first)
        let oldSize = glyph.bounds.size
        let oldAnimation = try XCTUnwrap(glyph.animation(forKey: DanmakuOverlayNSView.scrollingAnimationKey) as? CABasicAnimation)
        let oldTime = overlay.animationMediaTime(at: ProcessInfo.processInfo.systemUptime)
        let presentation = PlayerPictureInPictureContentView(video: video, danmaku: viewport)
        remote.contentView = presentation
        presentation.frame = .init(x: 0, y: 0, width: 320, height: 180)
        presentation.layoutSubtreeIfNeeded(); viewport.layoutSubtreeIfNeeded(); overlay.layoutSubtreeIfNeeded()
        XCTAssertTrue(root.sublayers?.contains { $0 === glyph } == true)
        XCTAssertEqual(overlay.activeCommentCount, 1)
        XCTAssertEqual(glyph.bounds.width, oldSize.width * 0.65, accuracy: 0.1)
        XCTAssertEqual(overlay.animationMediaTime(at: ProcessInfo.processInfo.systemUptime), oldTime, accuracy: 0.01)
        let small = try XCTUnwrap(glyph.animation(forKey: DanmakuOverlayNSView.scrollingAnimationKey) as? CABasicAnimation)
        XCTAssertEqual(small.beginTime, oldAnimation.beginTime); XCTAssertEqual(small.duration, oldAnimation.duration)
        XCTAssertEqual((small.fromValue as? NSNumber)?.doubleValue, 320)
        presentation.frame.size = .init(width: 480, height: 270)
        presentation.layoutSubtreeIfNeeded(); overlay.layoutSubtreeIfNeeded()
        XCTAssertEqual(glyph.bounds.width, oldSize.width * 0.75, accuracy: 0.1)
        parent.frame.size = .init(width: 900, height: 500)
        presentation.restoreDanmaku(); presentation.restoreDanmaku()
        overlay.layoutSubtreeIfNeeded()
        XCTAssertTrue(viewport.superview === parent)
        XCTAssertEqual(parent.subviews.firstIndex(of: viewport), originalIndex)
        XCTAssertEqual(viewport.frame, parent.bounds)
        XCTAssertEqual(glyph.bounds.width, oldSize.width, accuracy: 0.1)
        XCTAssertEqual(glyph.bounds.height, oldSize.height, accuracy: 0.1)
        XCTAssertEqual(overlay.activeCommentCount, 1)
        XCTAssertEqual(overlay.animationMediaTime(at: ProcessInfo.processInfo.systemUptime), oldTime, accuracy: 0.01)
        XCTAssertFalse(presentation.isPresentationActive)
    }
    func testSmallWindowReadabilityFloorDoesNotStackExistingComments() async throws {
        let (source, video, viewport, overlay) = fixture()
        source.level = .floating; source.setFrameOrigin(.init(x: 100, y: 120)); source.orderFrontRegardless()
        viewport.frame.size = .init(width: 800, height: 50); overlay.frame = viewport.bounds
        let stream = UUID()
        let first = DanmakuComment(id: "collision-0", time: 0.05, mode: .scrolling, fontSize: 25, color: 0xffffff, text: "ABCDEFGHIJ")
        var timeline = DanmakuTimeline(comments: [first])
        var snapshot = PlayerSnapshot(status: .playing, position: 0)
        snapshot.speed = 4; snapshot.positionSampleUptime = ProcessInfo.processInfo.systemUptime
        overlay.update(timeline: timeline, timelineRevision: 1, snapshot: snapshot,
            offset: 0, fontScale: 1, opacity: 1, displayArea: .full, density: .medium, liveSessionID: stream)
        let remote = NSWindow(contentRect: .init(x: 100, y: 100, width: 320, height: 180), styleMask: [], backing: .buffered, defer: false)
        remote.isReleasedWhenClosed = false
        defer { overlay.stopSchedulingForTesting(); source.close(); remote.close() }
        try await wait { overlay.renderFrame(at: ProcessInfo.processInfo.systemUptime); return overlay.activeCommentCount == 1 }
        let firstGlyph = try XCTUnwrap(overlay.layer?.sublayers?.first?.sublayers?.first)
        // Place the next item just after a safe full-size admission. A font
        // readability floor then makes proportional viewport shrink insufficient.
        let second = DanmakuComment(id: "collision-1", time: first.time + Double(firstGlyph.bounds.width) / 140 + 0.04,
            mode: .scrolling, fontSize: 25, color: 0xffffff, text: "ABCDEFGHIJ")
        timeline = .init(comments: [first, second])
        snapshot.position = overlay.animationMediaTime(at: ProcessInfo.processInfo.systemUptime)
        snapshot.positionSampleUptime = ProcessInfo.processInfo.systemUptime
        overlay.update(timeline: timeline, timelineRevision: 2, snapshot: snapshot,
            offset: 0, fontScale: 1, opacity: 1, displayArea: .full, density: .medium, liveSessionID: stream)
        try await wait { overlay.renderFrame(at: ProcessInfo.processInfo.systemUptime); return overlay.activeCommentCount == 2 }
        try await Task.sleep(nanoseconds: 30_000_000)
        snapshot.status = .paused; snapshot.position = overlay.animationMediaTime(at: ProcessInfo.processInfo.systemUptime)
        snapshot.positionSampleUptime = ProcessInfo.processInfo.systemUptime
        overlay.update(timeline: timeline, timelineRevision: 2, snapshot: snapshot,
            offset: 0, fontScale: 1, opacity: 1, displayArea: .full, density: .medium, liveSessionID: stream)
        let presentation = PlayerPictureInPictureContentView(video: video, danmaku: viewport)
        remote.contentView = presentation; presentation.frame.size = .init(width: 320, height: 180)
        presentation.layoutSubtreeIfNeeded(); overlay.layoutSubtreeIfNeeded()
        let root = try XCTUnwrap(overlay.layer?.sublayers?.first), time = overlay.animationMediaTime(at: ProcessInfo.processInfo.systemUptime)
        XCTAssertEqual(overlay.activeCommentCount, 2, "Resize must retain the admitted comments, not replay the timeline")
        let visible = try (root.sublayers ?? []).filter { !$0.isHidden }.compactMap { layer -> CGRect? in
            let animation = try XCTUnwrap(layer.animation(forKey: DanmakuOverlayNSView.scrollingAnimationKey) as? CABasicAnimation)
            let from = try XCTUnwrap(animation.fromValue as? NSNumber).doubleValue
            let to = try XCTUnwrap(animation.toValue as? NSNumber).doubleValue
            let x = from + (to - from) * max(0, time - animation.beginTime) / animation.duration
            let rect = CGRect(x: x, y: layer.position.y, width: layer.bounds.width, height: layer.bounds.height).intersection(overlay.bounds)
            return rect.isEmpty || rect.isNull ? nil : rect
        }
        XCTAssertFalse(visible.isEmpty)
        for i in visible.indices { for j in visible.indices where j > i { XCTAssertFalse(visible[i].intersects(visible[j])) } }
        presentation.restoreDanmaku()
    }

    func testOwnedRemoteVisibilityStopsOnPauseBufferSeekAndDetach() {
        let (source, video, viewport, overlay) = fixture()
        let remote = NSWindow(contentRect: .init(x: 100, y: 100, width: 400, height: 225), styleMask: [], backing: .buffered, defer: false)
        remote.isReleasedWhenClosed = false
        let presentation = PlayerPictureInPictureContentView(video: video, danmaku: viewport)
        remote.contentView = presentation; presentation.layoutSubtreeIfNeeded()
        defer { presentation.restoreDanmaku(); overlay.stopSchedulingForTesting(); source.close(); remote.close() }
        XCTAssertFalse(remote.occlusionState.contains(.visible))
        update(overlay, status: .playing); XCTAssertTrue(overlay.isDisplayDriverRunning)
        update(overlay, status: .paused); XCTAssertFalse(overlay.isDisplayDriverRunning)
        update(overlay, status: .playing, buffering: true); XCTAssertFalse(overlay.isDisplayDriverRunning)
        update(overlay, status: .playing, seeking: true); XCTAssertFalse(overlay.isDisplayDriverRunning)
        update(overlay, status: .playing); XCTAssertTrue(overlay.isDisplayDriverRunning)
        viewport.removeFromSuperview(); XCTAssertFalse(overlay.isDisplayDriverRunning)
        presentation.addSubview(viewport); update(overlay, status: .playing)
        XCTAssertTrue(overlay.isDisplayDriverRunning)
        presentation.restoreDanmaku()
        XCTAssertFalse(overlay.isDisplayDriverRunning, "Ordinary hidden windows must retain their original throttling")
    }
}

@MainActor final class PictureInPictureDanmakuNativeTests: XCTestCase {
    private func wait(line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<500 { if condition() { return }; try await Task.sleep(nanoseconds: 20_000_000) }
        throw NSError(domain: "PiPDanmakuNative", code: Int(line), userInfo: [NSLocalizedDescriptionKey: "Native PiP condition at line \(line)"])
    }
    private func capture(_ name: String) async throws {
        let directory = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["OKVIDEO_PLAYER_UI_VISUAL_OUTPUT"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let result = directory.appendingPathComponent(name + ".json")
        try? FileManager.default.removeItem(at: result)
        try JSONSerialization.data(withJSONObject: ["name": name]).write(to: directory.appendingPathComponent("request.json"), options: .atomic)
        try await wait { FileManager.default.fileExists(atPath: result.path) }
        let evidence = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: result)) as? [String: Any])
        XCTAssertEqual(evidence["verified"] as? Bool, true)
        let attachment = XCTAttachment(data: try Data(contentsOf: directory.appendingPathComponent(name + ".png")), uniformTypeIdentifier: "public.png")
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func renderer(in view: NSView) -> DanmakuOverlayNSView? {
        if let renderer = view as? DanmakuOverlayNSView { return renderer }
        return view.subviews.lazy.compactMap { self.renderer(in: $0) }.first
    }
    private func logGeometry(_ label: String, overlay: DanmakuOverlayNSView, hosting: NSView) {
        let root = overlay.layer?.sublayers?.first
        let glyphs = (root?.sublayers ?? []).prefix(3).map { glyph -> String in
            let a = glyph.animation(forKey: DanmakuOverlayNSView.scrollingAnimationKey) as? CABasicAnimation
            return "hidden=\(glyph.isHidden) size=\(glyph.bounds.size) model=\(glyph.position) presentation=\(String(describing:glyph.presentation()?.position)) begin=\(a?.beginTime ?? -1) duration=\(a?.duration ?? -1) from=\(String(describing:a?.fromValue)) to=\(String(describing:a?.toValue))"
        }.joined(separator: " | ")
        NSLog("[PiP-GEOMETRY] %@ hosting=%@ overlay=%@ root=%@ media=%f local=%f rate=%f glyphs=%@", label, NSStringFromRect(hosting.bounds), NSStringFromRect(overlay.bounds), NSStringFromRect(root?.frame ?? .zero), overlay.animationMediaTime(at:ProcessInfo.processInfo.systemUptime), root?.convertTime(CACurrentMediaTime(),from:nil) ?? -1, root?.speed ?? -1, glyphs)
    }
    func testProductionSwiftUIOverlayResizePauseSeekReturnAndReplacement() async throws {
        guard let fixture = ProcessInfo.processInfo.environment["OKVIDEO_PIP_FIXTURE"],
              ProcessInfo.processInfo.environment["OKVIDEO_PLAYER_UI_VISUAL_OUTPUT"] != nil else {
            throw XCTSkip("Requires the synthetic fixture and external system-PiP visual acceptance runner")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pip-danmaku-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let xml = directory.appendingPathComponent("synthetic.xml")
        let comments = (0..<240).map { "<d p=\"\(Double($0) * 0.25 + 0.1),1,25,65535,0,0,0,\($0)\">PiP 同步弹幕 \($0)</d>" }.joined()
        try Data(("<i>" + comments + "</i>").utf8).write(to: xml)
        let player = try MPVPlayerClient(teardownMode: .fullDestroy, audioPreference: .init(muted: true), mediaProxyResolver: { _ in .direct })
        try await player.enableLocalRenderDiagnosticsForTesting()
        let state = AppState(environment: nil)
        let coordinator = PlayerPictureInPictureCoordinator { playing, _ in
            Task { if playing { try await player.play() } else { try await player.pause() } }
        }
        state.pictureInPicture = coordinator; state.isPlayerPresented = true
        state.danmaku.autoMatchEnabled = false; state.danmaku.isEnabled = true
        state.danmaku.fontScale = 1; state.danmaku.opacity = 1; state.danmaku.displayArea = .full
        let contentID = DanmakuContentIdentity(configurationID: UUID(), siteKey: "fixture", contentID: "synthetic")
        let source = DanmakuSourceDescriptor(stable: .init(kind: .localBookmark, provider: "local", resourceID: xml.path, displayName: "Synthetic"), runtime: .init(url: xml, runtimeGeneration: 1))
        let context = DanmakuPlaybackContext(ecosystem: .tvBox, contentIdentity: contentID,
            editionIdentity: .init(episode: .init(content: contentID, episodeID: "1", title: "Synthetic"), editionID: "fixture"),
            providedSources: [source], searchCapabilities: [], runtimeGeneration: 1)
        let store = try SQLiteStore(databaseURL: directory.appendingPathComponent("state.sqlite"))
        state.danmaku.begin(context: context, playbackSessionID: UUID(), database: store)
        let controller = PlayerPlaybackWindowController(appState: state); controller.prewarm()
        let window = try XCTUnwrap(controller.windowForTesting)
        window.level = .floating; window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.setContentSize(.init(width: 800, height: 450))
        window.setFrameOrigin(.init(x: 120, y: 140))
        let root = try XCTUnwrap(window.contentView)
        let videoContainer = try XCTUnwrap(root.subviews.compactMap { $0 as? PlayerFullscreenContentView }.first)
        let viewport = try XCTUnwrap(root.subviews.compactMap { $0 as? PlayerDanmakuViewport }.first)
        let host = MPVRenderHostView(player: player, pictureInPicture: coordinator, onError: { XCTFail($0.localizedDescription) }, onSurfaceReady: { _ in }, onSurfaceUnavailable: { _ in })
        host.frame = videoContainer.bounds; host.surface.frame = host.bounds; host.autoresizingMask = [.width, .height]; videoContainer.addSubview(host)
        let hosting = PlayerOverlayHostingView(rootView: PlayerPlaybackDanmakuRoot(appState: state))
        if #available(macOS 13.0, *) { hosting.sizingOptions = [] }
        hosting.frame = viewport.bounds; hosting.autoresizingMask = [.width, .height]; viewport.addSubview(hosting)
        let forwarding = coordinator.objectWillChange.sink { state.objectWillChange.send() }
        defer { forwarding.cancel() }
        var latest = PlayerSnapshot()
        let reader = Task { @MainActor in
            for await event in player.events { if case .snapshot(let snapshot, _) = event {
                latest = snapshot; state.playerSnapshotState.update(snapshot)
                coordinator.update(snapshot: snapshot, title: "Synthetic PiP Danmaku")
            } }
        }
        NSApp.setActivationPolicy(.regular); NSApp.unhide(nil); NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        do {
            try await wait {
                window.level = .floating
                if !window.occlusionState.contains(.visible) {
                    NSApp.unhide(nil); window.orderFrontRegardless()
                }
                root.layoutSubtreeIfNeeded(); host.surface.frame = host.bounds
                host.surface.synchronizeDrawableAfterWindowLayout()
                return host.surface.isReadyForPictureInPicture
            }
            try await player.load(ResolvedMedia(url: URL(fileURLWithPath: fixture), headers: [:], siteKey: "synthetic", sourceName: "Synthetic", episodeName: "PiP Integration"), startPosition: nil, requestID: UUID())
            try await wait { coordinator.canEnter && (self.renderer(in: hosting)?.activeCommentCount ?? 0) > 0 }
            let overlay = try XCTUnwrap(renderer(in: hosting)), gl = host.surface.openGLContext
            coordinator.toggle(); try await wait { coordinator.session.phase == .active && overlay.isDisplayDriverRunning }
            XCTAssertTrue(renderer(in: hosting) === overlay, "Entering PiP must not recreate the SwiftUI overlay")
            logGeometry("entered", overlay: overlay, hosting: hosting)
            window.miniaturize(nil)
            let before = latest.position, frames = host.surface.renderedFramesForTesting
            try await wait { latest.position > before + 0.8 && host.surface.renderedFramesForTesting > frames + 10 }
            logGeometry("playing", overlay: overlay, hosting: hosting)
            try await capture("integration-playing-hidden-main")
            XCTAssertTrue(overlay.isDisplayDriverRunning)
            try await player.pause(); try await wait { latest.status == .paused && !overlay.isDisplayDriverRunning }
            logGeometry("paused-before-resize", overlay: overlay, hosting: hosting)
            let time = overlay.animationMediaTime(at: ProcessInfo.processInfo.systemUptime)
            try await Task.sleep(nanoseconds: 300_000_000)
            XCTAssertEqual(overlay.animationMediaTime(at: ProcessInfo.processInfo.systemUptime), time, accuracy: 0.02)
            let composition = try XCTUnwrap(host.surface.superview as? PlayerPictureInPictureContentView)
            if let remoteParent = composition.superview {
                XCTAssertEqual(composition.frame.size.width, remoteParent.bounds.width, accuracy: 1)
                XCTAssertEqual(composition.frame.size.height, remoteParent.bounds.height, accuracy: 1)
            }
            let oldSize = composition.frame.size
            composition.setFrameSize(.init(width: 320, height: 180)); composition.layoutSubtreeIfNeeded(); overlay.layoutSubtreeIfNeeded()
            XCTAssertEqual(overlay.animationMediaTime(at: ProcessInfo.processInfo.systemUptime), time, accuracy: 0.02)
            XCTAssertTrue(renderer(in: hosting) === overlay)
            composition.setFrameSize(oldSize); composition.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 300_000_000)
            logGeometry("paused-after-resize", overlay: overlay, hosting: hosting)
            try await capture("integration-paused")
            try await player.setSpeed(2); try await player.play()
            try await wait { latest.status == .playing && latest.speed == 2 && overlay.isDisplayDriverRunning }
            try await player.seek(to: 20)
            try await wait { latest.position > 20 && !latest.isSeeking && overlay.activeCommentCount > 0 }
            let now = ProcessInfo.processInfo.systemUptime
            XCTAssertEqual(overlay.animationMediaTime(at: now), latest.position + max(0, now - (latest.positionSampleUptime ?? now)) * latest.speed, accuracy: 0.4)
            try await capture("integration-rate-and-seek")
            coordinator.returnToPlayer(); try await wait { !coordinator.isPresented && host.surface.window === window }
            XCTAssertTrue(viewport.superview === root); XCTAssertEqual(viewport.frame, root.bounds)
            XCTAssertFalse(window.isMiniaturized); XCTAssertEqual(state.danmaku.fontScale, 1)
            XCTAssertTrue(renderer(in: hosting) === overlay); XCTAssertTrue(host.surface.openGLContext === gl)
            try await wait { coordinator.canEnter }; coordinator.toggle()
            try await wait { coordinator.session.phase == .active }
            window.performClose(nil); XCTAssertFalse(window.isVisible)
            let next = latest.position; try await wait { latest.position > next + 0.8 && overlay.isDisplayDriverRunning }
            coordinator.playerWillChange(to: UUID())
            XCTAssertFalse(coordinator.isPresented); XCTAssertTrue(viewport.superview === root)
            XCTAssertTrue(host.surface.superview === host)
            state.danmaku.endSession(); coordinator.end(); host.tearDown(); reader.cancel(); window.close(); await player.shutdown()
        } catch {
            NSLog("[PiP-DANMAKU-INTEGRATION] status=%@ time=%f phase=%@ overlay=%d surface=%@ window=%@ visible=%d mini=%d occlusion=%lu host=%@ drawable=%@", String(describing: latest.status), latest.position, String(describing: coordinator.session.phase), renderer(in: hosting)?.activeCommentCount ?? -1, host.surface.readinessDiagnosticsForTesting, NSStringFromRect(window.frame), window.isVisible, window.isMiniaturized, window.occlusionState.rawValue, NSStringFromRect(host.bounds), NSStringFromRect(host.surface.bounds))
            state.danmaku.endSession(); coordinator.end(); host.tearDown(); reader.cancel(); window.close(); await player.shutdown(); throw error
        }
    }
}
