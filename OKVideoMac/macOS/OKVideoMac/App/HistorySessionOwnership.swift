import Foundation
import OKVideoCore
import OKVideoPersistence

/// A delete can suspend while a new playback claims the same history row.
/// Only retire the sessions selected before the database transaction.
struct HistorySessionOwnership {
    private var owners: [HistoryRecord.ID: UUID] = [:]
    private var suppressed = Set<UUID>()

    func permits(_ session: UUID) -> Bool { !suppressed.contains(session) }

    mutating func register(_ write: PlaybackHistoryWrite, history: [HistoryRecord]) {
        guard !write.incognito, permits(write.sessionID) else { return }
        owners[write.record.id] = write.sessionID
        if let original = write.replacedRecord, original.id != write.record.id,
           !history.contains(where: { $0.id == original.id && $0.watchedAt > original.watchedAt }) {
            owners[original.id] = write.sessionID
        }
    }

    struct Deletion {
        let ids: Set<HistoryRecord.ID>
        var sessions: Set<UUID>

        mutating func includeCurrent(_ write: PlaybackHistoryWrite?) {
            guard let write, ids.contains(write.record.id)
                || write.replacedRecord.map({ ids.contains($0.id) }) == true else { return }
            sessions.insert(write.sessionID)
        }
    }

    func deletion(for records: [HistoryRecord], session: UUID, pending: PendingCloudPlayback?,
                  queued: PlaybackHistoryWrite?, requested: HistoryRecord?) -> Deletion {
        let ids = Set(records.map(\.id))
        var sessions = Set(ids.compactMap { owners[$0] })
        if let pending {
            let id = HistoryRecord(configurationID: pending.configurationID, siteKey: pending.detail.summary.siteKey,
                videoID: pending.detail.summary.videoID, title: pending.detail.summary.title, sourceKey: pending.source.id).id
            if ids.contains(id) { sessions.insert(session) }
        }
        if let queued, ids.contains(queued.record.id) { sessions.insert(queued.sessionID) }
        if let requested, ids.contains(requested.id) { sessions.insert(session) }
        return Deletion(ids: ids, sessions: sessions)
    }

    mutating func commit(_ deletion: Deletion, deleted: Set<HistoryRecord.ID>) -> Set<HistoryRecord.ID> {
        suppressed.formUnion(deletion.sessions)
        let affected = deleted.filter { id in
            owners[id].map { deletion.sessions.contains($0) } ?? true
        }
        for id in affected { owners.removeValue(forKey: id) }
        return affected
    }
}

/// Keeps only explicitly reusable media. A live URL/TTL is not proof that a
/// mutable provider proxy still returns the original file.
struct HistoryPlaybackSessionCache {
    static let defaultLifetime: TimeInterval = 2 * 60 * 60
    static let defaultCapacity = 24

    private struct Entry {
        var playback: ActivePlaybackContext
        var lastUsedAt: Date
    }

    private var entries: [HistoryRecord.ID: Entry] = [:]
    let lifetime: TimeInterval
    let capacity: Int

    init(
        lifetime: TimeInterval = defaultLifetime,
        capacity: Int = defaultCapacity
    ) {
        self.lifetime = max(0, lifetime)
        self.capacity = max(1, capacity)
    }

    var count: Int { entries.count }

    mutating func store(
        _ playback: ActivePlaybackContext,
        for recordIDs: Set<HistoryRecord.ID>,
        now: Date = Date()
    ) {
        prune(now: now)
        guard Self.canReuse(playback, now: now) else {
            remove(recordIDs)
            return
        }
        for recordID in recordIDs {
            entries[recordID] = Entry(
                playback: playback,
                lastUsedAt: now
            )
        }
        while entries.count > capacity,
              let oldest = entries.min(by: {
                  $0.value.lastUsedAt < $1.value.lastUsedAt
              })?.key {
            entries.removeValue(forKey: oldest)
        }
    }

    mutating func playback(
        for recordID: HistoryRecord.ID,
        now: Date = Date()
    ) -> ActivePlaybackContext? {
        prune(now: now)
        guard var entry = entries[recordID] else { return nil }
        guard Self.canReuse(entry.playback, now: now) else {
            entries.removeValue(forKey: recordID)
            return nil
        }
        entry.lastUsedAt = now
        entries[recordID] = entry
        return entry.playback
    }

    mutating func remove(_ recordID: HistoryRecord.ID) {
        entries.removeValue(forKey: recordID)
    }

    mutating func remove(_ recordIDs: Set<HistoryRecord.ID>) {
        for recordID in recordIDs {
            entries.removeValue(forKey: recordID)
        }
    }

    mutating func removeAll() {
        entries.removeAll()
    }

    static func canReuse(_ playback: ActivePlaybackContext, now: Date = Date()) -> Bool {
        if let session = playback.playbackResult?.mediaSession {
            return session.historyReusePolicy == .immutableResource
                && session.resourceReference.stability == .providerStable
                && session.resourceReference.configurationIdentity == playback.configurationID.uuidString.lowercased()
                && session.resourceReference.siteIdentity == playback.detail.summary.siteKey
                && session.resourceReference.sourceIdentity == playback.source.stableIdentity
                && session.resourceReference.episodeIdentity == playback.episode.stableIdentity
                && playback.providerResourceReference == session.resourceReference
                && (session.expiresAt.map { $0 > now } ?? false)
                && (session.resourceReference.expiresAt.map { $0 > now } ?? true)
                && session.mediaURL == playback.media.url.absoluteString
        }
        return playback.providerResourceReference == nil
            && PlaybackPersistencePolicy.sanitizedMediaReference(playback.media.url.absoluteString) != nil
    }

    private mutating func prune(now: Date) {
        entries = entries.filter {
            now.timeIntervalSince($0.value.lastUsedAt) <= lifetime
        }
    }
}

struct PlaybackHistoryWrite {
    let record: HistoryRecord
    let incognito: Bool
    let requestID: UUID?
    let replacedRecord: HistoryRecord?
    let sessionID: UUID
}
