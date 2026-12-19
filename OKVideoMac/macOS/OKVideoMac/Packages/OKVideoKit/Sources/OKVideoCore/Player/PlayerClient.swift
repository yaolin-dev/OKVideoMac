import Foundation

public enum PlayerStatus: Equatable, Sendable {
    case idle
    case loading
    case playing
    case paused
    case buffering
    case ended
    case stopped
    case failed(String)
}

public enum MediaTrackType: String, Codable, Sendable {
    case video
    case audio
    case subtitle
}

public struct MediaTrack: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var type: MediaTrackType
    public var title: String
    public var language: String?
    public var isSelected: Bool
    /// Optional so persisted track snapshots from older versions still decode.
    public var isForced: Bool?
    public var isDefault: Bool?

    public init(
        id: Int,
        type: MediaTrackType,
        title: String,
        language: String? = nil,
        isSelected: Bool = false,
        isForced: Bool? = nil,
        isDefault: Bool? = nil
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.language = language
        self.isSelected = isSelected
        self.isForced = isForced
        self.isDefault = isDefault
    }
}

/// Correlates native seek observations with the initiating UI operation.
public struct PlayerSeekTransaction: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case pending, completed, failed }
    public let id: UUID
    public let target: TimeInterval
    public var phase: Phase
    public var failureReason: String? = nil
    public var awaitsNativeCompletion: Bool { phase == .pending || (phase == .failed && failureReason != nil) }
    public init(id: UUID, target: TimeInterval, phase: Phase = .pending) {
        self.id = id; self.target = target; self.phase = phase
    }
}

public enum PlaybackMediaNetworkRoute: Equatable, Sendable {
    case direct, systemProxy, providerManaged, unsupportedProxy, localFile, otherProtocol
}

public struct PlayerSnapshot: Equatable, Sendable {
    /// Native terminal code, cleared by each new load. Not parsed from log text.
    public var nativeFailureCode: Int32? = nil
    /// The finite reader already exhausted its retries or rejected the response.
    /// An explicit retry starts a new load with a fresh budget.
    public var mediaReadFailureIsFinal = false
    public var subtitleSettings = PlayerSubtitleSettings()
    public var mediaNetworkRoute: PlaybackMediaNetworkRoute? = nil
    public var mediaProxyPreference: Bool? = nil
    public var seekTransaction: PlayerSeekTransaction? = nil
    /// False while seek recovery is unconfirmed or playback has failed. UI
    /// position remains the native observation; persistence must not treat it
    /// as confirmed viewing progress.
    public var historyProgressIsReliable: Bool = true
    public var status: PlayerStatus
    public var position: TimeInterval
    /// Monotonic time when the player observed position; independent of UI delivery.
    public var positionSampleUptime: TimeInterval? = nil
    public var duration: TimeInterval
    public var bufferedPercent: Double
    public var networkSpeedBytesPerSecond: Int64
    /// True while mpv is locating and decoding the requested timeline point.
    /// This is intentionally independent from `status`: a paused player can
    /// seek, and a seek can also wait for the network cache.
    public var isSeeking: Bool
    /// True only when mpv has paused playback to refill its cache.
    public var isPausedForCache: Bool
    /// The user-requested seek destination. Internal mpv resyncs may leave it
    /// nil while `isSeeking` is true.
    public var seekTarget: TimeInterval?
    public var volume: Double
    public var isMuted: Bool
    public var speed: Double
    public var tracks: [MediaTrack]
    public var mediaInfo: PlaybackMediaInfo? = nil
    public var isSeekable: Bool? = nil
    /// A recognized local bridge file can revalidate its ranges on explicit user seek.
    public var canVerifySeekRange = false
    public var videoWidth: Int
    public var videoHeight: Int

    public init(
        status: PlayerStatus = .idle,
        position: TimeInterval = 0,
        duration: TimeInterval = 0,
        bufferedPercent: Double = 0,
        networkSpeedBytesPerSecond: Int64 = 0,
        isSeeking: Bool = false,
        isPausedForCache: Bool = false,
        seekTarget: TimeInterval? = nil,
        volume: Double = 100,
        isMuted: Bool = false,
        speed: Double = 1,
        tracks: [MediaTrack] = [],
        videoWidth: Int = 0,
        videoHeight: Int = 0
    ) {
        self.status = status
        self.position = position
        self.duration = duration
        self.bufferedPercent = bufferedPercent
        self.networkSpeedBytesPerSecond = max(0, networkSpeedBytesPerSecond)
        self.isSeeking = isSeeking
        self.isPausedForCache = isPausedForCache
        self.seekTarget = seekTarget.flatMap {
            $0.isFinite && $0 >= 0 ? $0 : nil
        }
        self.volume = volume
        self.isMuted = isMuted
        self.speed = speed
        self.tracks = tracks
        self.videoWidth = max(0, videoWidth)
        self.videoHeight = max(0, videoHeight)
    }
}

/// Business meaning of a native playback termination. libmpv's EOF signals
/// describe transport state only; they do not by themselves prove that an
/// episode played naturally to completion.
public enum PlaybackEndOrigin: Equatable, Sendable {
    case natural
    case userSeekBoundary
    case premature(String)

    public var permitsAutomaticAdvance: Bool {
        self == .natural || self == .userSeekBoundary
    }
}

public enum PlayerMilestone: Equatable, Sendable {
    case timelineAdvanced, audioOnly, hiddenVideoFrame, firstVisibleVideoFrame
    case firstFrameAfterSeek(milliseconds: Int)
}

public enum PlayerEvent: Equatable, Sendable {
    case snapshot(PlayerSnapshot, requestID: UUID?)
    case fileLoaded(requestID: UUID?)
    /// Emitted only when libmpv crosses a native unload boundary for the
    /// identified media instance (replace, stop, failure, or shutdown).
    case mediaReleased(requestID: UUID?)
    case playbackStarted(requestID: UUID?)
    case milestone(PlayerMilestone, requestID: UUID)
    case ended(requestID: UUID?, origin: PlaybackEndOrigin)
    case error(String, requestID: UUID?)
}

/// Content fitting is independent from an intentional aspect-ratio correction.
public enum PlayerContentMode: String, CaseIterable, Sendable {
    case fit, fill
}

public struct PlayerViewport: Equatable, Sendable {
    public var contentMode: PlayerContentMode
    public var aspectRatio: String?
    public init(contentMode: PlayerContentMode = .fit, aspectRatio: String? = nil) {
        self.contentMode = contentMode
        let ratio = aspectRatio?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.aspectRatio = ratio?.isEmpty == false ? ratio : nil
    }
    public var panscan: Double { contentMode == .fill ? 1 : 0 }
}

public protocol PlayerClient: AnyObject {
    var events: AsyncStream<PlayerEvent> { get }

    func load(
        _ media: ResolvedMedia,
        startPosition: TimeInterval?,
        requestID: UUID
    ) async throws
    func play() async throws
    func pause() async throws
    func stop() async
    func seek(to position: TimeInterval) async throws
    func seek(to position: TimeInterval, transactionID: UUID, playbackRequestID: UUID?) async throws
    func setVolume(_ volume: Double) async throws
    func setMuted(_ muted: Bool) async throws
    func setSpeed(_ speed: Double) async throws
    func selectTrack(id: Int, type: MediaTrackType) async throws
    func addSubtitle(url: URL) async throws
    func setSubtitleDelay(_ delay: TimeInterval) async throws
    func setSubtitleScale(_ scale: Double) async throws
    func setSubtitlePosition(_ position: Double) async throws
    func setSubtitleBorderSize(_ size: Double) async throws
    func setSubtitleEncoding(_ encoding: SubtitleTextEncoding) async throws
    func setSubtitleFontStyle(_ style: SubtitleFontStyle) async throws
    func subtitleDiagnostics() async throws -> String
    func setAudioDelay(_ delay: TimeInterval) async throws
    func setAspectRatio(_ ratio: String?) async throws
    func setViewport(_ viewport: PlayerViewport) async throws
    func setHardwareDecoding(enabled: Bool) async throws
    func screenshot(to url: URL) async throws
    func setMediaInfoVisible(_ visible: Bool)
    func shutdown() async
}

public extension PlayerClient {
    func setViewport(_ viewport: PlayerViewport) async throws {
        guard viewport.contentMode == .fit else { throw AppError.unsupported("当前播放器不支持裁剪填满") }
        try await setAspectRatio(viewport.aspectRatio)
    }
    func setSubtitleEncoding(_ encoding: SubtitleTextEncoding) async throws { throw AppError.unsupported("当前播放器不支持字幕编码切换") }
    func setSubtitleFontStyle(_ style: SubtitleFontStyle) async throws { throw AppError.unsupported("当前播放器不支持字幕字体切换") }
    func subtitleDiagnostics() async throws -> String { throw AppError.unsupported("当前播放器不支持字幕诊断") }
    func seek(to position: TimeInterval, transactionID: UUID, playbackRequestID: UUID? = nil) async throws {
        try await seek(to: position)
    }
    func setMediaInfoVisible(_ visible: Bool) {}
}

public final class UnavailablePlayerClient: PlayerClient {
    public let events: AsyncStream<PlayerEvent>
    private let continuation: AsyncStream<PlayerEvent>.Continuation

    public init(reason: String = "libmpv 尚未构建或载入") {
        var captured: AsyncStream<PlayerEvent>.Continuation!
        events = AsyncStream { captured = $0 }
        continuation = captured
        self.reason = reason
    }

    private let reason: String

    public func load(
        _ media: ResolvedMedia,
        startPosition: TimeInterval?,
        requestID: UUID
    ) async throws {
        continuation.yield(.error(reason, requestID: requestID))
        throw AppError.unsupported(reason)
    }
    public func play() async throws { throw AppError.unsupported("libmpv 尚未可用") }
    public func pause() async throws { throw AppError.unsupported("libmpv 尚未可用") }
    public func stop() async {}
    public func seek(to position: TimeInterval) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func setVolume(_ volume: Double) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func setMuted(_ muted: Bool) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func setSpeed(_ speed: Double) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func selectTrack(id: Int, type: MediaTrackType) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func addSubtitle(url: URL) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func setSubtitleDelay(_ delay: TimeInterval) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func setSubtitleScale(_ scale: Double) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func setSubtitlePosition(_ position: Double) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func setSubtitleBorderSize(_ size: Double) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func setAudioDelay(_ delay: TimeInterval) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func setAspectRatio(_ ratio: String?) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func setHardwareDecoding(enabled: Bool) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func screenshot(to url: URL) async throws {
        throw AppError.unsupported("libmpv 尚未可用")
    }
    public func shutdown() async {
        continuation.finish()
    }
}
