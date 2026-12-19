import XCTest
@testable import OKVideoCore
@testable import OKVideoPersistence

final class PlaybackSkipRuleStoreTests: XCTestCase {
    func testEpisodeLookupRefreshesAcrossStoresAndRejectsMalformedReplacement() async throws {
        let fixture = try Fixture(), first = fixture.store
        let other = try SQLiteStore(databaseURL: fixture.directory.appendingPathComponent("test.sqlite3"))
        let id = PlaybackSkipRuleIdentity(configurationID: UUID(), siteKey: "s", contentID: "c", lineID: "l", episodeID: "1")
        let marker = PlaybackCompletionMarker(identity: id, historyRecordID: "h", position: 54, duration: 60)
        try await first.savePlaybackCompletionMarker(marker)
        let hit = try await first.playbackCompletionMarker(identity: id)
        XCTAssertEqual(hit?.position, 54)
        var another = id
        another.episodeID = "2"
        let missing = try await first.playbackCompletionMarker(identity: another)
        XCTAssertNil(missing)
        try await other.deletePlaybackCompletionMarker(identity: id)
        let deleted = try await first.playbackCompletionMarker(identity: id)
        XCTAssertNil(deleted)
        try await first.setSetting(.string("invalid"), forKey: "playback.completionMarkers.v1")
        do {
            _ = try await first.playbackCompletionMarkers(configurationID: id.configurationID)
            XCTFail("A stale index must not mask corruption")
        } catch AppError.database { }
    }

    func testStartupListDefersOnlyUnreferencedPayloadsAndProtectsStoredData() async throws {
        let fixture = try Fixture(), db = fixture.store
        let bytes = Data(repeating: 17, count: 1_048_576)
        let unused = StoredConfiguration(name: "Later", sourceKind: .localFile, rawData: bytes)
        let live = StoredConfiguration(name: "Live", sourceKind: .remote, rawData: Data([1]))
        let account = StoredConfiguration(name: "Account", sourceKind: .xtream, rawData: Data([2]))
        let active = StoredConfiguration(name: "Active", sourceKind: .pasted, rawData: Data([3]), isActive: true)
        for record in [unused, live, account, active] { try await db.saveConfiguration(record) }
        let channel = LiveConfiguration(name: "Demo", api: "https://example.invalid/channels")
        let reference = ProviderLiveReference(configurationID: live.id,
            configurationRevision: String(repeating: "0", count: 64), live: channel)
        let document = try LiveSourceDocument.attaching(LiveSourceDefaults(channel), to: Data("fixture".utf8), provider: reference)
        let rows = try await db.startupConfigurations(liveSources: [
            StoredLiveSource(name: "Demo", sourceKind: .pasted, rawData: document)
        ])
        XCTAssertEqual(rows.first?.id, active.id)
        XCTAssertEqual(rows.filter(\.isSummary).map(\.id), [unused.id])
        XCTAssertEqual(rows.map(\.rawData.count).reduce(0,+), 3)
        let summary = try XCTUnwrap(rows.first(where: \.isSummary))
        do {
            try await db.saveConfiguration(summary)
            XCTFail("Summary must not overwrite a stored configuration")
        } catch AppError.configuration { }
        let loaded = try await db.configuration(id: unused.id)
        XCTAssertEqual(loaded?.rawData, bytes)
        let records = try await db.configurations()
        XCTAssertFalse(records.contains(where: \.isSummary))
    }

    func testRulesPersistSeparatelyFromHistoryAndSupportEpisodeOverride() async throws {
        let fixture = try Fixture()
        let configurationID = UUID()
        let lineIdentity = PlaybackSkipRuleIdentity(
            configurationID: configurationID,
            siteKey: "site",
            contentID: "show",
            lineID: "line"
        )
        let episodeIdentity = PlaybackSkipRuleIdentity(
            configurationID: configurationID,
            siteKey: "site",
            contentID: "show",
            lineID: "line",
            episodeID: "episode-2"
        )
        try await fixture.store.savePlaybackSkipRule(
            PlaybackSkipRule(
                identity: lineIdentity,
                opening: .enabled(90),
                ending: .enabled(60)
            )
        )
        try await fixture.store.savePlaybackSkipRule(
            PlaybackSkipRule(
                identity: episodeIdentity,
                opening: .disabled,
                ending: .inherited
            )
        )

        let rules = try await fixture.store.playbackSkipRules(
            configurationID: configurationID
        )
        XCTAssertEqual(rules.count, 2)
        let effective = PlaybackSkipRuleResolver.resolve(
            line: rules.first { $0.identity == lineIdentity },
            episode: rules.first { $0.identity == episodeIdentity }
        )
        XCTAssertEqual(
            effective,
            EffectivePlaybackSkipRule(
                openingEnd: nil,
                endingDuration: 60
            )
        )

        _ = try await fixture.store.deleteHistory(
            configurationID: configurationID
        )
        let rulesAfterHistoryDeletion = try await fixture.store
            .playbackSkipRules(configurationID: configurationID)
        XCTAssertEqual(
            rulesAfterHistoryDeletion.count,
            2
        )
    }

    func testInheritedOnlyRuleDeletesStoredOverride() async throws {
        let fixture = try Fixture()
        let identity = PlaybackSkipRuleIdentity(
            configurationID: UUID(),
            siteKey: "site",
            contentID: "show",
            lineID: "line",
            episodeID: "episode"
        )
        try await fixture.store.savePlaybackSkipRule(
            PlaybackSkipRule(
                identity: identity,
                opening: .disabled
            )
        )
        try await fixture.store.savePlaybackSkipRule(
            PlaybackSkipRule(identity: identity)
        )

        let rules = try await fixture.store.playbackSkipRules(
            configurationID: identity.configurationID
        )
        XCTAssertTrue(rules.isEmpty)
    }

    func testCompletionMarkerIsIndependentAndCanBeClearedWithHistoryID() async throws {
        let fixture = try Fixture()
        let configurationID = UUID()
        let identity = PlaybackSkipRuleIdentity(
            configurationID: configurationID,
            siteKey: "site",
            contentID: "show",
            lineID: "line",
            episodeID: "episode-7"
        )
        try await fixture.store.savePlaybackCompletionMarker(
            PlaybackCompletionMarker(
                identity: identity,
                historyRecordID: "history-7",
                position: 2_610,
                duration: 2_700
            )
        )
        let stored = try await fixture.store.playbackCompletionMarkers(
            configurationID: configurationID
        )
        XCTAssertEqual(stored.first?.position, 2_610)

        try await fixture.store.deletePlaybackCompletionMarkers(
            historyRecordIDs: ["history-7"]
        )
        let remaining = try await fixture.store.playbackCompletionMarkers(
            configurationID: configurationID
        )
        XCTAssertTrue(remaining.isEmpty)
    }

    private final class Fixture {
        let directory: URL
        let store: SQLiteStore

        init() throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            store = try SQLiteStore(
                databaseURL: directory.appendingPathComponent("test.sqlite3")
            )
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
