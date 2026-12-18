import XCTest
import OKVideoCore
@testable import OKVideoPersistence

final class ConfigurationDepotPersistenceTests: XCTestCase {
    private let parent = URL(string: "https://example.invalid/depot")!
    private let child = URL(string: "https://example.invalid/child")!
    private let leaf = URL(string: "https://example.invalid/leaf")!
    private func store() throws -> SQLiteStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return try SQLiteStore(databaseURL: folder.appendingPathComponent("test.sqlite3"))
    }
    private func record(_ url: URL, id: UUID = UUID(), time: Double = 100) -> StoredConfiguration {
        .init(id: id, name: "Selected", sourceKind: .remote, sourceValue: url.absoluteString,
              baseURL: url.deletingLastPathComponent(), rawData: Data(#"{ "sites": [] }"#.utf8),
              updatedAt: Date(timeIntervalSince1970: time), isActive: true)
    }
    private func selection(_ parent: URL?, _ child: URL) -> ConfigurationDepotSelection {
        .init(parentURL: parent, parentName: "Parent", childURL: child, childName: "Child")
    }
    func testAtomicImportKeepsOriginalBytesAndDeletionRemovesOnlyAssociation() async throws {
        let db = try store(), item = record(child), trail = [selection(parent, child)]
        let committed = try await db.commitImportedConfiguration(item, depotTrail: trail)
        XCTAssertEqual(committed, [item])
        let restored = try await db.configurationDepotTrail(id: item.id)
        XCTAssertEqual(restored, trail)
        try await db.deleteConfiguration(id: item.id)
        let removed = try await db.setting(forKey: "configuration.depot.v1." + item.id.uuidString)
        XCTAssertNil(removed)
    }
    func testInvalidAssociationRollsBackConfigurationAndActivation() async throws {
        let db = try store(), original = record(parent), invalid = record(child)
        try await db.saveConfiguration(original)
        do {
            _ = try await db.commitImportedConfiguration(invalid, depotTrail: [selection(parent, leaf)])
            XCTFail("Mismatched selected URL must roll back")
        } catch {}
        let all = try await db.configurations()
        XCTAssertEqual(all, [original])
        for trail in [[selection(URL(fileURLWithPath: "/tmp/private"), child)],
                      [selection(parent, leaf), selection(parent, child)]] {
            do { _ = try await db.commitImportedConfiguration(invalid, depotTrail: trail); XCTFail() } catch {}
        }
        let active = try await db.activeConfiguration()
        XCTAssertEqual(active, original)
    }
    func testOrdinaryRefreshPreservesParentAndStaleRefreshCannotRewriteIt() async throws {
        let db = try store(), item = record(child), trail = [selection(parent, child)]
        _ = try await db.commitImportedConfiguration(item, depotTrail: trail)
        let newer = record(child, id: item.id, time: 101)
        let refreshed = try await db.refreshActiveConfiguration(newer, expectedUpdatedAt: item.updatedAt)
        XCTAssertTrue(refreshed)
        let stale = try await db.refreshActiveConfiguration(record(leaf, id: item.id, time: 102),
            expectedUpdatedAt: item.updatedAt, resolvedDepotSource: leaf, depotTrail: [selection(child, leaf)])
        XCTAssertFalse(stale)
        let restored = try await db.configurationDepotTrail(id: item.id)
        XCTAssertEqual(restored, trail)
    }
    func testRefreshAppendsConnectedTrailAndRollsBackDisconnectedTrail() async throws {
        let db = try store(), item = record(child), trail = [selection(parent, child)]
        _ = try await db.commitImportedConfiguration(item, depotTrail: trail)
        let newer = record(leaf, id: item.id, time: 101)
        do {
            _ = try await db.refreshActiveConfiguration(newer, expectedUpdatedAt: item.updatedAt,
                resolvedDepotSource: leaf, depotTrail: [selection(parent, leaf)])
            XCTFail()
        } catch {}
        let unchanged = try await db.activeConfiguration()
        XCTAssertEqual(unchanged, item)
        let refreshed = try await db.refreshActiveConfiguration(newer, expectedUpdatedAt: item.updatedAt,
            resolvedDepotSource: leaf, depotTrail: [selection(child, leaf)])
        XCTAssertTrue(refreshed)
        let restored = try await db.configurationDepotTrail(id: item.id)
        XCTAssertEqual(restored, trail + [selection(child, leaf)])
    }
    func testLocalParentHasNoPersistedFileGrantAndCancelledImportWritesNothing() async throws {
        let db = try store(), item = record(child)
        _ = try await db.commitImportedConfiguration(item, depotTrail: [selection(nil, child)])
        let restored = try await db.configurationDepotTrail(id: item.id)
        XCTAssertNil(restored.first?.parentURL)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await db.commitImportedConfiguration(self.record(self.leaf), depotTrail: [self.selection(self.parent, self.leaf)])
        }
        do { _ = try await cancelled.value; XCTFail() } catch is CancellationError {} catch { XCTFail("\(error)") }
        let all = try await db.configurations()
        XCTAssertEqual(all, [item])
    }
}
