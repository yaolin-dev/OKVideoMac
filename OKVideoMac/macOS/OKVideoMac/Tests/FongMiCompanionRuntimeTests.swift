import Foundation
import OKVideoCore
import XCTest
@testable import OKVideoMac

final class FongMiCompanionRuntimeTests: XCTestCase {
    private func runtime(_ fixture: CompanionFixture) -> FongMiCompanionRuntime {
        FongMiCompanionRuntime(prepare: {
            .init(generation: "owned-generation", directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        }, command: { generation, arguments, _ in
            guard generation == "owned-generation" else { throw CancellationError() }
            return try await fixture.command(arguments)
        }, http: fixture)
    }

    func testDiscoversOfficialServerAfterBothBridgePortsAndReusesVerifiedProcess() async throws {
        let fixture = CompanionFixture()
        let runtime = runtime(fixture)
        let first = try await runtime.ensureReady()
        XCTAssertEqual(first.guestPort, 9980)
        XCTAssertEqual(first.processID, "100")
        let second = try await runtime.ensureReady()
        XCTAssertEqual(first, second)
        let calls = await fixture.commands
        XCTAssertEqual(calls.filter { $0.starts(with: ["forward", "tcp:0"]) }.count, 3)
        XCTAssertEqual(calls.filter { $0.starts(with: ["forward", "--remove"]) }.count, 2)
        XCTAssertFalse(calls.contains { $0.first == "install" })
        await runtime.invalidate()
        let final = await fixture.commands
        XCTAssertEqual(final.filter { $0.starts(with: ["forward", "--remove"]) }.count, 3)
    }

    func testProcessRestartRetiresPreviousForwardBeforeRebinding() async throws {
        let fixture = CompanionFixture(), runtime = runtime(fixture)
        let first = try await runtime.ensureReady()
        await fixture.restart()
        let next = try await runtime.ensureReady()
        XCTAssertNotEqual(first.processID, next.processID)
        XCTAssertNotEqual(first.url, next.url)
        let calls = await fixture.commands
        XCTAssertTrue(calls.contains(["forward", "--remove", "tcp:\(first.url.port!)"]))
        await runtime.invalidate()
    }

    func testExplicitUIResumeDeliversLifecycleWithoutChangingBackgroundRequests() async throws {
        let fixture = CompanionFixture(), runtime = runtime(fixture)
        let endpoint = try await runtime.ensureReady()
        let before = await fixture.commands
        XCTAssertFalse(before.contains(["shell", "input", "keyevent", "3"]))
        try await runtime.foreground(endpoint, resumeLifecycle: true)
        let calls = await fixture.commands
        let home = try XCTUnwrap(calls.lastIndex(of: ["shell", "input", "keyevent", "3"]))
        XCTAssertTrue(calls[home+1].starts(with: ["shell", "am", "start", "-W"]))
        await runtime.invalidate()
    }

    func testDeferredEmptyActionKeepsOwnershipUntilRealWindowAndConfirmation() async throws {
        let fixture = CompanionFixture(), runtime = runtime(fixture), clock = CompanionTestClock()
        let endpoint = try await runtime.ensureReady()
        let ui = FongMiCompanionUI(runtime: runtime, now: { clock.value })
        let id = UUID()
        let request = try await ui.prepare(id: id, owner: "owner", configurationID: "config",
            siteKey: "site", kind: .configuration, endpoint: endpoint)
        try await ui.attach(request, worker: Task { .string("") })
        for _ in 0..<20 {
            if await ui.awaitsDeferredWindow(id) { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        await fixture.showForeignSystemWindow(true)
        let systemPrompt = try await ui.snapshot(id)
        XCTAssertFalse(systemPrompt.isProviderUIPrompt)
        XCTAssertEqual(systemPrompt.phase, "invoking")
        await fixture.showForeignSystemWindow(false)
        do { _ = try await ui.confirm(id); XCTFail("A dismissed system prompt cannot complete configuration") } catch {}
        clock.advance(80)
        let pending = try await ui.snapshot(id)
        XCTAssertEqual(pending.phase, "invoking")
        XCTAssertFalse(pending.isProviderUIPrompt)
        let premature = try await ui.resultIfUnpresented(id)
        XCTAssertNil(premature)
        do { _ = try await ui.confirm(id); XCTFail("Empty return is not saved configuration") } catch {}
        await fixture.showDialog(true)
        let visible = try await ui.snapshot(id)
        XCTAssertTrue(visible.isProviderUIPrompt)
        do { _ = try await ui.confirm(id); XCTFail("Open form is not saved configuration") } catch {}
        await fixture.showDialog(false)
        let confirmed = try await ui.confirm(id)
        XCTAssertEqual(confirmed.userConfirmed, true)
        let result = try await ui.completion(id)
        XCTAssertEqual(result.outcome, .succeeded)
        await ui.close(); await runtime.invalidate()
    }

    func testTransientFocusLossWaitsForResumeAndCannotConfirmStaleWindow() async throws {
        let fixture = CompanionFixture(), runtime = runtime(fixture)
        let endpoint = try await runtime.ensureReady()
        await fixture.loseFocusOnResume(2)
        let ui = FongMiCompanionUI(runtime: runtime)
        let id = UUID()
        let request = try await ui.prepare(id: id, owner: "owner", configurationID: "config",
            siteKey: "site", kind: .configuration, endpoint: endpoint)
        try await ui.attach(request, worker: Task { .string("") })
        await fixture.loseFocus(1)
        let waiting = try await ui.snapshot(id)
        XCTAssertEqual(waiting.phase, "invoking")
        XCTAssertEqual(waiting.surfaceActive, false)
        XCTAssertFalse(waiting.isProviderUIPrompt)
        await fixture.showDialog(true)
        let visible = try await ui.snapshot(id)
        XCTAssertTrue(visible.isProviderUIPrompt)
        await fixture.showDialog(false)
        _ = try await ui.snapshot(id)
        await fixture.loseFocus(1)
        do { _ = try await ui.confirm(id); XCTFail("Missing focus cannot confirm stale main window") } catch {}
        let resumed = try await ui.confirm(id)
        XCTAssertEqual(resumed.userConfirmed, true)
        await ui.close(); await runtime.invalidate()
    }

    func testUnpresentedPlaybackFailureKeepsSharedHostAlive() async throws {
        let fixture = CompanionFixture(), runtime = runtime(fixture), clock = CompanionTestClock()
        let endpoint = try await runtime.ensureReady()
        let ui = FongMiCompanionUI(runtime: runtime, now: { clock.value })
        let id = UUID()
        let request = try await ui.prepare(id: id, owner: "viewer", configurationID: "example",
            siteKey: "site", kind: .configuration, endpoint: endpoint, waitsForWindow: false)
        try await ui.attach(request, worker: Task { throw FongMiSpiderSession.Failure.invalidResponse })
        for _ in 0..<40 {
            if try await ui.snapshot(id).workerReturned == true { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        clock.advance(1)
        do { _ = try await ui.resultIfUnpresented(id); XCTFail("Expected the playback failure") }
        catch { XCTAssertEqual(error as? FongMiSpiderSession.Failure, .invalidResponse) }
        try await ui.cancel(id)
        let busy = await ui.isBusy(), calls = await fixture.commands
        XCTAssertFalse(busy)
        XCTAssertFalse(calls.contains { $0.contains("force-stop") })
    }

    func testPendingWindowHasDeadlineAndCancelStopsOnlyOwnedProcess() async throws {
        let fixture = CompanionFixture(), runtime = runtime(fixture), clock = CompanionTestClock()
        let endpoint = try await runtime.ensureReady(), ui = FongMiCompanionUI(runtime: runtime, now: { clock.value })
        let id = UUID()
        let request = try await ui.prepare(id: id, owner: "owner", configurationID: "config",
            siteKey: "site", kind: .configuration, endpoint: endpoint)
        try await ui.attach(request, worker: Task { .string("") })
        for _ in 0..<20 {
            if await ui.awaitsDeferredWindow(id) { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        clock.advance(121)
        do { _ = try await ui.snapshot(id); XCTFail("Deferred window must have a deadline") } catch {}
        await fixture.showForeignSystemWindow(true)
        try await ui.cancel(id)
        let calls = await fixture.commands
        XCTAssertFalse(calls.contains(["shell", "input", "keyevent", "4"]))
        XCTAssertTrue(calls.contains(["shell", "am", "force-stop", "--user", "0", FongMiCompanionRuntime.package]))
        let busy = await ui.isBusy()
        XCTAssertFalse(busy)
    }

    func testCancellationCannotStopReplacementProcess() async throws {
        let fixture = CompanionFixture(), runtime = runtime(fixture)
        let endpoint = try await runtime.ensureReady()
        await fixture.restart()
        do { try await runtime.stop(endpoint); XCTFail("Replacement process cannot be stopped by stale request") } catch {}
        let calls = await fixture.commands
        XCTAssertFalse(calls.contains { $0.starts(with: ["shell", "am", "force-stop"]) })
        await runtime.invalidate()
    }

    func testChangedAndroidUserRejectsBeforeInstallationOrActivation() async throws {
        let fixture = CompanionFixture(user: "10"), runtime = runtime(fixture)
        do { _ = try await runtime.ensureReady(); XCTFail("Unexpected user must reject") } catch {}
        let calls = await fixture.commands
        XCTAssertEqual(calls, [["shell", "am", "get-current-user"]])
    }

    func testUnverifiedDownloadNeverInstalls() async throws {
        let fixture = CompanionFixture(installed: false), runtime = runtime(fixture)
        do { _ = try await runtime.ensureReady(); XCTFail("Bad digest must reject") } catch {}
        let calls = await fixture.commands
        XCTAssertFalse(calls.contains { $0.first == "install" })
        XCTAssertFalse(calls.contains { $0.starts(with: ["shell", "am", "start"]) })
    }
}

private actor CompanionFixture: HTTPClient {
    private(set) var commands: [[String]] = []
    private var forwards: [Int: Int] = [:]
    private var nextPort = 28000
    private var pid = "100"
    private let user: String
    private let installed: Bool
    private var dialog = false
    private var systemWindow = false
    private var missingFocus = 0
    private var resumeMissingFocus = 0
    func loseFocus(_ count: Int) { missingFocus = count }
    func loseFocusOnResume(_ count: Int) { resumeMissingFocus = count }
    func showForeignSystemWindow(_ value: Bool) { systemWindow = value }
    func showDialog(_ value: Bool) { dialog = value }
    init(user: String = "0", installed: Bool = true) { self.user = user; self.installed = installed }
    func restart() { pid = "101" }
    func command(_ args: [String]) throws -> String {
        commands.append(args)
        if args == ["shell", "input", "keyevent", "3"] { missingFocus = resumeMissingFocus }
        if args == ["shell", "dumpsys", "window"] {
            let base = "Window{base u0 com.fongmi.android.tv/.ui.activity.HomeActivity}"
            if missingFocus > 0 {
                missingFocus -= 1
                return "mCurrentFocus=null\n  Window #0 \(base):\n    ty=BASE_APPLICATION\n"
            }
            let current = systemWindow ? "Window{system u0 com.android.permissioncontroller/.GrantPermissionsActivity}"
                : dialog ? "Window{dialog u0 com.fongmi.android.tv/.ui.activity.HomeActivity}" : base
            return "mCurrentFocus=\(current)\n  Window #0 \(base):\n    ty=BASE_APPLICATION\n"
        }
        if args == ["shell", "am", "get-current-user"] { return user }
        if args.starts(with: ["shell", "pidof"]) { return pid }
        if args.starts(with: ["shell", "pm", "path"]) { return installed ? "package:/data/app/fixture/base.apk" : "" }
        if args.starts(with: ["shell", "sha256sum"]) { return FongMiCompanionRuntime.apkSHA256 + "  /data/app/fixture/base.apk" }
        if args.starts(with: ["forward", "tcp:0"]) {
            nextPort += 1; forwards[nextPort] = Int(args[2].dropFirst(4)); return String(nextPort)
        }
        return "Success"
    }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let official = forwards[request.url.port ?? 0] == 9980
        let body: JSONValue = .object(["versionCode": .integer(589),
            "variant": .string(official ? "mobile" : "bridge"), "buildType": .string("release")])
        return HTTPResponse(url: request.url, statusCode: 200, headers: HTTPHeaders(), body: try JSONEncoder().encode(body))
    }
}

private final class CompanionTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 100
    var value: TimeInterval { lock.lock(); defer { lock.unlock() }; return seconds }
    func advance(_ delta: TimeInterval) { lock.lock(); defer { lock.unlock() }; seconds += delta }
}
