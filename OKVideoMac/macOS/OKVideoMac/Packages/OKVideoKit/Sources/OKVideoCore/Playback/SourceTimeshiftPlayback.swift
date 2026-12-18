import Foundation

/// A moving provider window is independent of the native file's timeline.
/// Positions and durations exposed to the player controls are seconds.
public struct SourceTimeshiftTimeline: Equatable, Sendable {
    public struct Presentation: Equatable, Sendable {
        public let position: TimeInterval
        public let duration: TimeInterval
    }

    public let configuration: PlaybackTimeshift
    public private(set) var requestedTimeMilliseconds: Int64
    private var epochOffsetMilliseconds: Double?
    public var isReplaying: Bool { requestedTimeMilliseconds != 0 }

    public init?(configuration: PlaybackTimeshift, requestedTimeMilliseconds: Int64 = 0) {
        guard requestedTimeMilliseconds >= 0 else { return nil }
        self.configuration = configuration
        self.requestedTimeMilliseconds = requestedTimeMilliseconds
        epochOffsetMilliseconds = requestedTimeMilliseconds == 0 ? nil : Double(requestedTimeMilliseconds)
    }

    public mutating func presentation(nativePosition: TimeInterval, ready: Bool,
                                       nowMilliseconds: Int64, sourceWindowStartMilliseconds: Int64? = nil) -> Presentation? {
        guard let bounds = configuration.bounds(nowMilliseconds: nowMilliseconds),
              nativePosition.isFinite, nativePosition >= 0, (nativePosition * 1_000).isFinite else { return nil }
        let duration = Double(bounds.upperBound - bounds.lowerBound) / 1_000
        let epoch: Double
        if isReplaying, let sourceWindowStartMilliseconds, sourceWindowStartMilliseconds >= 0 {
            epoch = Double(sourceWindowStartMilliseconds) + nativePosition * 1_000
        } else {
            if epochOffsetMilliseconds == nil {
                // The initial live frame anchors at the live edge only once
                // ready. Loading/buffering must not move that anchor.
                guard ready else { return Presentation(position: duration, duration: duration) }
                epochOffsetMilliseconds = Double(nowMilliseconds) - nativePosition * 1_000
            }
            epoch = epochOffsetMilliseconds! + nativePosition * 1_000
        }
        guard epoch.isFinite else { return nil }
        return Presentation(position: min(duration, max(0, (epoch - Double(bounds.lowerBound)) / 1_000)), duration: duration)
    }

    public mutating func sourceRestarted() {
        if !isReplaying { epochOffsetMilliseconds = nil }
    }

    public static func milliseconds(_ date: Date) -> Int64? {
        let milliseconds = date.timeIntervalSince1970 * 1_000
        guard milliseconds.isFinite else { return nil }
        return Int64(exactly: milliseconds.rounded(.down))
    }
}

public struct SourceTimeshiftMedia: Equatable, Sendable {
    public let url: URL
    public let headers: HTTPHeaders
    public let format: String?
}

/// Ownership and presentation for one source window. The operation identity
/// prevents late HTTP completions from replacing a newer seek or episode.
public struct SourceTimeshiftPlaybackSession: Equatable, Sendable {
    public struct Operation: Equatable, Sendable {
        public let id: UUID
        public let endpoint: URL
        public let timeMilliseconds: Int64
    }
    public private(set) var requestID: UUID
    public private(set) var timeline: SourceTimeshiftTimeline
    public private(set) var nativeSnapshot = PlayerSnapshot(status: .loading)
    public private(set) var operation: Operation?
    public private(set) var isApplying = false

    public init?(configuration: PlaybackTimeshift?, requestID: UUID, nowMilliseconds: Int64) {
        guard let configuration, configuration.bounds(nowMilliseconds: nowMilliseconds) != nil,
              let timeline = SourceTimeshiftTimeline(configuration: configuration) else { return nil }
        self.requestID = requestID
        self.timeline = timeline
    }

    public mutating func beginSeek(position: TimeInterval, nowMilliseconds: Int64) -> Operation? {
        guard !isApplying,
              let time = timeline.configuration.seekTimeMilliseconds(position: position, nowMilliseconds: nowMilliseconds),
              let endpoint = timeline.configuration.endpoint(atMilliseconds: time) else { return nil }
        let operation = Operation(id: UUID(), endpoint: endpoint, timeMilliseconds: time)
        self.operation = operation
        return operation
    }

    @discardableResult
    public mutating func beginApplying(_ operation: Operation, requestID: UUID) -> Bool {
        guard self.operation == operation, !isApplying,
              let timeline = SourceTimeshiftTimeline(configuration: timeline.configuration,
                requestedTimeMilliseconds: operation.timeMilliseconds) else { return false }
        self.requestID = requestID
        self.timeline = timeline
        nativeSnapshot = PlayerSnapshot(status: .loading)
        isApplying = true
        return true
    }

    @discardableResult
    public mutating func finish(_ operation: Operation) -> Bool {
        guard self.operation == operation else { return false }
        self.operation = nil
        isApplying = false
        return true
    }

    public func restored(requestID: UUID) -> Self {
        var value = self
        value.requestID = requestID
        value.operation = nil
        value.isApplying = false
        value.timeline.sourceRestarted()
        return value
    }

    public mutating func observe(_ snapshot: PlayerSnapshot, requestID: UUID?, nowMilliseconds: Int64) -> PlayerSnapshot? {
        guard requestID == self.requestID else { return nil }
        nativeSnapshot = snapshot
        return presentation(nowMilliseconds: nowMilliseconds)
    }

    public mutating func presentation(nowMilliseconds: Int64) -> PlayerSnapshot? {
        var snapshot = nativeSnapshot
        let ready = snapshot.status == .playing || snapshot.status == .paused
        guard let value = timeline.presentation(nativePosition: snapshot.position, ready: ready, nowMilliseconds: nowMilliseconds) else { return nil }
        snapshot.position = value.position
        snapshot.duration = value.duration
        snapshot.isSeekable = true
        snapshot.historyProgressIsReliable = false
        snapshot.isSeeking = operation != nil
        snapshot.seekTarget = operation.flatMap { operation in
            guard operation.timeMilliseconds != 0 else { return value.duration }
            guard let bounds = timeline.configuration.bounds(nowMilliseconds: nowMilliseconds) else { return nil }
            return min(value.duration, max(0, Double(operation.timeMilliseconds - bounds.lowerBound) / 1_000))
        }
        return snapshot
    }
}

/// Fetches the Result endpoint once, never probes it as media or runs parsers.
/// Provider-owned transports can use `decode` after fetching in their runtime.
public struct SourceTimeshiftResolver {
    public static let maximumResponseBytes = 2 * 1_024 * 1_024
    private let httpClient: HTTPClient

    public init(httpClient: HTTPClient) { self.httpClient = httpClient }

    public func resolve(endpoint: URL) async throws -> SourceTimeshiftMedia {
        guard ProviderWebRequest.isWebURL(endpoint) else { throw AppError.playback("时移接口地址无效") }
        try Task.checkCancellation()
        let response = try await httpClient.send(.init(url: endpoint, timeout: 15, totalTimeout: 15,
            maximumResponseBytes: Self.maximumResponseBytes, earlyResponseLimitBytes: Self.maximumResponseBytes,
            retryPolicy: .none))
        try Task.checkCancellation()
        guard (200..<300).contains(response.statusCode), !response.body.isEmpty else {
            throw AppError.playback("时移接口没有返回有效结果（HTTP \(response.statusCode)）")
        }
        guard response.body.count <= Self.maximumResponseBytes else {
            throw HTTPClientError.responseTooLarge(limit: Self.maximumResponseBytes, actual: response.body.count)
        }
        return try Self.decode(JSONDecoder().decode(JSONValue.self, from: response.body))
    }

    public static func decode(_ value: JSONValue) throws -> SourceTimeshiftMedia {
        let result = try SpiderResponseMapper.player(value, site: .init(key: "timeshift", name: "Timeshift", type: 1, api: ""))
        // FongMi Result.getRealUrl concatenates playUrl and the selected URL.
        let raw = (result.playURL ?? "") + result.url
        // The Result endpoint is HTTP, but its media may use any supported
        // network transport. A remote response is not a local-file grant.
        guard !result.needsParsing, let url = URL(string: raw), !url.isFileURL,
              MediaURLClassifier.isSupportedAbsoluteMediaURL(url) else {
            throw AppError.playback("时移接口没有返回可直接播放的地址")
        }
        return SourceTimeshiftMedia(url: url, headers: result.headers, format: result.format)
    }
}
