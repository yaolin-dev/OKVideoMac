import Darwin
import Foundation
import OKVideoCore
import OKVideoPersistence
import XCTest
@testable import OKVideoMac

private actor StartupAccount: XtreamCredentialStoring, HTTPClient {
    enum Status { case missing, offline, rejected, active, suspended }
    var status: Status
    private(set) var attempts = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(_ status: Status) { self.status = status }
    func resume() {
        status = .active
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }
    func credentials(for providerID: UUID) async throws -> XtreamCredentials? {
        status == .missing ? nil : XtreamCredentials(username: "fixture", password: "fixture")
    }
    func save(_ credentials: XtreamCredentials, for providerID: UUID) async throws { XCTFail("Unexpected save") }
    func deleteCredentials(for providerID: UUID) async throws { XCTFail("Unexpected deletion") }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "action" }) == true {
            return .init(url: request.url, statusCode: 200, headers: [:], body: Data("[]".utf8))
        }
        attempts += 1
        if status == .suspended { await withCheckedContinuation { waiters.append($0) } }
        if status == .offline { throw URLError(.notConnectedToInternet) }
        let body = status == .active ? #"{"user_info":{"auth":1,"status":"Active"}}"#
            : #"{"user_info":{"auth":0,"status":"Disabled"}}"#
        return .init(url: request.url, statusCode: 200, headers: [:], body: Data(body.utf8))
    }
}

@MainActor
final class AppStartupContextTests: XCTestCase {
    private func accountFixture(_ account: StartupAccount) async throws -> (AppState, SQLiteStore, UUID) {
        let environment = try AppEnvironment.live()
        let db = environment.database
        let id = UUID()
        let config = try XtreamProviderConfiguration(providerID: id, displayName: "Synthetic",
            serverBaseURL: XCTUnwrap(URL(string: "https://example.invalid")))
        try await db.saveConfiguration(.init(id: id, name: "Synthetic", sourceKind: .xtream,
            rawData: config.encoded(), isActive: true))
        try await db.setSetting(.bool(true), forKey: "privacy.incognito")
        try await db.setSetting(.integer(37), forKey: "history.retentionDays")
        try await db.saveHistory(.init(configurationID: id, siteKey: config.siteKey, videoID: "1",
            title: "Synthetic", position: 40), incognito: false)
        return (AppState(environment: environment, xtreamHTTPClient: account, liveCredentialStore: account), db, id)
    }

    func testUnavailableAccountKeepsLocalStartupAndAllowsExplicitRetry() async throws {
        for status in [StartupAccount.Status.offline, .missing, .rejected] {
            let account = StartupAccount(status)
            let (state, db, id) = try await accountFixture(account)
            await state.start()
            XCTAssertTrue(state.hasCompletedStartup)
            XCTAssertTrue(state.incognitoMode)
            XCTAssertEqual(state.historyRetentionDays, 37)
            XCTAssertEqual(state.history.map(\.position), [40])
            XCTAssertTrue(state.hasPlayerEventLoopForTesting)
            XCTAssertFalse(state.isLoading)
            XCTAssertFalse(state.isSwitchingConfiguration)
            XCTAssertNil(state.activeConfiguration)
            XCTAssertNotNil(state.homeLoadErrorMessage)
            XCTAssertEqual(state.activeConfigurationRecord?.id, id)
            await state.start()
            let count = await account.attempts
            XCTAssertEqual(count, status == .missing ? 0 : 1)
            await account.resume()
            await state.activateConfiguration(id)
            XCTAssertNotNil(state.activeConfiguration)
            XCTAssertNil(state.homeLoadErrorMessage)
            XCTAssertTrue(state.hasPlayerEventLoopForTesting)
            let rows = try await db.history()
            XCTAssertEqual(rows.map(\.position), [40])
            await state.shutdown()
            XCTAssertFalse(state.hasPlayerEventLoopForTesting)
        }
    }

    func testOrdinaryRefreshIgnoresOnlyFormattingAndObjectKeyOrder() {
        let base = URL(string: "https://fixture.invalid/")
        let raw = #"{"sites":[{"key":"a","name":"A B"},{"key":"b"}],"extra":true}"#
        let record = StoredConfiguration(name: "Fixture", sourceKind: .remote,
            sourceValue: base?.absoluteString, baseURL: base, rawData: Data(raw.utf8))
        func classify(_ text: String, endpoint: URL? = nil) -> ConfigurationPublicationChange {
            ConfigurationPublicationChangePolicy.classify(previous: record,
                incomingRawData: Data(text.utf8), incomingBaseURL: endpoint ?? base, usesNodeRuntime: false)
        }
        XCTAssertEqual(classify(raw + "\n "), .unchanged)
        XCTAssertEqual(classify(#"{ "extra": true, "sites":[{"name":"A B","key":"a"},{"key":"b"}] }"#), .unchanged)
        XCTAssertEqual(classify(raw.replacingOccurrences(of: "A B", with: "AB")), .semantic)
        XCTAssertEqual(classify(raw.replacingOccurrences(of: "true", with: "1")), .semantic)
        XCTAssertEqual(classify(#"{"sites":[{"key":"b"},{"key":"a","name":"A B"}],"extra":true}"#), .semantic)
        XCTAssertEqual(classify(raw, endpoint: base?.appendingPathComponent("other")), .semantic)
        XCTAssertEqual(classify("{"), .semantic)
    }

    func testStartupRestorationOnlyContinuesForTheOriginalSelection() throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid/catalog"))
        var record = StoredConfiguration(name: "Local", sourceKind: .remote, rawData: Data([1]), isActive: true)
        let local = AppStartupRestoration(liveSources: [], configurations: [record])
        XCTAssertFalse(local.requiresAuthentication)
        XCTAssertEqual(local.continuation(current: record, requestedID: nil, nodeSourceURL: nil), .prepareHome)
        XCTAssertEqual(local.continuation(current: record, requestedID: nil, nodeSourceURL: url), .resumeNode(record.id, url))
        XCTAssertEqual(local.continuation(current: record, requestedID: UUID(), nodeSourceURL: url), .superseded)
        record.sourceKind = .xtream
        let login = AppStartupRestoration(liveSources: [], configurations: [record])
        XCTAssertTrue(login.requiresAuthentication)
        XCTAssertEqual(login.continuation(current: record, requestedID: nil, nodeSourceURL: url), .authenticate(record.id))
        XCTAssertEqual(login.continuation(current: nil, requestedID: nil, nodeSourceURL: nil), .superseded)
        record.rawData = Data([2])
        XCTAssertEqual(login.continuation(current: record, requestedID: nil, nodeSourceURL: nil), .superseded)
        let empty = AppStartupRestoration(liveSources: [], configurations: [])
        XCTAssertEqual(empty.continuation(current: nil, requestedID: nil, nodeSourceURL: nil), .prepareHome)
    }

    func testSwitchDuringSuspendedAuthenticationDoesNotReactivateOldSource() async throws {
        let account = StartupAccount(.suspended)
        let (state, db, _) = try await accountFixture(account)
        let local = StoredConfiguration(name: "Local", sourceKind: .pasted,
            rawData: Data(#"{"sites":[{"key":"fixture","name":"Fixture","type":1,"api":"https://example.invalid"}]}"#.utf8))
        try await db.saveConfiguration(local)
        let startup = Task { await state.start() }
        for _ in 0..<500 {
            if await account.attempts > 0 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let count = await account.attempts
        XCTAssertEqual(count, 1)
        XCTAssertTrue(state.incognitoMode)
        XCTAssertTrue(state.hasPlayerEventLoopForTesting)
        XCTAssertFalse(state.isLoading)
        let summary = try XCTUnwrap(state.configurations.first { $0.id == local.id })
        XCTAssertTrue(summary.isSummary)
        XCTAssertTrue(summary.rawData.isEmpty)
        let detail = await state.configurationForDetails(summary)
        XCTAssertEqual(detail?.rawData, local.rawData)
        XCTAssertThrowsError(try AppState.configurationContent(for: summary))
        await state.activateConfiguration(local.id)
        await account.resume()
        await startup.value
        let active = try await db.activeConfiguration()
        XCTAssertEqual(active?.id, local.id)
        XCTAssertEqual(state.activeConfigurationRecord?.id, local.id)
        XCTAssertEqual(state.activeConfiguration?.sites.first?.key, "fixture")
        await state.shutdown()
    }

    private func directories() throws -> AppDirectories {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OKVideoMac-StartupContext-\(UUID().uuidString)")
        let directories = try AppDirectories(applicationSupport: root.appendingPathComponent("Support"),
                                             caches: root.appendingPathComponent("Caches"))
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return directories
    }

    private func context(_ directories: AppDirectories) throws -> AppStartupContext {
        try AppStartupContext.prepare(directories: directories,
            environment: ["XCTestBundlePath": "isolated.xctest"],
            bundleIdentifier: "com.okvideomac.startup-tests", processIdentifier: getpid())
    }

    func testPreflightHoldsLeaseWithoutOpeningDatabase() throws {
        let directories = try directories()
        let context = try context(directories)
        XCTAssertFalse(context.hasStartedBusinessBootstrap)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directories.database
            .appendingPathComponent("OKVideoMac.sqlite3").path))
        XCTAssertThrowsError(try ApplicationInstanceLease(lockURL: context.applicationInstanceLease.lockURL))
    }

    func testCompetingPreflightCannotEnterBusiness() throws {
        let directories = try directories()
        let first = try context(directories)
        XCTAssertThrowsError(try context(directories))
        XCTAssertFalse(first.hasStartedBusinessBootstrap)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directories.database
            .appendingPathComponent("OKVideoMac.sqlite3").path))
    }

    func testOlderApplicationConflictStopsBeforeAcquiringLease() throws {
        enum Conflict: Error { case anotherApplication }
        let directories = try directories()
        var checked = false
        XCTAssertThrowsError(try AppStartupContext.prepare(directories: directories,
            environment: [:], bundleIdentifier: "com.okvideomac.startup-tests", processIdentifier: 42,
            checkExistingApplication: { identifier, pid in
                XCTAssertEqual(identifier, "com.okvideomac.startup-tests")
                XCTAssertEqual(pid, 42)
                checked = true
                throw Conflict.anotherApplication
            }))
        XCTAssertTrue(checked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directories.applicationSupport
            .appendingPathComponent(".instance.lock").path))
    }

    func testTestHostSkipsRunningApplicationPolicyButStillLocksItsOwnDirectory() throws {
        let directories = try directories()
        let context = try AppStartupContext.prepare(directories: directories,
            environment: ["XCTestConfigurationFilePath": "isolated.xctestconfiguration"],
            bundleIdentifier: "com.okvideomac.startup-tests", processIdentifier: getpid(),
            checkExistingApplication: { _, _ in XCTFail("Test host must skip production process lookup") })
        XCTAssertThrowsError(try ApplicationInstanceLease(lockURL: context.applicationInstanceLease.lockURL))
    }

    func testBackgroundOpenPreservesLeaseAndRecoversCorruptDatabase() async throws {
        let dirs = try directories()
        let startup = try context(dirs)
        let file = dirs.database.appendingPathComponent("OKVideoMac.sqlite3")
        try FileManager.default.createDirectory(at: dirs.database, withIntermediateDirectories: true)
        try Data(repeating: 42, count: 4096).write(to: file)
        let environment = try await AppEnvironment.liveForStartup(startup)
        XCTAssertNotNil(environment.recoveredDatabaseDirectory)
        XCTAssertTrue(environment.applicationInstanceLease === startup.applicationInstanceLease)
        XCTAssertThrowsError(try ApplicationInstanceLease(lockURL: startup.applicationInstanceLease.lockURL))
        let rows = try await environment.database.configurations()
        XCTAssertTrue(rows.isEmpty)
    }

    func testEnvironmentConsumesContextExactlyOnceBeforeDatabaseWork() throws {
        let directories = try directories()
        let context = try context(directories)
        let environment = try AppEnvironment.live(startupContext: context)
        XCTAssertTrue(environment.applicationInstanceLease === context.applicationInstanceLease)
        XCTAssertTrue(context.hasStartedBusinessBootstrap)
        XCTAssertThrowsError(try AppEnvironment.live(startupContext: context)) { error in
            guard case AppStartupContext.BootstrapError.alreadyConsumed = error else {
                return XCTFail("Duplicate bootstrap must fail before database work: \(error)")
            }
        }
    }

    func testLeaseSurvivesContextReleaseAndEndsWithEnvironment() throws {
        let directories = try directories()
        var startup: AppStartupContext? = try context(directories)
        weak var lease = startup?.applicationInstanceLease
        let lockURL = try XCTUnwrap(lease?.lockURL)
        var environment: AppEnvironment? = try AppEnvironment.live(startupContext: startup)
        startup = nil
        XCTAssertNotNil(lease)
        XCTAssertTrue(environment?.applicationInstanceLease === lease)
        XCTAssertThrowsError(try ApplicationInstanceLease(lockURL: lockURL))
        environment = nil
        XCTAssertNil(lease)
        let replacement = try ApplicationInstanceLease(lockURL: lockURL)
        withExtendedLifetime(replacement) {}
    }

    func testConsumedContextCannotRetryAfterInitializationHasStarted() throws {
        let context = try context(directories())
        try context.claimBusinessBootstrap()
        XCTAssertThrowsError(try AppEnvironment.live(startupContext: context))
    }
}
