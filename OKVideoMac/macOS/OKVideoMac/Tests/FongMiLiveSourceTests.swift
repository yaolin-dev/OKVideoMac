import Foundation
import OKVideoCore
import OKVideoPersistence
import XCTest
@testable import OKVideoMac

private struct NoLiveNetwork: HTTPClient {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        XCTFail("A dynamic live descriptor must not fall through to HTTP")
        throw AppError.live("Unexpected HTTP request")
    }
}

private actor ControlledProviderLive {
    private(set) var calls: [(UUID, LiveConfiguration)] = []
    private var pending: [(LiveConfiguration, CheckedContinuation<LoadedLiveSource, Error>)] = []
    func load(_ record: StoredConfiguration, _ live: LiveConfiguration) async throws -> LoadedLiveSource {
        calls.append((record.id, live))
        return try await withCheckedThrowingContinuation { pending.append((live, $0)) }
    }
    func release(fail: Bool = false, media: Bool = false) throws {
        let values = pending; pending = []
        for (live, continuation) in values {
            if fail { continuation.resume(throwing: AppError.live("Provider failed")); continue }
            let document = media ? "Group,#genre#\nNew,http://127.0.0.1:9979/proxy" : "Group,#genre#\nNew,https://media.invalid/new"
            let mappings: [LiveMediaURLOverride] = media ? [.init(url: "http://127.0.0.1:9979/proxy", headers: ["X-Live": "present"],
                resolvedURL: "http://127.0.0.1:19978/proxy/media/fixture")] : []
            let content = try ProviderLiveContent(value: .string(document), configuration: live, baseURL: nil, mediaURLs: mappings)
            continuation.resume(returning: LoadedLiveSource(source: .pasted(text: "", baseURL: nil), baseURL: nil,
                rawData: content.rawData, playlist: content.playlist, loadedAt: Date()))
        }
    }
}

@MainActor
final class FongMiLiveSourceTests: XCTestCase {
    private func fixture(saved: Bool = true) async throws -> (URL, SQLiteStore, AppState, StoredConfiguration, StoredLiveSource, ControlledProviderLive) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ProviderLive-\(UUID())")
        let db = try SQLiteStore(databaseURL: root.appendingPathComponent("test.sqlite"))
        let live = LiveConfiguration(name: "Fixture", url: "opaque:中文/a?x=2", api: "csp_Live",
            ext: .object(["token": .string("fixture")]), header: ["X-Live": "present"])
        let configuration = FongMiConfiguration(spider: "https://provider.invalid/live.jar", lives: [live])
        let record = StoredConfiguration(name: "Provider", sourceKind: .pasted,
            rawData: try JSONEncoder().encode(configuration), isActive: true)
        try await db.saveConfiguration(record)
        let content = try ProviderLiveContent(value: .string("Group,#genre#\nOld,https://media.invalid/old"), configuration: live, baseURL: nil)
        let reference = ProviderLiveReference(configurationID: record.id,
            configurationRevision: CategoryConfigurationRevision.make(record: record), live: live)
        let data = try LiveSourceDocument.attaching(LiveSourceDefaults(live),
            to: LiveSourceDocument.originalData(in: content.rawData), provider: reference)
        let source = StoredLiveSource(name: live.name, sourceKind: .pasted, rawData: data)
        let gate = ControlledProviderLive()
        let state = AppState(environment: nil, liveReferenceStore: db,
            liveSourceLoader: .init(httpClient: NoLiveNetwork()), providerLiveSourceLoader: { record, live in
                try await gate.load(record, live)
            })
        try state.setSettingsConfigurationsForTesting([record])
        if saved { try await db.createLiveSource(source); try state.setImportedIdentityCatalogForTesting(source) }
        await state.handleSystemSleep()
        return (root, db, state, record, source, gate)
    }
    private func wait(_ gate: ControlledProviderLive) async throws {
        for _ in 0..<1000 {
            if await gate.calls.count == 1 { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Provider was not called")
    }

    func testAPIAlwaysOwnsURLAndRelativeResourcesKeepConfigurationBase() throws {
        let base = URL(string: "https://provider.invalid/config/")!
        for api in ["csp_Live", "./live.js", "./live.py", "node:/spider/live/3"] {
            let live = LiveConfiguration(name: "Live", url: "https://must-not-fetch.invalid/list", api: api,
                ext: .string("./settings.json"), jar: "./live.jar")
            XCTAssertTrue(EmbeddedLiveSourcePolicy.canSynchronize(live, baseURL: base))
            XCTAssertNil(EmbeddedLiveSourcePolicy.remoteURL(for: live, baseURL: base))
            let site = try ProviderLiveSourcePolicy.site(live, baseURL: base)
            XCTAssertEqual(site.key, "Live")
            XCTAssertEqual(site.ext, .string("https://provider.invalid/config/settings.json"))
            XCTAssertEqual(site.jar, "https://provider.invalid/config/live.jar")
        }
        let unsupported = LiveConfiguration(name: "Unknown", url: "https://must-not-fetch.invalid/list", api: "unknown-provider")
        XCTAssertFalse(EmbeddedLiveSourcePolicy.canSynchronize(unsupported, baseURL: base))
        XCTAssertNil(EmbeddedLiveSourcePolicy.remoteURL(for: unsupported, baseURL: base))
    }

    func testInlineChannelHeadersReplaceMapWhileInheritingDedicatedUserAgent() throws {
        let live = LiveConfiguration(name: "Live", userAgent: "LiveAgent", header: ["X-Default": "must-not-merge"],
            groups: [.init(name: "Group", channels: [.init(name: "Channel", urls: ["https://media.invalid/live"],
                header: ["X-Channel": "present"])])])
        let list = try LiveSourceParser().parse(EmbeddedLiveSourcePolicy.inlineData(for: live))
        let headers = try XCTUnwrap(list.groups.first?.channels.first?.streams.first?.headers)
        XCTAssertNil(headers["X-Default"])
        XCTAssertEqual(headers["X-Channel"], "present")
        XCTAssertEqual(headers["User-Agent"], "LiveAgent")
    }

    func testCachedStartupNeverInvokesProviderAndExplicitRefreshKeepsIdentityAndMetadata() async throws {
        let (root, db, state, record, source, gate) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        await state.loadLiveSource(source)
        let count = await gate.calls.count; XCTAssertEqual(count, 0)
        XCTAssertEqual(state.loadedLivePlaylists[source.id]?.groups.first?.channels.first?.name, "Old")
        XCTAssertTrue(try XCTUnwrap(state.liveSourceDescriptors.first).canRefresh)
        let task = Task { await state.refreshLiveSource(source.id) }
        try await wait(gate); try await gate.release(); await task.value
        let storedSources = try await db.liveSources()
        let updated = try XCTUnwrap(storedSources.first)
        XCTAssertEqual(updated.id, source.id)
        XCTAssertEqual(updated.sourceKind, .pasted)
        XCTAssertEqual(try LiveSourceDocument.provider(in: updated.rawData)?.configurationID, record.id)
        XCTAssertEqual(state.loadedLivePlaylists[source.id]?.groups.first?.channels.first?.name, "New")
        XCTAssertEqual(state.loadedLivePlaylists[source.id]?.groups.first?.channels.first?.streams.first?.headers["X-Live"], "present")
        let calls = await gate.calls
        XCTAssertEqual(calls.first?.1.url, "opaque:中文/a?x=2")
        XCTAssertFalse(state.refreshingLiveSourceIDs.contains(source.id))
    }

    func testRefreshPersistsOwnedMediaMappingAndCacheReadDoesNotReexecuteProvider() async throws {
        let (root, db, state, _, source, gate) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task { await state.refreshLiveSource(source.id) }
        try await wait(gate); try await gate.release(media: true); await task.value
        let records = try await db.liveSources()
        let stored = try XCTUnwrap(records.first)
        XCTAssertEqual(try LiveSourceDocument.mediaURLs(in: stored.rawData).count, 1)
        await state.loadLiveSource(stored)
        XCTAssertEqual(state.loadedLivePlaylists[source.id]?.groups.first?.channels.first?.streams.first?.url?.port, 19978)
        XCTAssertEqual(state.loadedLivePlaylists[source.id]?.groups.first?.channels.first?.streams.first?.url?.path, "/proxy/media/fixture")
        let count = await gate.calls.count; XCTAssertEqual(count, 1)
    }

    func testInternalMediaRouteCollectionIsBoundedAndHeadersArePartOfIdentity() throws {
        let url = URL(string: "http://127.0.0.1:9979/proxy")!
        func playlist(_ streams: [LiveStream]) -> LivePlaylist {
            .init(format: .m3u, groups: [.init(name: "Group", channels: [.init(groupName: "Group", name: "Channel", streams: streams)])])
        }
        let first = LiveStream(name: "A", url: url, headers: ["X-Channel": "a"])
        let second = LiveStream(name: "B", url: url, headers: ["X-Channel": "b"])
        let remote = LiveStream(name: "Direct", url: URL(string: "https://media.invalid/live")!)
        XCTAssertEqual(try AndroidDexSpiderSiteProvider.liveMediaRoutes(playlist([first, first, second, remote])).count, 2)
        let many = (0..<512).map { LiveStream(name: "Line", url: url, headers: ["X-Channel": String($0)]) }
        XCTAssertEqual(try AndroidDexSpiderSiteProvider.liveMediaRoutes(playlist(many)).count, 512)
        XCTAssertThrowsError(try AndroidDexSpiderSiteProvider.liveMediaRoutes(playlist(many + [first])))
    }

    func testFailureKeepsPreviousStoredAndVisibleChannels() async throws {
        let (root, db, state, _, source, gate) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task { await state.refreshLiveSource(source.id) }
        try await wait(gate); try await gate.release(fail: true); await task.value
        let stored = try await db.liveSources()
        XCTAssertEqual(stored.first?.rawData, source.rawData)
        XCTAssertEqual(state.loadedLivePlaylists[source.id]?.groups.first?.channels.first?.name, "Old")
        XCTAssertNotNil(state.liveSourceRefreshMessages[source.id])
    }

    func testDuplicateRefreshJoinsAndCancellationKeepsPreviousSnapshot() async throws {
        let (root, db, state, _, source, gate) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = Task { await state.refreshLiveSource(source.id) }
        try await wait(gate)
        let second = Task { await state.refreshLiveSource(source.id) }
        for _ in 0..<5 { await Task.yield() }
        let count = await gate.calls.count; XCTAssertEqual(count, 1)
        state.cancelLiveSourceRefresh(source.id)
        try await gate.release(); await first.value; await second.value
        let stored = try await db.liveSources()
        XCTAssertEqual(stored.first?.rawData, source.rawData)
        XCTAssertFalse(state.refreshingLiveSourceIDs.contains(source.id))
    }

    func testDeletedSourceCannotBeResurrectedByLateProviderReply() async throws {
        let (root, db, state, _, source, gate) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task { await state.refreshLiveSource(source.id) }
        try await wait(gate); await state.deleteLiveSource(source.id)
        try await gate.release(); await task.value
        let stored = try await db.liveSources()
        XCTAssertTrue(stored.isEmpty)
        XCTAssertNil(state.loadedLivePlaylists[source.id])
    }

    func testSwitchAndSameIDConfigurationChangeRejectLateProviderReply() async throws {
        for changeIdentity in [true, false] {
            let (root, db, state, record, source, gate) = try await fixture()
            defer { try? FileManager.default.removeItem(at: root) }
            let task = Task { await state.refreshLiveSource(source.id) }
            try await wait(gate)
            var other = record
            if changeIdentity { other.id = UUID() }
            else { other.rawData = Data("{\"lives\":[]}".utf8) }
            try state.setSettingsConfigurationsForTesting([other])
            try await gate.release(); await task.value
            let stored = try await db.liveSources()
            XCTAssertEqual(stored.first?.rawData, source.rawData)
            XCTAssertEqual(state.loadedLivePlaylists[source.id]?.groups.first?.channels.first?.name, "Old")
        }
    }

    func testStaleReferenceCannotStartProvider() async throws {
        let (root, _, state, record, source, gate) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var updated = record; updated.rawData = Data("{\"lives\":[]}".utf8)
        try state.setSettingsConfigurationsForTesting([updated])
        await state.refreshLiveSource(source.id)
        let count = await gate.calls.count; XCTAssertEqual(count, 0)
        XCTAssertNotNil(state.liveSourceRefreshMessages[source.id])
    }

    func testExplicitSynchronizationStoresProviderReferenceAndDeduplicatesWithoutReexecution() async throws {
        let (root, db, state, record, _, gate) = try await fixture(saved: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let task = Task { await state.synchronizeEmbeddedLiveSources(configurationID: record.id) }
        try await wait(gate); try await gate.release()
        let result = await task.value
        XCTAssertEqual(result.importedCount, 1); XCTAssertEqual(result.failedCount, 0)
        let stored = try await db.liveSources()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(try LiveSourceDocument.provider(in: XCTUnwrap(stored.first).rawData)?.live.api, "csp_Live")
        let second = await state.synchronizeEmbeddedLiveSources(configurationID: record.id)
        XCTAssertEqual(second.skippedCount, 1); XCTAssertEqual(second.importedCount, 0)
        let count = await gate.calls.count; XCTAssertEqual(count, 1)
    }
}
