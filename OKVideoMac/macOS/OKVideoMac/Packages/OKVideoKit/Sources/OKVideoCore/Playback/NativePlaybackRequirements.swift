import Foundation

/// This describes the shipped native player's capabilities, not Android's.
/// Error messages never interpolate license keys, URLs, headers or opaque IDs.
public enum NativePlaybackRequirementError: LocalizedError, Equatable, Sendable {
    case drm(String)
    case downloadTask

    public var errorDescription: String? {
        switch self {
        case .drm(let type):
            return "此播放结果需要 \(type) 授权或解密，当前 macOS 播放器尚未接入该能力。请使用兼容的播放器或其他播放线路。"
        case .downloadTask:
            return "此地址需要磁力、迅雷或种子下载任务解析，当前 macOS 版本尚未接入对应运行组件。请使用已解析的媒体直链或其他播放线路。"
        }
    }
}

public enum NativePlaybackRequirements {
    public static func drmIssue(_ value: JSONValue?) -> NativePlaybackRequirementError? {
        guard let value, value != .null else { return nil }
        if case .string(let string) = value, string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        if case .object(let fields) = value {
            let empty = fields.allSatisfy { key, value in
                if value == .null { return true }
                switch key {
                case "type", "key": return value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
                case "header": return value == .object([:])
                case "forceKey": return value == .bool(false)
                default: return false
                }
            }
            if empty { return nil }
            let type = fields["type"]?.stringValue?.lowercased() ?? ""
            for (token, label) in [("widevine", "Widevine"), ("playready", "PlayReady"), ("clearkey", "ClearKey")] {
                if type.contains(token) { return .drm(label) }
            }
        }
        return .drm("DRM")
    }

    public static func validate(drm: JSONValue?) throws {
        if let issue = drmIssue(drm) { throw issue }
    }

    /// Call only after resolving provider/parser inputs to the final media URL.
    public static func validate(url: URL, drm: JSONValue? = nil) throws {
        try validate(drm: drm)
        let scheme = url.scheme?.lowercased() ?? ""
        if ["magnet", "thunder", "ed2k"].contains(scheme)
            || (["http", "https", "file"].contains(scheme) && url.pathExtension.lowercased() == "torrent") {
            throw NativePlaybackRequirementError.downloadTask
        }
    }
}
