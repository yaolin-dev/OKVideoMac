import Foundation
import OKVideoCore

/// Captured before /play. Neither a provider-supplied opt nor a later browser
/// selection can change the playback that owns a native host request.
struct NodePlaybackHostOwner: Equatable, Sendable {
    let request: NodeTransferPlaybackContext
    let configurationID: UUID
    let semanticRevision: String
    let profileKey: String
    let siteKey: String
    let siteIdentity: String?
    let modulePath: String

    func accepts(options: JSONValue, profileKey: String) -> Bool {
        guard request.requestGeneration <= UInt64(Int64.max), self.profileKey == profileKey, let opt = options.objectValue,
              let id = opt["playbackRequestID"]?.stringValue.flatMap(UUID.init(uuidString:)),
              id == request.requestID,
              opt["requestGeneration"] == .integer(Int64(request.requestGeneration)),
              opt["configurationID"]?.stringValue.flatMap(UUID.init(uuidString:)) == configurationID,
              opt["semanticRevision"]?.stringValue == semanticRevision,
              opt["runtimeModulePath"]?.stringValue == modulePath,
              opt["siteIdentity"]?.stringValue == siteIdentity else { return false }
        return true
    }
}

enum NodePlaybackHost {
    typealias Handler = @Sendable (String, JSONValue, String) async -> JSONValue
    static let failure: JSONValue = .object(["ok": .bool(false), "success": .bool(false), "code": .integer(-1)])
    static let success: JSONValue = .object(["ok": .bool(true), "success": .bool(true), "code": .integer(0)])

    static func info(title: String, episode: String, flag: String, id: String,
                     url: String, key: String, position: TimeInterval, duration: TimeInterval) -> JSONValue {
        let fileID = id.isEmpty ? url : id
        let name = URL(string: fileID)?.lastPathComponent
        return .object([
            "ok": .bool(true), "success": .bool(true), "code": .integer(0),
            "title": .string(title), "episodeName": .string(episode),
            "fileName": .string(name.flatMap { $0.isEmpty ? nil : $0 } ?? fileID),
            "flag": .string(flag), "id": .string(id), "url": .string(url), "key": .string(key),
            "position": .integer(milliseconds(position)), "duration": .integer(milliseconds(duration))
        ])
    }

    private static func milliseconds(_ seconds: TimeInterval) -> Int64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int64(min(9_007_199_254_740_000, (seconds * 1000).rounded(.towardZero)))
    }
}
