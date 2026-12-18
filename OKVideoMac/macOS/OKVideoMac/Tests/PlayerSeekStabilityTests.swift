import AppKit
import XCTest
import OKVideoCore
import OKVideoPersistence
@testable import OKVideoMac

@MainActor final class PlayerSeekStabilityTests: XCTestCase {
    func testRelativeSeekAccumulatesPendingIntentWithoutChangingConfirmedProgress() {
        let state = AppState(environment: nil)
        let configuration = StoredConfiguration(name: "Seek fixture", sourceKind: .pasted, rawData: Data("{}".utf8))
        state.seedHistoryPlaybackForTesting(configuration: configuration, position: 20, duration: 600)
        let first = UUID(), second = UUID(), last = UUID()
        XCTAssertEqual(state.relativeSeekTarget(by: 30), 50)
        state.playerSnapshotState.beginSeek(id: first, target: 50)
        XCTAssertEqual(state.relativeSeekTarget(by: 30), 80)
        state.playerSnapshotState.beginSeek(id: second, target: 80)
        XCTAssertEqual(state.relativeSeekTarget(by: -10), 70)
        state.playerSnapshotState.beginSeek(id: last, target: 70)
        state.playerSnapshotState.update(sample(50, id: first, target: 50, phase: .completed))
        XCTAssertEqual(state.relativeSeekTarget(by: 30), 100, "A stale completion cannot replace the latest intent")
        XCTAssertEqual(state.playerSnapshot.position, 20, "Pending commands are not watched history")
        state.playerSnapshotState.update(sample(68, id: last, target: 70, phase: .completed))
        XCTAssertEqual(state.relativeSeekTarget(by: 30), 98, "Use the actual keyframe once the current seek completes")
    }

    func testRelativeSeekClampsAndDiscardsFailedOrReplacedIntent() {
        let state = AppState(environment: nil)
        let configuration = StoredConfiguration(name: "Seek fixture", sourceKind: .pasted, rawData: Data("{}".utf8))
        state.seedHistoryPlaybackForTesting(configuration: configuration, position: 20, duration: 600)
        let failed = UUID()
        state.playerSnapshotState.beginSeek(id: failed, target: 590)
        XCTAssertEqual(state.relativeSeekTarget(by: 30), 600)
        XCTAssertEqual(state.relativeSeekTarget(by: -900), 0)
        state.playerSnapshotState.failSeek(id: failed)
        XCTAssertEqual(state.relativeSeekTarget(by: 30), 50)
        state.playerSnapshotState.beginSeek(id: UUID(), target: 400)
        state.transitionHistoryForTesting()
        XCTAssertNil(state.playerSnapshotState.pendingSeekTarget)
        XCTAssertEqual(state.relativeSeekTarget(by: 30), 30, "A replacement file starts from its own position")
    }

    func testFailedTailSeekDoesNotOverwriteTheLastConfirmedResumePosition() {
        var snapshot = PlayerSnapshot(status: .playing, position: 120, duration: 600)
        snapshot.positionSampleUptime = 1
        snapshot.seekTransaction = .init(id: UUID(), target: 590)
        PlayerSeekCompletionPolicy.recordTimelinePosition(600, now: 2, snapshot: &snapshot)
        XCTAssertEqual(snapshot.position, 120)
        XCTAssertEqual(snapshot.positionSampleUptime, 1)
        snapshot.seekTransaction?.phase = .failed
        snapshot.status = .failed("Synthetic media read failure")
        PlayerSeekCompletionPolicy.recordTimelinePosition(600, now: 3, snapshot: &snapshot)
        XCTAssertEqual(snapshot.position, 120, "A late native EOF event is not watched progress")
        // An explicit fresh load or a completed seek can advance history again.
        snapshot.seekTransaction = nil
        snapshot.status = .playing
        PlayerSeekCompletionPolicy.recordTimelinePosition(121, now: 4, snapshot: &snapshot)
        XCTAssertEqual(snapshot.position, 121)
        snapshot.seekTransaction = .init(id: UUID(), target: 300, phase: .completed)
        PlayerSeekCompletionPolicy.recordTimelinePosition(298, now: 5, snapshot: &snapshot)
        XCTAssertEqual(snapshot.position, 298)
    }
    func testFiniteBridgeCallbacksRetainNetworkBufferingAcrossNeutralSourceNames() {
        for format in ["mp4", "video/mp4", "mkv", "application/octet-stream"] {
            var media = ResolvedMedia(url: URL(string: "http://127.0.0.1:19978/v1/media-sessions/fixture")!,
                headers: HTTPHeaders(), format: format, siteKey: "synthetic", sourceName: "Unrelated label",
                episodeName: "Fixture", transportProfile: .tvBox)
            XCTAssertTrue(MPVByteSourceRegistry.accepts(media))
            let options = MPVTVBoxPlaybackPolicy.loadCommand(for: media, sourceOverride: "okvideo-bytes://fixture").last!
            for required in ["cache=yes", "cache-pause=yes", "cache-pause-initial=yes", "cache-pause-wait=3", "demuxer-hysteresis-secs=30", "demuxer-max-bytes=128MiB", "demuxer-max-back-bytes=32MiB"] {
                XCTAssertTrue(options.contains(required), required)
            }
            media.sourceName = "Renamed source"
            XCTAssertEqual(MPVTVBoxPlaybackPolicy.loadCommand(for: media, sourceOverride: "okvideo-bytes://fixture").last!, options)
            XCTAssertFalse(MPVTVBoxPlaybackPolicy.loadCommand(for: media).last!.contains("cache-pause-wait=3"),
                "An unsupported byte source falling back to native HTTP must retain its original buffering")
            for excluded in ["hls", "dash", "mpegts"] {
                media.format = excluded
                XCTAssertFalse(MPVTVBoxPlaybackPolicy.loadCommand(for: media).last!.contains("cache-pause-wait=3"))
            }
        }
    }
    private func sample(_ position: Double, id: UUID? = nil, target: Double = 300,
                        phase: PlayerSeekTransaction.Phase = .pending) -> PlayerSnapshot {
        var value = PlayerSnapshot(status: .playing, position: position, duration: 600,
                                   isSeeking: phase == .pending && id != nil)
        if let id { value.seekTransaction = .init(id: id, target: target, phase: phase) }
        return value
    }
    func testCommandAcceptanceAndOldPositionsCannotReleaseTarget() {
        let state = PlayerSnapshotState(snapshot: sample(20)), id = UUID()
        state.beginSeek(id: id, target: 300)
        for position in [20.0, 20.1, 20.2, 299.0] {
            state.update(sample(position, id: id))
            XCTAssertEqual(state.displayedPosition, 300)
            XCTAssertEqual(state.pendingSeekTarget, 300)
            XCTAssertEqual(state.snapshot.position, position, "Real history time must never be replaced with UI intent")
        }
        state.update(sample(300.03, id: id, phase: .completed))
        XCTAssertNil(state.pendingSeekTarget)
        XCTAssertEqual(state.displayedPosition, 300.03)
        state.update(sample(300.13, id: id, phase: .completed))
        XCTAssertEqual(state.displayedPosition, 300.13)
    }
    func testRepeatedSameTargetAndLateFailureBelongToTheirOperation() {
        let state = PlayerSnapshotState(snapshot: sample(20)), first = UUID(), last = UUID()
        state.beginSeek(id: first, target: 300)
        state.beginSeek(id: last, target: 300)
        state.update(sample(300, id: first, phase: .completed))
        state.failSeek(id: first)
        var oldFailure = sample(20, id: first, phase: .failed)
        oldFailure.status = .failed("Superseded network failure")
        state.update(oldFailure)
        XCTAssertEqual(state.snapshot.status, .playing, "Old errors must not flash over the new operation")
        XCTAssertEqual(state.pendingSeekTarget, 300)
        XCTAssertEqual(state.requestedSeek?.id, last)
        state.update(sample(300.02, id: last, phase: .completed))
        XCTAssertNil(state.pendingSeekTarget)
        state.update(sample(21, id: first))
        state.update(sample(21, id: last))
        XCTAssertEqual(state.displayedPosition, 300.02, "Queued old and pending events cannot undo confirmation")
    }
    func testLatestTargetWinsAcrossRapidForwardAndBackwardSeeks() {
        let state = PlayerSnapshotState(snapshot: sample(20))
        let operations = [UUID(), UUID(), UUID()]
        for (id, target) in zip(operations, [300.0, 400, 100]) { state.beginSeek(id: id, target: target) }
        for id in operations.dropLast() {
            state.update(sample(400, id: id, phase: .completed))
            XCTAssertEqual(state.displayedPosition, 100)
        }
        state.update(sample(100, id: operations.last!, target: 100, phase: .completed))
        XCTAssertEqual(state.displayedPosition, 100)
        XCTAssertNil(state.pendingSeekTarget)
    }
    func testFailureAndReplacementReleaseOnlyCurrentPresentation() {
        let state = PlayerSnapshotState(snapshot: sample(20)), id = UUID()
        state.beginSeek(id: id, target: 300)
        state.failSeek(id: id)
        XCTAssertNil(state.pendingSeekTarget)
        XCTAssertEqual(state.displayedPosition, 20)
        state.beginSeek(id: UUID(), target: 400)
        state.resetSeek()
        state.update(sample(0))
        XCTAssertNil(state.requestedSeek)
        XCTAssertEqual(state.displayedPosition, 0)
    }
    func testNativeCompletionAcceptsAdvancingTimeButRejectsBusyOrOldSeek() {
        XCTAssertTrue(PlayerSeekCompletionPolicy.accepts(target: 300, position: 295, nativeSeeking: false, pausedForCache: false, seekRestarted: true))
        for flags in [(true, false, true), (false, true, true), (false, false, false)] {
            XCTAssertFalse(PlayerSeekCompletionPolicy.accepts(target: 300, position: 300, nativeSeeking: flags.0, pausedForCache: flags.1, seekRestarted: flags.2))
        }
        XCTAssertTrue(PlayerSeekCompletionPolicy.accepts(target: 300, position: 300.04, nativeSeeking: false, pausedForCache: false, seekRestarted: true))
        // Regression: the reported 4K stream resumed past the requested time.
        // Native completion must hand the UI its actual frame, not wait forever
        // for a timestamp that playback has already passed.
        let state = PlayerSnapshotState(snapshot: sample(9.206)), id = UUID()
        state.beginSeek(id: id, target: 468.873)
        XCTAssertTrue(PlayerSeekCompletionPolicy.accepts(target: 468.873, position: 482.526,
            nativeSeeking: false, pausedForCache: false, seekRestarted: true))
        state.update(sample(482.526, id: id, target: 468.873, phase: .completed))
        XCTAssertNil(state.pendingSeekTarget)
        XCTAssertEqual(state.displayedPosition, 482.526)
        for format in [nil, "mov", "hls"] as [String?] {
            XCTAssertEqual(MPVPlayerClient.seekCommand(to: 300.125, demuxerFormat: format), ["seek", "300.125", "absolute+keyframes"])
        }
        XCTAssertEqual(MPVPlayerClient.seekCommand(to: 300.125, demuxerFormat: "dash"), ["seek", "300.125", "absolute+exact"])
    }
    func testRestartWithReadFailureOrEOFDoesNotConfirmSeek() {
        XCTAssertFalse(PlayerSeekCompletionPolicy.accepts(target: 600, position: 9000,
            nativeSeeking: false, pausedForCache: false, seekRestarted: true, nativeEOF: true))
        XCTAssertFalse(PlayerSeekCompletionPolicy.accepts(target: 600, position: 600,
            nativeSeeking: false, pausedForCache: false, seekRestarted: true, readFailed: true))
        XCTAssertTrue(PlayerSeekCompletionPolicy.accepts(target: 600, position: 598,
            nativeSeeking: false, pausedForCache: false, seekRestarted: true))
    }
    func testExplicitlyUnseekableStreamRejectsControlsWithoutRejectingUnknownStartup() {
        XCTAssertFalse(PlayerSeekPolicy.allows(nativeSeekable: false))
        XCTAssertFalse(PlayerSeekPolicy.allows(nativeSeekable: true, explicitlyUnsupported: true))
        XCTAssertTrue(PlayerSeekPolicy.allows(nativeSeekable: true))
        XCTAssertTrue(PlayerSeekPolicy.allows(nativeSeekable: nil))
    }
    func testSeekTimeoutPreservesPlaybackAndReleasesOnlyOptimisticTarget() {
        for status in [PlayerStatus.playing, .paused, .buffering, .failed("Actual media error")] {
            let id = UUID()
            var original = sample(22, id: id)
            original.status = status; original.seekTarget = 300
            let result = PlayerSeekPolicy.timeout(original, message: "Seek timed out")
            XCTAssertEqual(result.status, status)
            XCTAssertEqual(result.position, 22)
            XCTAssertEqual(result.seekTransaction?.phase, .failed)
            XCTAssertEqual(result.seekTransaction?.failureReason, "Seek timed out")
            XCTAssertEqual(result.seekTransaction?.awaitsNativeCompletion, true)
            XCTAssertFalse(result.isSeeking)
            let state = PlayerSnapshotState(snapshot: original)
            state.beginSeek(id: id, target: 300); state.update(result)
            XCTAssertEqual(state.displayedPosition, 22)
            XCTAssertNil(state.pendingSeekTarget)
            state.update(sample(301, id: id, phase: .completed))
            XCTAssertEqual(state.displayedPosition, 301)
        }
    }
    func testSeekWaitAllowsNativeRestartAndGrowingBufferBeyondOriginalDeadline() {
        var wait = PlayerSeekWaitPolicy(started: 0)
        XCTAssertFalse(wait.expired(now: 10, restarted: false, buffered: 60), "Old cached media is not current seek progress")
        XCTAssertFalse(wait.expired(now: 11, restarted: true, buffered: 0.2))
        XCTAssertFalse(wait.expired(now: 15, restarted: true, buffered: 1.2))
        XCTAssertFalse(wait.expired(now: 19, restarted: true, buffered: 3.1), "A growing buffer must not flash a failed seek before playback resumes")
        XCTAssertFalse(wait.expired(now: 33, restarted: true, buffered: 3.1))
        XCTAssertTrue(wait.expired(now: 34, restarted: true, buffered: 3.1), "A stopped buffer still has a bounded stall deadline")
    }

    func testSeekWaitRejectsStallsAndHasAbsoluteLimitDespiteProgress() {
        var stalled = PlayerSeekWaitPolicy(started: 0)
        XCTAssertTrue(stalled.expired(now: 15, restarted: false, buffered: 500))
        var invalid = PlayerSeekWaitPolicy(started: 0)
        XCTAssertFalse(invalid.expired(now: 1, restarted: true, buffered: .nan))
        XCTAssertTrue(invalid.expired(now: 16, restarted: true, buffered: .infinity))
        var progressing = PlayerSeekWaitPolicy(started: 0)
        for time in 1..<60 { XCTAssertFalse(progressing.expired(now: Double(time), restarted: true, buffered: Double(time))) }
        XCTAssertTrue(progressing.expired(now: 60, restarted: true, buffered: 60))
        var next = PlayerSeekWaitPolicy(started: 100)
        XCTAssertFalse(next.expired(now: 101, restarted: false, buffered: nil), "A new operation owns a new deadline")
    }
    func testDemandedBytesExtendOnlyTheStallDeadlineBeforeRestart() {
        var wait = PlayerSeekWaitPolicy(started: 0)
        XCTAssertFalse(wait.expired(now: 12, restarted: false, buffered: 90, delivered: 4))
        XCTAssertFalse(wait.expired(now: 22, restarted: false, buffered: 100, delivered: 8))
        XCTAssertFalse(wait.expired(now: 36, restarted: false, buffered: 110, delivered: 8))
        XCTAssertTrue(wait.expired(now: 37, restarted: false, buffered: 120, delivered: 8))
        var growing = PlayerSeekWaitPolicy(started: 0)
        for n in 1..<60 {
            XCTAssertFalse(growing.expired(now: Double(n), restarted: false, buffered: nil, delivered: UInt64(n)))
        }
        XCTAssertTrue(growing.expired(now: 60, restarted: false, buffered: nil, delivered: 60))
    }

    func testTimedOutSeekRequiresCurrentUninterruptedTimelineEvidence() {
        var owner = PlayerSeekActivityOwner()
        owner.begin(request: 1, seek: 2, superseding: 280)
        XCTAssertFalse(owner.matchesTarget(300, position: 280.3))
        XCTAssertFalse(PlayerSeekCompletionPolicy.accepts(target: 300, position: 20,
            nativeSeeking: false, pausedForCache: false, seekRestarted: true))
        for position in [300.0, 300.1, 300.2] {
            XCTAssertFalse(owner.confirmsProgress(request: 1, seek: 2, target: 300, position: position, eligible: true))
        }
        owner.markStarted(request: 1, seek: 2)
        for position in [20.0, 280, 300, 300, 300.1, 299.8, 300] {
            XCTAssertFalse(owner.confirmsProgress(request: 1, seek: 2, target: 300, position: position, eligible: true))
        }
        XCTAssertFalse(owner.confirmsProgress(request: 1, seek: 2, target: 300, position: 300.1, eligible: false))
        for position in [300.1, 300.2] {
            XCTAssertFalse(owner.confirmsProgress(request: 1, seek: 2, target: 300, position: position, eligible: true))
        }
        XCTAssertFalse(owner.confirmsProgress(request: 1, seek: 1, target: 300, position: 300.3, eligible: true))
        XCTAssertTrue(owner.confirmsProgress(request: 1, seek: 2, target: 300, position: 300.3, eligible: true))
        owner.begin(request: 1, seek: 3)
        owner.markRestarted(request: 1, seek: 2)
        XCTAssertFalse(owner.hasRestarted(request: 1, seek: 3))
        XCTAssertFalse(owner.confirmsProgress(request: 1, seek: 2, target: 300, position: 300.4, eligible: true))
        owner.reset()
        XCTAssertNil(owner.generation(request: 1))
    }

    func testQueuedEOFRequiresBothCurrentGenerationsAndLiveNativeEOF() {
        for entry in [(1, 2, true), (2, 1, true), (2, 2, false), (2, 2, true)] {
            XCTAssertEqual(MPVKeepOpenEOFPolicy.ownsSignal(request: UInt64(entry.0), seek: UInt64(entry.1),
                currentRequest: 2, currentSeek: 2, nativeEOF: entry.2), entry.0 == 2 && entry.1 == 2 && entry.2)
        }
    }

    func testMissingEndGuardCannotAuthorizeHistoryAfterUITimeout() {
        let timedOut = PlayerSeekPolicy.timeout(sample(20, id: UUID(), target: 300), message: "timeout")
        XCTAssertFalse(PlayerPostSeekEndGuard().permitsHistory(timedOut, requestGeneration: 1))
        XCTAssertEqual(timedOut.position, 20)
    }

    func testNativeMatroskaAndUnseekableWarningsRemainDiagnosableWithoutRawText() {
        XCTAssertEqual(PlayerSeekReadDiagnostics.property("file-format", value: "mkv"), "mkv")
        for text in ["Cannot seek in this stream.", "You can force it with '--force-seekable=yes'."] {
            XCTAssertEqual(PlayerSeekReadDiagnostics.warning(prefix: "cplayer", level: 20, text: text),
                           "component=cplayer severity=error issue=not_seekable")
        }
    }

}


/// Explicit opt-in acceptance of a caller-supplied media URL. Credentials and
/// frames remain in the caller's private evidence directory, never fixtures.
@MainActor final class PlayerSeekNativeAcceptanceTests: XCTestCase {
    private func wait(_ seconds: Double = 35, _ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !condition(), ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(condition(), "Native playback condition did not complete")
        if !condition() { throw NSError(domain: "SeekAcceptance", code: 1) }
    }
    private func capture(_ surface: MPVOpenGLView, at output: URL) async throws -> Data {
        var bitmap: NSBitmapImageRep?
        surface.captureFrameForTesting = { bitmap = $0 }
        surface.needsDisplay = true
        try await wait(5) { bitmap != nil }
        let image = try XCTUnwrap(bitmap)
        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        try png.write(to: output)
        return png
    }
    func testRemoteSeekRendersNewFramesAndAdvancesAudio() async throws {
        guard let input = ProcessInfo.processInfo.environment["OKVIDEO_SEEK_ACCEPTANCE_INPUT"] else {
            throw XCTSkip("Requires explicit private acceptance input")
        }
        struct Input: Decodable {
            let url: URL; let targets: [Double]; let output: URL
            let format: String?; let sustainedSeconds: Double?; let rapidTargets: [Double]?
            let headers: [String: String]?; let verifyDeferred: Bool?
        }
        let inputData = try JSONDecoder().decode(Input.self, from: Data(contentsOf: URL(fileURLWithPath: input)))
        let player = try MPVPlayerClient(teardownMode: .fullDestroy, audioPreference: .init(muted: true), mediaProxyResolver: { _ in .direct })
        var ready = false, startedForeground = false, latest = PlayerSnapshot()
        var failures: [String] = []
        var records: [[String: Any]] = []
        let reader = Task { @MainActor in
            for await event in player.events {
                if case .snapshot(let value, _) = event { latest = value }
                if case .snapshot(let value, _) = event, case .failed = value.status { failures.append("native playback failure") }
            }
        }
        let window = NSWindow(contentRect: .init(x: 100, y: 100, width: 960, height: 540), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Playback seek verification"
        // Match the production layer-backed composition and stable render host.
        // A bare OpenGL view as the window's content uses a different AppKit
        // presentation path and cannot measure the shipping window's cadence.
        let composition = PlayerFullscreenContentView(frame: .init(x: 0, y: 0, width: 960, height: 540))
        let renderHost = MPVRenderHostView(player: player, pictureInPicture: nil,
            onError: { _ in failures.append("render failure") }, onSurfaceReady: { _ in ready = true }, onSurfaceUnavailable: { _ in })
        renderHost.frame = composition.bounds
        renderHost.autoresizingMask = [.width, .height]
        composition.addSubview(renderHost)
        let surface = renderHost.surface
        surface.frame = renderHost.bounds
        surface.collectRenderTimingsForTesting = true
        window.contentView = composition; window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        NSApp.setActivationPolicy(.regular); NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); window.orderFrontRegardless()
        let request = UUID()
        defer {
            let timings = surface.renderTimingsForTesting.map { $0.split(separator: ",").compactMap { Double($0) } }
            let renderSeconds = timings.compactMap { $0.count > 3 ? $0[2] : nil }.sorted()
            let swapSeconds = timings.compactMap { $0.count > 3 ? $0[3] : nil }.sorted()
            let report: [String: Any] = ["records": records, "failures": failures, "position": latest.position, "isSeeking": latest.isSeeking,
                "renderUpdates": surface.renderUpdatesForTesting, "skippedFrames": surface.skippedFramesForTesting,
                "renderMedianSeconds": renderSeconds.isEmpty ? 0 : renderSeconds[renderSeconds.count / 2],
                "swapMedianSeconds": swapSeconds.isEmpty ? 0 : swapSeconds[swapSeconds.count / 2],
                "startedForeground": startedForeground, "screenMaxFPS": window.screen?.maximumFramesPerSecond ?? 0]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: inputData.output.appendingPathComponent("render-report.json"))
            }
        }
        do {
            try await wait(5) { ready }
            // A background/occluded window may be presentation-throttled by
            // AppKit. Validate the visible foreground prerequisite separately
            // from the playback timing assertions below.
            let foregroundDeadline = ProcessInfo.processInfo.systemUptime + 60
            while !(NSApp.isActive && window.isKeyWindow && window.isVisible),
                  ProcessInfo.processInfo.systemUptime < foregroundDeadline {
                // Activation can be ignored while XCTest's app is finishing
                // launch. Use the same acquisition as the native journey
                // fixture, while retaining the foreground gate and deadline.
                NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
                window.makeKeyAndOrderFront(nil)
                try await Task.sleep(nanoseconds: 180_000_000)
            }
            guard NSApp.isActive && window.isKeyWindow && window.isVisible else {
                records.append(["phase": "foreground-unavailable", "active": NSApp.isActive,
                    "keyWindow": window.isKeyWindow, "visible": window.isVisible])
                XCTFail("Native rendering requires an active, visible key window")
                throw NSError(domain: "SeekAcceptanceForeground", code: 1)
            }
            startedForeground = true
            var media = ResolvedMedia(url: inputData.url, headers: HTTPHeaders(inputData.headers ?? [:]), siteKey: "seek-acceptance", sourceName: "Acceptance", episodeName: "Media")
            media.transportProfile = .tvBox
            media.format = inputData.format
            let loadStarted = ProcessInfo.processInfo.systemUptime
            try await player.load(media, startPosition: nil, requestID: request)
            try await player.play()
            try await wait(60) { latest.position > 0.5 && surface.renderedFramesForTesting > 10
                && (latest.isSeekable == true || (inputData.verifyDeferred == true && latest.canVerifySeekRange)) }
            if latest.isSeekable != true {
                let position = latest.position
                let ready = try await MPVByteSource.verifySeekRange(media)
                XCTAssertTrue(ready)
                guard ready else { throw NSError(domain: "RangeVerification", code: 1) }
                records.append(["phase": "range-recheck", "retainedPosition": position])
                try await player.load(media, startPosition: position, requestID: request)
                try await player.play()
                try await wait(40) { latest.isSeekable == true && latest.position > position }
            }
            let path = await player.diagnosticPropertyForTesting("path") ?? ""
            if MPVByteSourceRegistry.accepts(media) { XCTAssertTrue(path.hasPrefix("okvideo-bytes://"), "Finite bridge acceptance must exercise the byte source") }
            records.append(["phase": "startup", "elapsed": ProcessInfo.processInfo.systemUptime - loadStarted, "byteSource": path.hasPrefix("okvideo-bytes://")])
            var previousImage = try await capture(surface, at: inputData.output.appendingPathComponent("initial.png"))
            for (index, target) in inputData.targets.enumerated() {
                let transaction = UUID(), started = ProcessInfo.processInfo.systemUptime
                try await player.seek(to: target, transactionID: transaction, playbackRequestID: request)
                try await wait { latest.seekTransaction?.id == transaction && latest.seekTransaction?.phase == .completed && !latest.isSeeking && abs(latest.position - target) < 20 }
                let position = latest.position, frames = surface.renderedFramesForTesting
                let beforeAudio = Double(await player.diagnosticPropertyForTesting("audio-pts") ?? "")
                try await wait(15) { latest.position > position + 5 && surface.renderedFramesForTesting > frames + 40 }
                let afterAudio = Double(await player.diagnosticPropertyForTesting("audio-pts") ?? "")
                let frame = try await capture(surface, at: inputData.output.appendingPathComponent("target-\(index).png"))
                XCTAssertNotEqual(frame, previousImage, "Seek must render a new video frame")
                XCTAssertGreaterThan(try XCTUnwrap(afterAudio) - XCTUnwrap(beforeAudio), 4, "Audio clock must advance after seek")
                XCTAssertEqual(try XCTUnwrap(afterAudio), latest.position, accuracy: 2, "Audio must belong to the displayed position")
                records.append(["target": target, "landed": position, "advancedTo": latest.position, "renderedFrames": surface.renderedFramesForTesting - frames, "audioBefore": beforeAudio ?? -1, "audioAfter": afterAudio ?? -1, "elapsed": ProcessInfo.processInfo.systemUptime - started])
                previousImage = frame
            }
            if let targets = inputData.rapidTargets, let final = targets.last {
                let started = ProcessInfo.processInfo.systemUptime
                var finalID = UUID()
                for target in targets {
                    finalID = UUID()
                    try await player.seek(to: target, transactionID: finalID, playbackRequestID: request)
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                try await wait { latest.seekTransaction?.id == finalID && latest.seekTransaction?.phase == .completed && abs(latest.position-final) < 20 }
                let before = latest.position, frames = surface.renderedFramesForTesting
                try await wait(15) { latest.position > before+5 && surface.renderedFramesForTesting > frames+40 }
                records.append(["phase": "rapid", "elapsed": ProcessInfo.processInfo.systemUptime-started, "target": final, "landed": latest.position])
            }
            // A paused seek must update the image without silently resuming.
            try await player.pause()
            let pausedTarget = try XCTUnwrap(inputData.targets.last), pausedID = UUID()
            try await player.seek(to: pausedTarget, transactionID: pausedID, playbackRequestID: request)
            try await wait { latest.seekTransaction?.id == pausedID && latest.seekTransaction?.phase == .completed && !latest.isSeeking }
            XCTAssertEqual(latest.status, .paused)
            let pausedPosition = latest.position
            try await Task.sleep(nanoseconds: 700_000_000)
            XCTAssertEqual(latest.position, pausedPosition, accuracy: 0.1)
            try await player.play()
            try await wait(10) { latest.position > pausedPosition + 2 }
            if let duration = inputData.sustainedSeconds, duration >= 10 {
                let before = latest.position, frames = surface.renderedFramesForTesting
                let audioBefore = Double(await player.diagnosticPropertyForTesting("audio-pts") ?? "") ?? -1
                let fpsValue = await player.diagnosticPropertyForTesting("container-fps")
                let frameBefore = await player.diagnosticPropertyForTesting("estimated-frame-number")
                let fps = try XCTUnwrap(Double(fpsValue ?? ""))
                XCTAssertGreaterThan(fps, 0)
                let videoBefore = try XCTUnwrap(Double(frameBefore ?? "")) / fps
                let start = ProcessInfo.processInfo.systemUptime
                try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                let wall = ProcessInfo.processInfo.systemUptime - start
                let audioAfter = Double(await player.diagnosticPropertyForTesting("audio-pts") ?? "") ?? -1
                let frameAfter = await player.diagnosticPropertyForTesting("estimated-frame-number")
                let videoAfter = try XCTUnwrap(Double(frameAfter ?? "")) / fps
                records.append(["phase": "sustained", "wallSeconds": wall, "advance": latest.position-before, "audioAdvance": audioAfter-audioBefore, "videoAdvance": videoAfter-videoBefore, "frames": surface.renderedFramesForTesting-frames])
                XCTAssertGreaterThanOrEqual(latest.position-before, duration-5)
                XCTAssertGreaterThanOrEqual(audioAfter-audioBefore, duration-5)
                XCTAssertGreaterThanOrEqual(videoAfter-videoBefore, duration-5)
                XCTAssertGreaterThan(surface.renderedFramesForTesting-frames, Int(duration*15))
            }
            XCTAssertTrue(failures.isEmpty)
        } catch {
            failures.append("acceptance did not complete")
            reader.cancel(); surface.tearDown(); window.close(); await player.shutdown(); throw error
        }
        reader.cancel(); surface.tearDown(); window.close(); await player.shutdown()
    }
}
