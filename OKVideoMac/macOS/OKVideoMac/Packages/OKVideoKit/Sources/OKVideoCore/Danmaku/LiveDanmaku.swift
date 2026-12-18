import Foundation

/// The owner must close on selection/session changes. Deallocation is a final
/// cancellation fence; a retained producer cannot keep a forgotten stream alive.
public final class LiveDanmakuSubscription: @unchecked Sendable {
    public let events: AsyncThrowingStream<LiveDanmakuEvent, Error>
    private let lock = NSLock()
    private var cancel: (@Sendable () -> Void)?
    public init(events: AsyncThrowingStream<LiveDanmakuEvent, Error>, cancel: @escaping @Sendable () -> Void) {
        self.events = events; self.cancel = cancel
    }
    public func close() {
        lock.lock(); let action = cancel; cancel = nil; lock.unlock()
        action?()
    }
    deinit { close() }
}

/// FongMi SiteApi uses the decoded authority and exactly one decoded path
/// segment. Split the encoded path first so an escaped slash stays in the ID.
public struct LiveDanmakuReference: Equatable, Sendable {
    public let siteKey: String
    public let id: String

    public init?(_ url: URL) { self.init(url.absoluteString) }

    public init?(_ value: String) {
        guard let separator = value.range(of: "://"), value[..<separator.lowerBound].lowercased() == "spider" else { return nil }
        let remainder = value[separator.upperBound...]
        guard !remainder.contains("?"), !remainder.contains("#"), let slash = remainder.firstIndex(of: "/") else { return nil }
        let authority = remainder[..<slash]
        let segments = remainder[slash...].split(separator: "/")
        guard let key = String(authority).removingPercentEncoding, !key.isEmpty,
              segments.count == 1, let value = String(segments[0]).removingPercentEncoding,
              !value.isEmpty else { return nil }
        siteKey = key; id = value
    }

    public var url: URL {
        // Encode each decoded component exactly once. URL(string:) on older
        // Foundation can re-encode existing escapes when raw Unicode is mixed in.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return URL(string: "spider://" + siteKey.addingPercentEncoding(withAllowedCharacters: allowed)!
            + "/" + id.addingPercentEncoding(withAllowedCharacters: allowed)!)!
    }
}

public enum LiveDanmakuEvent: Equatable, Sendable {
    public enum State: String, Sendable { case ready, retrying, error }
    case state(State, message: String)
    case comment(DanmakuComment)

    /// Same field types and limits as FongMi LiveDanmaku. Time is assigned by
    /// the local presentation clock when delivered, never trusted from a source.
    public static func parse(_ value: JSONValue, id: String = UUID().uuidString) throws -> Self {
        guard case .object(let item) = value else { throw invalid }
        if let status = item["state"] {
            guard item["text"] == nil, case .string(let raw) = status,
                  let state = State(rawValue: raw) else { throw invalid }
            var message = ""
            if let value = item["msg"] {
                guard case .string(let text) = value, text.utf16.count <= 512 else { throw invalid }
                message = text
            }
            return .state(state, message: message)
        }
        guard case .string(let text)? = item["text"],
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf16.count <= 4096 else { throw invalid }
        let type = try number(item["type"], default: 1)
        guard [1, 4, 5, 6].contains(type), let mode = DanmakuMode(rawValue: Int(type)) else { throw invalid }
        let size = try number(item["size"], default: 0)
        guard (0...96).contains(size) else { throw invalid }
        let color = try rgb(item["color"] ?? .integer(0xffffff))
        var colors: [UInt32]?
        if let value = item["colors"] {
            guard case .array(let values) = value, (2...8).contains(values.count) else { throw invalid }
            colors = try values.map(rgb)
        }
        var comment = DanmakuComment(id: id, time: 0, mode: mode, fontSize: size == 0 ? 25 : size, color: color, text: text)
        comment.gradientColors = colors
        return .comment(comment)
    }

    private static var invalid: AppError { .spider("实时弹幕返回了无效事件") }
    private static func number(_ value: JSONValue?, default fallback: Double) throws -> Double {
        guard let value else { return fallback }
        let result: Double
        switch value {
        case .integer(let n): result = Double(n)
        case .number(let n): result = n
        default: throw invalid
        }
        guard result.isFinite else { throw invalid }
        return result
    }
    private static func rgb(_ value: JSONValue) throws -> UInt32 {
        let value = try number(value, default: 0xffffff)
        guard (0...0xffffff).contains(value), value.rounded(.towardZero) == value else { throw invalid }
        return UInt32(value)
    }
}

/// An in-memory rolling window, independent of how long a source stays open.
/// Source timestamps are replaced with the local presentation clock.
public struct LiveDanmakuTimelineBuffer: Sendable {
    private var comments: [DanmakuComment] = []
    private var bytes = 0
    public static let maximumCount = 512
    public static let maximumTextBytes = 2 * 1_024 * 1_024
    public init() {}
    public var timeline: DanmakuTimeline { .init(comments: comments) }
    public var count: Int { comments.count }
    public var textBytes: Int { bytes }
    public mutating func reset() { comments.removeAll(keepingCapacity: true); bytes = 0 }

    public mutating func append(_ comment: DanmakuComment, at time: TimeInterval) {
        guard time.isFinite, time >= 0 else { return }
        if let previous = comments.last?.time, time < previous - 0.8 { reset() }
        let size = comment.text.utf8.count
        guard size <= Self.maximumTextBytes else { return }
        while let first = comments.first,
              comments.count >= Self.maximumCount || bytes + size > Self.maximumTextBytes || first.time < time - 20 {
            bytes -= first.text.utf8.count; comments.removeFirst()
        }
        var value = comment; value.time = time
        comments.append(value); bytes += size
    }
}
