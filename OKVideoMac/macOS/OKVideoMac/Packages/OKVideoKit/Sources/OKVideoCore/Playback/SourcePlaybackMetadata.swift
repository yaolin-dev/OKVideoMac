import Foundation

public struct PlaybackSubtitle: Equatable, Sendable {
    public var url: URL
    public var name: String
    public var language: String
    public var format: String
    public var flags: Int

    public init(url: URL, name: String = "", language: String = "", format: String = "", flags: Int = 0) {
        self.url = url
        self.name = name
        self.language = language
        self.format = format
        self.flags = flags
    }

    /// FongMi Sub.getFlag: zero is the default-selection flag, not disabled.
    public var selectionFlags: Int { flags == 0 ? 1 : flags }
    public var isForced: Bool { flags & 2 != 0 }
    public var isDefault: Bool { selectionFlags & 1 != 0 }

    /// Retain attributes for unchanged legacy URLs. Provider URL rewriting
    /// must update `subtitleTracks` directly so attributes follow each URL.
    static func replacingURLs(_ urls: [URL], in tracks: [Self]) -> [Self] {
        urls.map { url in tracks.first { $0.url == url } ?? Self(url: url) }
    }
}

/// Provider intervals use milliseconds; player-facing positions use seconds.
public struct PlaybackSkipSegment: Equatable, Sendable {
    public enum Kind: String, Sendable { case opening, middle, ending }
    public let kind: Kind
    public let startMilliseconds: Int64
    public let endMilliseconds: Int64?

    public init?(kind: Kind, startMilliseconds: Int64, endMilliseconds: Int64?) {
        guard startMilliseconds >= 0 else { return nil }
        if let endMilliseconds {
            guard endMilliseconds > startMilliseconds else { return nil }
        } else {
            guard kind == .ending, startMilliseconds > 0 else { return nil }
        }
        self.kind = kind
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
    }

    public var start: TimeInterval { Double(startMilliseconds) / 1_000 }
    public var end: TimeInterval? { endMilliseconds.map { Double($0) / 1_000 } }
    public func contains(_ position: TimeInterval) -> Bool {
        position.isFinite && position >= start && (end.map { position < $0 } ?? true)
    }
}

/// The template addresses a Result JSON endpoint, not the media itself.
/// FongMi TimeshiftPlayback supplies epoch milliseconds, or zero for live.
public struct PlaybackTimeshift: Equatable, Sendable {
    public let urlTemplate: String
    public let startMilliseconds: Int64
    public let windowMilliseconds: Int64
    private static let marker = #"\{time\}|%7Btime%7D"#

    public init?(urlTemplate: String, startMilliseconds: Int64, windowMilliseconds: Int64) {
        guard startMilliseconds > 0, windowMilliseconds > 0,
              urlTemplate.range(of: Self.marker, options: [.regularExpression, .caseInsensitive]) != nil,
              Self.endpoint(urlTemplate, time: 0) != nil else { return nil }
        self.urlTemplate = urlTemplate
        self.startMilliseconds = startMilliseconds
        self.windowMilliseconds = windowMilliseconds
    }

    public func bounds(nowMilliseconds: Int64) -> ClosedRange<Int64>? {
        guard nowMilliseconds > startMilliseconds else { return nil }
        return max(startMilliseconds, nowMilliseconds - windowMilliseconds)...nowMilliseconds
    }

    public func endpoint(atMilliseconds time: Int64) -> URL? {
        guard time >= 0 else { return nil }
        return Self.endpoint(urlTemplate, time: time)
    }

    public func seekEndpoint(position: TimeInterval, nowMilliseconds: Int64) -> URL? {
        seekTimeMilliseconds(position: position, nowMilliseconds: nowMilliseconds).flatMap(endpoint(atMilliseconds:))
    }

    public func seekTimeMilliseconds(position: TimeInterval, nowMilliseconds: Int64) -> Int64? {
        guard position.isFinite, let bounds = bounds(nowMilliseconds: nowMilliseconds) else { return nil }
        let duration = Double(bounds.upperBound - bounds.lowerBound) / 1_000
        if position >= duration { return 0 }
        let offset = max(position, 0) * 1_000
        guard let milliseconds = Int64(exactly: offset.rounded(.down)) else { return nil }
        let bounded = min(milliseconds, bounds.upperBound - bounds.lowerBound)
        return bounds.lowerBound + bounded
    }

    private static func endpoint(_ template: String, time: Int64) -> URL? {
        let value = template.replacingOccurrences(of: marker, with: String(time), options: [.regularExpression, .caseInsensitive])
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host?.isEmpty == false else { return nil }
        return url
    }
}

public struct ProviderWebRequest: Equatable, Sendable {
    public enum Mode: String, Sendable { case browser, view }
    public struct CookieGroup: Equatable, Sendable {
        public let url: URL
        public let keys: [String]
        public init?(url: URL, keys: [String]) {
            guard ProviderWebRequest.isWebURL(url), !keys.isEmpty,
                  keys.allSatisfy(ProviderWebRequest.isCookieKey) else { return nil }
            self.url = url
            self.keys = keys
        }
    }
    public struct CookieSnapshot: Equatable, Sendable {
        fileprivate let request: ProviderWebRequest
        fileprivate let values: [[String: String]]
    }

    public let url: URL
    public let mode: Mode
    public let cookies: [CookieGroup]

    public init?(url: URL, mode: Mode = .browser, cookies: [CookieGroup] = []) {
        guard Self.isWebURL(url) else { return nil }
        self.url = url
        self.mode = mode
        self.cookies = cookies
    }

    public func snapshot(headers: [URL: String]) -> CookieSnapshot {
        CookieSnapshot(request: self, values: cookies.map { Self.cookieValues(headers[$0.url] ?? "") })
    }

    /// Any one group may finish login, but every key in that group must be
    /// nonempty, with at least one value changed on its own origin.
    public func isComplete(page: URL, initial: CookieSnapshot, headers: [URL: String]) -> Bool {
        guard initial.request == self, initial.values.count == cookies.count else { return false }
        return cookies.enumerated().contains { index, group in
            guard Self.sameOrigin(group.url, page) else { return false }
            let current = Self.cookieValues(headers[group.url] ?? "")
            return group.keys.allSatisfy { current[$0]?.isEmpty == false }
                && group.keys.contains { current[$0] != initial.values[index][$0] }
        }
    }

    public static func isWebURL(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host?.isEmpty == false
    }

    private static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
        guard isWebURL(first), isWebURL(second) else { return false }
        let a = first.scheme!.lowercased(), b = second.scheme!.lowercased()
        return a == b && first.host?.lowercased() == second.host?.lowercased()
            && (first.port ?? (a == "https" ? 443 : 80)) == (second.port ?? (b == "https" ? 443 : 80))
    }

    private static func isCookieKey(_ value: String) -> Bool {
        let forbidden = "()<>@,;:\\\"/[]?={}"
        return !value.isEmpty && value.unicodeScalars.allSatisfy {
            $0.value > 0x20 && $0.value < 0x7f && !forbidden.unicodeScalars.contains($0)
        }
    }

    private static func cookieValues(_ header: String) -> [String: String] {
        var values: [String: String] = [:]
        for item in header.split(separator: ";") {
            guard let separator = item.firstIndex(of: "="), separator != item.startIndex else { continue }
            let key = item[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
            values[key] = item[item.index(after: separator)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return values
    }
}

public enum FongMiPlaybackMetadata {
    public static func positionMilliseconds(_ value: JSONValue?) -> Double? {
        let number: Double?
        switch value {
        case .integer(let value): number = Double(value)
        case .number(let value): number = value
        case .string(let value): number = Double(value)
        default: number = nil
        }
        guard let number, number.isFinite, number >= 0 else { return nil }
        return number
    }

    public static func subtitles(_ value: JSONValue?) -> [PlaybackSubtitle] {
        guard case .array(let values) = value else { return [] }
        return values.prefix(256).compactMap { value in
            if case .string(let raw) = value, let url = URL(string: raw), !raw.isEmpty {
                return PlaybackSubtitle(url: url, name: url.lastPathComponent, flags: 2)
            }
            guard let object = value.objectValue, let raw = object["url"]?.stringValue,
                  !raw.isEmpty, let url = URL(string: raw) else { return nil }
            return PlaybackSubtitle(url: url, name: object["name"]?.stringValue ?? "",
                language: object["lang"]?.stringValue ?? "", format: object["format"]?.stringValue ?? "",
                flags: integer(object["flag"]).flatMap(Int.init(exactly:)) ?? 0)
        }
    }

    public static func skips(_ value: JSONValue?) -> [PlaybackSkipSegment] {
        guard case .array(let values) = value else { return [] }
        return values.prefix(512).compactMap { value in
            guard let object = value.objectValue, let kindName = object["type"]?.stringValue,
                  let kind = PlaybackSkipSegment.Kind(rawValue: kindName), let start = integer(object["start"]) else { return nil }
            let end: Int64?
            if let raw = object["end"], raw != .null {
                guard let parsed = integer(raw) else { return nil }; end = parsed
            } else { end = nil }
            return PlaybackSkipSegment(kind: kind, startMilliseconds: start, endMilliseconds: end)
        }
    }

    public static func timeshift(_ value: JSONValue?) -> PlaybackTimeshift? {
        guard let object = value?.objectValue, let url = object["url"]?.stringValue,
              let start = integer(object["start"]), let window = integer(object["window"]) else { return nil }
        return PlaybackTimeshift(urlTemplate: url, startMilliseconds: start, windowMilliseconds: window)
    }

    public static func web(_ value: JSONValue?) -> ProviderWebRequest? {
        guard let object = value?.objectValue, let rawURL = object["url"]?.stringValue,
              let url = URL(string: rawURL) else { return nil }
        let mode: ProviderWebRequest.Mode
        if let raw = object["mode"], raw != .null {
            guard let text = raw.stringValue, let parsed = ProviderWebRequest.Mode(rawValue: text) else { return nil }
            mode = parsed
        } else { mode = .browser }
        var groups: [ProviderWebRequest.CookieGroup] = []
        if let raw = object["cookie"], raw != .null {
            guard case .array(let values) = raw, values.count <= 64 else { return nil }
            for value in values {
                guard let group = value.objectValue, case .array(let keys)? = group["keys"],
                      keys.count <= 128, keys.allSatisfy({ $0.stringValue != nil }) else { return nil }
                let groupURL: URL
                if let raw = group["url"], raw != .null {
                    guard let text = raw.stringValue, let parsed = URL(string: text) else { return nil }
                    groupURL = parsed
                } else { groupURL = url }
                guard let parsed = ProviderWebRequest.CookieGroup(url: groupURL, keys: keys.compactMap(\.stringValue)) else { return nil }
                groups.append(parsed)
            }
        }
        return ProviderWebRequest(url: url, mode: mode, cookies: groups)
    }

    private static func integer(_ value: JSONValue?) -> Int64? {
        switch value {
        case .integer(let value): return value
        case .number(let value) where value.isFinite && value >= Double(Int64.min) && value < Double(Int64.max): return Int64(value)
        case .string(let value): return Int64(value)
        default: return nil
        }
    }
}
