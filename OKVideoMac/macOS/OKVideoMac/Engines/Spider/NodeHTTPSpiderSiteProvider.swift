import CryptoKit
import Foundation
import OKVideoCore

private func nodeNonEmpty(_ value: String?) -> String? {
    guard let value else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

/// Host-side interpretation of how cards emitted by a CatPaw video module
/// should be opened. Discovery modules (for example an index/catalogue
/// module) emit search seeds rather than provider-owned detail records.
enum NodeSiteNavigationMode: String, Equatable, Sendable {
    case detail
    case discovery

    static func resolve(for site: SiteConfiguration?) -> Self {
        guard let site,
              site.extra["okNodeRuntime"] == .bool(true) else {
            return .detail
        }
        if let declared = site.extra["okNodeNavigationMode"]?.stringValue,
           let mode = Self(rawValue: declared.lowercased()) {
            return mode
        }
        // Compatibility with bundles/configurations published before the
        // explicit navigation capability existed.
        return site.indexs == 1 ? .discovery : .detail
    }
}

struct NodeTransferPlaybackContext: Equatable, Sendable {
    let requestID: UUID
    let requestGeneration: UInt64

    var authorizationChallengeID: UUID { requestID }
}

struct NodeCloudMediaFailure: Decodable, Equatable, Sendable {
    let provider: String
    let status: Int
    let phase: String
    let contentType: String
    let reason: String

    var isValid: Bool {
        provider == "quark" && (0...599).contains(status)
            && ["media", "probe"].contains(phase)
            && ["upstreamDenied", "nonMediaResponse"].contains(reason)
    }

    var message: String {
        if status == 429 {
            return L10n.string("player.quark.rate-limited", fallback: "Quark is limiting requests. Wait a moment before trying again.")
        }
        if status >= 500 {
            return L10n.string("player.quark.server-unavailable", fallback: "The Quark media server is temporarily unavailable (HTTP %lld). Try again later.", status)
        }
        if status == 404 || status == 410 {
            return L10n.string("player.quark.resource-unavailable", fallback: "The Quark video resource is unavailable (HTTP %lld). Check whether the share or file still exists.", status)
        }
        return L10n.string("player.quark.media-rejected", fallback: "Quark rejected a video request (HTTP %lld). This does not by itself mean your account authorization has expired. Retry or check authorization.", status)
    }

    var allowsAutomaticRecovery: Bool { ![404, 410, 429].contains(status) && status < 500 }
}

private enum NodeTransferPlaybackTaskContext {
    @TaskLocal static var current: NodeTransferPlaybackContext?
}

struct NodeRuntimeUnavailableSiteProvider: SiteProvider {
    let site: SiteConfiguration
    let capability: SiteCapability = .javaScriptSpider
    let reason: String

    func home() async throws -> SiteHome { throw error }
    func category(
        id: String,
        page: Int,
        filters: [String: String]
    ) async throws -> VideoPage { throw error }
    func detail(id: String) async throws -> VideoDetail { throw error }
    func search(keyword: String, page: Int, quick: Bool) async throws -> VideoPage {
        throw error
    }
    func player(flag: String, episodeURL: String) async throws -> SitePlaybackResult {
        throw error
    }

    func action(_ action: String) async throws -> JSONValue { throw error }

    private var error: NodeBundleRuntimeError {
        .endpointUnavailable(reason)
    }
}

struct NodeWebAuthorizationRequired: Error, LocalizedError, Equatable {
    let challengeID: UUID
    /// Host-side invocation that owns this challenge. Explicit completion
    /// signals are accepted only from this request-scoped mailbox.
    let requestID: String?
    let websiteURL: URL
    let title: String
    let message: String
    let provider: String?
    let profileRevision: String?
    let transport: String
    let preferredProviderID: String?
    let completionMode: NodeAuthorizationCompletionMode
    let challenge: CatPawAuthorizationChallenge?
    let providerWebRequest: NodeProviderWebRequest?
    let webProfileKey: String?

    var errorDescription: String? { message }

    init(
        challengeID: UUID,
        requestID: String? = nil,
        websiteURL: URL,
        title: String,
        message: String,
        provider: String?,
        profileRevision: String?,
        transport: String,
        preferredProviderID: String? = nil,
        completionMode: NodeAuthorizationCompletionMode = .profileRevision,
        challenge: CatPawAuthorizationChallenge? = nil,
        providerWebRequest: NodeProviderWebRequest? = nil,
        webProfileKey: String? = nil
    ) {
        self.challengeID = challengeID
        self.requestID = requestID
        self.websiteURL = websiteURL
        self.title = title
        self.message = message
        self.provider = provider
        self.profileRevision = profileRevision
        self.transport = transport
        self.preferredProviderID = preferredProviderID
        self.completionMode = completionMode
        self.challenge = challenge
        self.providerWebRequest = providerWebRequest
        self.webProfileKey = webProfileKey
    }
}

struct NodeAuthorizationCompletionSignal: Equatable, Sendable {
    let challengeID: UUID
    let requestID: String?
    let provider: String?
    let profileRevision: String?

    init(
        challengeID: UUID,
        requestID: String? = nil,
        provider: String?,
        profileRevision: String?
    ) {
        self.challengeID = challengeID
        self.requestID = requestID
        self.provider = provider
        self.profileRevision = profileRevision
    }
}

actor NodeAuthorizationSignalCenter {
    static let shared = NodeAuthorizationSignalCenter()

    private struct SignalKey: Hashable {
        let challengeID: UUID
        let requestID: String?
    }

    private var completed: [SignalKey: NodeAuthorizationCompletionSignal] = [:]
    private var continuations:
        [SignalKey: [UUID: AsyncStream<NodeAuthorizationCompletionSignal>.Continuation]] = [:]
    private var monitors: [SignalKey: Task<Void, Never>] = [:]

    func register(
        challengeID: UUID,
        requestID: String?,
        monitor: Task<Void, Never>
    ) {
        let key = SignalKey(
            challengeID: challengeID,
            requestID: Self.normalized(requestID)
        )
        guard completed[key] == nil else {
            monitor.cancel()
            return
        }
        monitors[key]?.cancel()
        monitors[key] = monitor
    }

    func signals(
        for challengeID: UUID,
        requestID: String?
    ) -> AsyncStream<NodeAuthorizationCompletionSignal> {
        let key = SignalKey(
            challengeID: challengeID,
            requestID: Self.normalized(requestID)
        )
        let continuationID = UUID()
        return AsyncStream { continuation in
            if let signal = completed[key] {
                continuation.yield(signal)
                continuation.finish()
            } else {
                continuations[key, default: [:]][continuationID] = continuation
            }
            continuation.onTermination = { _ in
                Task {
                    await NodeAuthorizationSignalCenter.shared.removeContinuation(
                        key: key,
                        continuationID: continuationID
                    )
                }
            }
        }
    }

    func publish(_ signal: NodeAuthorizationCompletionSignal) {
        let key = SignalKey(
            challengeID: signal.challengeID,
            requestID: Self.normalized(signal.requestID)
        )
        guard completed[key] == nil else { return }
        completed[key] = signal
        monitors[key] = nil
        let listeners = continuations.removeValue(forKey: key) ?? [:]
        for continuation in listeners.values {
            continuation.yield(signal)
            continuation.finish()
        }
    }

    func cancel(_ challengeID: UUID) {
        let monitorKeys = monitors.keys.filter { $0.challengeID == challengeID }
        for key in monitorKeys {
            monitors.removeValue(forKey: key)?.cancel()
        }
        completed = completed.filter { $0.key.challengeID != challengeID }
        let continuationKeys = continuations.keys.filter {
            $0.challengeID == challengeID
        }
        for key in continuationKeys {
            let listeners = continuations.removeValue(forKey: key) ?? [:]
            for continuation in listeners.values {
                continuation.finish()
            }
        }
    }

    private func removeContinuation(
        key: SignalKey,
        continuationID: UUID
    ) {
        continuations[key]?[continuationID] = nil
        if continuations[key]?.isEmpty == true {
            continuations[key] = nil
        }
    }

    private static func normalized(_ value: String?) -> String? {
        nodeNonEmpty(value)
    }
}

@MainActor
private enum NodeHostSniffBridge {
    private static var activeSniffer: WKWebSniffer?

    static func sniff(_ request: WebSniffRequest) async throws -> SniffedMedia {
        activeSniffer?.cancel()
        let sniffer = WKWebSniffer()
        activeSniffer = sniffer
        defer {
            if activeSniffer === sniffer {
                activeSniffer = nil
            }
        }
        return try await sniffer.sniff(request)
    }

    static func cancel() {
        activeSniffer?.cancel()
        activeSniffer = nil
    }
}

protocol QuarkPasscodeStoring {
    func passcode(for account: String) -> String?

    @discardableResult
    func store(_ passcode: String, for account: String) -> Bool
}

struct QuarkPasscodeDisabledStore: QuarkPasscodeStoring {
    func passcode(for _: String) -> String? { nil }
    func store(_: String, for _: String) -> Bool { false }
}

enum NodePlaybackReplayReference {
    static let protectedPrefix = "nhr2"
    static let directPrefix = "ndr2"
    private static let legacyProtectedPrefix = "nhr1"

    static func isLocator(_ value: String) -> Bool {
        isCurrentLocator(value)
            || value.hasPrefix("\(legacyProtectedPrefix).")
    }

    static func isCurrentLocator(_ value: String) -> Bool {
        value.hasPrefix("\(protectedPrefix).")
            || value.hasPrefix("\(directPrefix).")
    }

    /// Keeps ordinary provider IDs verbatim, while replacing a URL, JSON,
    /// encoded object or credential-shaped value with a non-reversible row
    /// identity. History can use that identity for display/deduplication and
    /// reopen the current provider detail (or search by title) on replay; the
    /// original value is never copied into host persistence.
    static func persistedOpaqueIdentity(
        _ rawValue: String,
        namespace: String
    ) -> String {
        guard opaqueValueRequiresProtection(rawValue) else { return rawValue }
        let digest = SHA256.hash(
            data: Data("\(namespace)\u{0}\(rawValue)".utf8)
        ).map { String(format: "%02x", $0) }.joined()
        return "cph2.\(digest)"
    }

    static func isPersistedOpaqueIdentity(_ value: String) -> Bool {
        guard value.hasPrefix("cph2.") else { return false }
        let digest = value.dropFirst("cph2.".count)
        return digest.count == 64 && digest.allSatisfy { $0.isHexDigit }
    }

    private static func opaqueValueRequiresProtection(_ rawValue: String) -> Bool {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if URLComponents(string: value)?.scheme != nil
            || value.first == "{" || value.first == "["
            || value.contains("?") || value.contains("&")
            || value.contains("=") {
            return true
        }
        let lowercased = value.lowercased()
        let sensitiveFragments = [
            "access_token", "accesstoken", "authorization", "bearer",
            "cookie", "credential", "password", "passcode", "secret",
            "session", "signature", "signed", "stoken", "ticket", "token"
        ]
        if sensitiveFragments.contains(where: lowercased.contains) {
            return true
        }
        var base64 = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        if let data = Data(base64Encoded: base64),
           let decoded = String(data: data, encoding: .utf8) {
            let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.first == "{" || trimmed.first == "[" {
                return true
            }
        }
        return false
    }

}

/// Provider-published stable locators may still be credentials (for example a
/// refresh token or JWT). Legacy histories may contain only this bound digest;
/// without the original value they are intentionally re-resolved through the
/// current provider detail/search path instead of being replayed directly.
enum NodeProviderLocatorReference {
    static let prefix = "npr1"

    static func isLocator(_ value: String) -> Bool {
        guard value.hasPrefix("\(prefix).") else { return false }
        let digest = value.dropFirst(prefix.count + 1)
        return digest.count == 64 && digest.allSatisfy { $0.isHexDigit }
    }
}

/// The Node bundle embeds Quark's short-lived share authorization inside the
/// opaque episode URL. Keep the codec in the host app so an expired `stoken`
/// can be refreshed without modifying a downloaded third-party bundle.
enum QuarkEpisodeReference {
    struct Identity: Equatable {
        let providerID: String
        let shareID: String
        let fileID: String
    }

    static let shareTokenURL = URL(
        string: "https://drive.quark.cn/1/clouddrive/share/sharepage/token?pr=ucpro&fr=pc"
    )!

    /// URL-free and JSON-free so the durable locator passes the shared
    /// persistence boundary. Each identity component is UTF-8 hex encoded;
    /// the prefix carries the schema version without exposing credentials.
    static let durableReferencePrefix = "qhr1"

    static func identity(from rawValue: String) -> Identity? {
        guard let payload = payload(from: rawValue),
              payload.providerID.caseInsensitiveCompare("quark") == .orderedSame,
              !payload.shareID.isEmpty,
              !payload.fileID.isEmpty else {
            return nil
        }
        return Identity(
            providerID: payload.providerID.lowercased(),
            shareID: payload.shareID,
            fileID: payload.fileID
        )
    }

    static func requiresShareTokenRefresh(_ rawValue: String) -> Bool {
        guard let payload = payload(from: rawValue),
              payload.providerID.caseInsensitiveCompare("quark") == .orderedSame else {
            return false
        }
        return payload.stoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func replacingStoken(
        in rawValue: String,
        with stoken: String
    ) throws -> String {
        guard let identity = identity(from: rawValue) else {
            throw AppError.playback(L10n.string("provider.quark.token.invalid", fallback: "The Quark episode token is invalid, so share authorization cannot be refreshed."))
        }
        let normalizedStoken = stoken.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !normalizedStoken.isEmpty else {
            throw AppError.playback(L10n.string("provider.quark.token.encode.failed", fallback: "Unable to encode the Quark share token."))
        }

        // Rebuild the smallest token understood by Node /play. Never copy
        // arbitrary fields from a historical/runtime playToken into a new
        // capability.
        let token: [String: Any] = [
            "fid": identity.fileID,
            "shareId": identity.shareID,
            "stoken": normalizedStoken
        ]
        let tokenData = try JSONSerialization.data(
            withJSONObject: token,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        guard let tokenString = String(data: tokenData, encoding: .utf8) else {
            throw AppError.playback(L10n.string("provider.quark.token.encode.failed", fallback: "Unable to encode the Quark share token."))
        }
        let outer: [String: Any] = [
            "fileId": identity.fileID,
            "playToken": tokenString,
            "providerId": identity.providerID,
            "shareId": identity.shareID
        ]
        let data = try JSONSerialization.data(
            withJSONObject: outer,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        return data.base64EncodedString()
    }

    /// History keeps only the versioned provider/share/file identity. Share
    /// passcodes and all runtime capability fields remain Spider-owned and are
    /// never copied into host persistence.
    static func durableHistoryReference(
        _ rawValue: String,
        passcodeStore _: QuarkPasscodeStoring = QuarkPasscodeDisabledStore()
    ) -> String {
        guard let identity = identity(from: rawValue) else { return rawValue }
        return durableReference(for: identity)
    }

    static func passcode(from rawValue: String) -> String {
        embeddedPasscode(from: rawValue) ?? ""
    }

    static func durableHistoryReference(
        _ description: ProviderPlaybackStableDescription
    ) -> String? {
        guard description.provider.caseInsensitiveCompare("quark") == .orderedSame,
              !description.shareID.isEmpty,
              !description.fileID.isEmpty else {
            return nil
        }
        return durableReference(
            for: Identity(
                providerID: "quark",
                shareID: description.shareID,
                fileID: description.fileID
            )
        )
    }

    static func credentialAccount(for identity: Identity) -> String {
        let identityData = Data(
            [
                durableReferencePrefix,
                identity.providerID.lowercased(),
                identity.shareID,
                identity.fileID
            ]
                .joined(separator: "\u{0}")
                .utf8
        )
        return SHA256.hash(data: identityData)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func embeddedPasscode(from rawValue: String) -> String? {
        guard let outerData = Data(
            base64Encoded: rawValue,
            options: .ignoreUnknownCharacters
        ),
        let outer = try? JSONSerialization.jsonObject(with: outerData)
            as? [String: Any] else {
            return nil
        }
        if let value = firstPresentString(
            in: outer,
            keys: ["passcode", "passCode", "password", "pwd"]
        ) {
            return value
        }
        guard let playToken = outer["playToken"] as? String,
              let token = try? JSONSerialization.jsonObject(
                with: Data(playToken.utf8)
              ) as? [String: Any] else {
            return nil
        }
        return firstPresentString(
            in: token,
            keys: ["passcode", "passCode", "password", "pwd"]
        )
    }

    private struct Payload {
        let providerID: String
        let shareID: String
        let fileID: String
        let stoken: String
    }

    private static func payload(from rawValue: String) -> Payload? {
        if let durablePayload = durablePayload(from: rawValue) {
            return durablePayload
        }
        guard let data = Data(
            base64Encoded: rawValue,
            options: .ignoreUnknownCharacters
        ),
        let outer = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any],
        let providerID = outer["providerId"] as? String,
        let playToken = outer["playToken"] as? String,
        let token = try? JSONSerialization.jsonObject(
            with: Data(playToken.utf8)
        ) as? [String: Any] else {
            return nil
        }
        let shareID = (outer["shareId"] as? String)
            ?? (token["shareId"] as? String)
            ?? ""
        let fileID = (outer["fileId"] as? String)
            ?? (token["fid"] as? String)
            ?? ""
        return Payload(
            providerID: providerID,
            shareID: shareID,
            fileID: fileID,
            stoken: token["stoken"] as? String ?? ""
        )
    }

    private static func durableReference(for identity: Identity) -> String {
        [
            durableReferencePrefix,
            hexEncoded(identity.providerID.lowercased()),
            hexEncoded(identity.shareID),
            hexEncoded(identity.fileID)
        ].joined(separator: ".")
    }

    private static func durablePayload(from rawValue: String) -> Payload? {
        let components = rawValue.split(
            separator: ".",
            omittingEmptySubsequences: false
        )
        guard components.count == 4,
              components[0] == Substring(durableReferencePrefix),
              let providerID = hexDecoded(components[1]),
              let shareID = hexDecoded(components[2]),
              let fileID = hexDecoded(components[3]),
              !providerID.isEmpty,
              !shareID.isEmpty,
              !fileID.isEmpty else {
            return nil
        }
        return Payload(
            providerID: providerID,
            shareID: shareID,
            fileID: fileID,
            stoken: ""
        )
    }

    private static func hexEncoded(_ value: String) -> String {
        Data(value.utf8)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func hexDecoded(_ value: Substring) -> String? {
        guard !value.isEmpty, value.count.isMultiple(of: 2) else {
            return nil
        }
        var bytes = Data()
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.index(index, offsetBy: 2)
            guard let byte = UInt8(value[index..<next], radix: 16) else {
                return nil
            }
            bytes.append(byte)
            index = next
        }
        return String(data: bytes, encoding: .utf8)
    }

    private static func firstPresentString(
        in object: [String: Any],
        keys: [String]
    ) -> String? {
        for key in keys {
            if let value = object[key] as? String {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }
}

final class NodeHTTPSpiderSiteProvider: SiteProvider, AggregateSearchProviding {
    private typealias HostMessage = CatPawHostMessage

    private struct InvocationResult {
        let value: JSONValue
        let isEmpty: Bool
        let baseURL: URL
        let invocationID: String
        let hostMessage: HostMessage?
    }

    private enum PlaybackInvocationEvent: @unchecked Sendable {
        case response(HTTPResponse)
        case authorization(NodeWebAuthorizationRequired)
    }

    let site: SiteConfiguration
    let capability: SiteCapability = .javaScriptSpider

    private let baseURL: URL
    private let httpClient: HTTPClient
    private let aggregateSearchHTTPClient: HTTPClient
    private let searchMemory: CatPawSearchMemory?
    private var searchOwner: String {
        [configurationIdentity ?? "", configurationSemanticRevision ?? "", baseURL.absoluteString, site.key, site.api]
            .map { "\($0.utf8.count):\($0)" }.joined()
    }
    var aggregateSearchPriority: TimeInterval { searchMemory?.priority(owner: searchOwner) ?? 2 }
    /// The local HTTP port changes when Node restarts; the semantic revision
    /// identifies the actual source bundle without tying learning to that port.
    var searchPerformanceIdentity: String {
        [configurationIdentity ?? "", configurationSemanticRevision ?? baseURL.absoluteString, site.key]
            .map { "\($0.utf8.count):\($0)" }.joined()
    }
    private let diagnosticReporter: (@Sendable (NodeDiagnosticEvent) -> Void)?
    private let ensureRuntimeReady: (@Sendable () async throws -> URL)?
    private let configurationIdentity: String?
    private let configurationSemanticRevision: String?
    private let vipFlags: [String]
    private final class VideoSupportState {
        private let lock = NSLock()
        private var endpoint: URL?
        private var supported: Bool?
        func value(for endpoint: URL) -> Bool? {
            lock.lock(); defer { lock.unlock() }
            return self.endpoint == endpoint ? supported : nil
        }
        func set(_ value: Bool, for endpoint: URL) {
            lock.lock(); defer { lock.unlock() }
            self.endpoint = endpoint; supported = value
        }
    }
    private let videoSupport = VideoSupportState()
    private let capturedPlaybackReferenceLock = NSLock()
    private var capturedPlaybackReferences: [String: PlaybackResourceReference] = [:]
    private let pushedDanmakuLock = NSLock()
    private var danmakuMonitor: Task<Void, Never>?
    private var pushedDanmakuByPlaybackRequest: [UUID: JSONValue] = [:]
    private let routeClient: CatPawRouteClient
    private let hostMessageBridge: CatPawHostMessageBridge
    private let authorizationCoordinator: CatPawAuthorizationCoordinator

    var configurationWebsiteURL: URL {
        baseURL.appendingPathComponent("website")
    }

    /// Read bounded, credential-free evidence only after media loading fails.
    /// A failed preparation probe must never independently block playback.
    func consumeLatePlaybackFailure(
        transferContext: NodeTransferPlaybackContext
    ) async -> NodeCloudMediaFailure? {
        guard let endpoint = try? await runtimeBaseURL() else { return nil }
        struct Envelope: Decodable { let failure: NodeCloudMediaFailure? }
        guard let response = try? await httpClient.send(HTTPRequest(
            url: endpoint.appendingPathComponent("__okvideo/quark/media-failure"),
            headers: [
                "X-OKVideo-Transfer-Request-ID": transferContext.requestID.uuidString.lowercased(),
                "X-OKVideo-Transfer-Generation": String(transferContext.requestGeneration)
            ],
            timeout: 2,
            maximumResponseBytes: 4096,
            retryPolicy: .none
        )), response.statusCode == 200,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: response.body),
              let failure = envelope.failure, failure.isValid else { return nil }
        return failure
    }

    /// Consumes a credential failure emitted while libmpv was reading a
    /// CatPaw-owned proxy URL. Contract-B keeps the event short-lived and
    /// source-scoped when the proxy path carries a module identity. Root
    /// `/proxy/...` routes are runtime-scoped and can only be consumed by the
    /// active playback's bounded post-failure poll.
    func consumeLatePlaybackAuthorization(
        flag: String,
        notBefore: Date,
        waitMilliseconds: Int = 750,
        transferContext: NodeTransferPlaybackContext? = nil
    ) async -> NodeWebAuthorizationRequired? {
        guard let modulePath = Self.runtimeModulePath(from: site.api),
              let readyBaseURL = try? await runtimeBaseURL() else {
            return nil
        }
        let deadline = Date().addingTimeInterval(
            TimeInterval(min(max(waitMilliseconds, 0), 2_000)) / 1_000
        )
        repeat {
            let remaining = max(0, Int(deadline.timeIntervalSinceNow * 1_000))
            let hostMessage: HostMessage?
            do {
                hostMessage = try await hostMessageBridge.pollRuntimeEvent(
                    modulePath: modulePath,
                    notBefore: notBefore,
                    baseURL: readyBaseURL,
                    waitMilliseconds: remaining,
                    playbackContext: transferContext
                )
            } catch {
                return nil
            }
            guard let hostMessage else { return nil }
            guard let options = hostMessage.opt.objectValue else {
                continue
            }
            if let declaredModulePath = options["runtimeModulePath"]?.stringValue,
               declaredModulePath != modulePath {
                continue
            }
            if let transferContext {
                guard let authorization = playbackAuthorizationRequired(
                    hostMessage: hostMessage,
                    flag: flag,
                    phase: .proxy,
                    baseURL: readyBaseURL,
                    transferContext: transferContext
                ) else {
                    continue
                }
                return authorization
            }
            let message: String
            switch hostMessage.action {
            case "proxyAuthorizationRequired":
                guard let eventMessage = Self.toastMessage(from: options),
                      Self.isStructuredProxyAuthorizationEvent(
                          options: options,
                          message: eventMessage
                      ) else {
                    continue
                }
                message = Self.proxyAuthorizationMessage(
                    eventMessage,
                    provider: options["provider"]?.stringValue
                )
            case "toast":
                guard let toastMessage = Self.toastMessage(from: options),
                      Self.isPlaybackAuthorizationMessage(
                          toastMessage,
                          flag: flag
                      ) else {
                    continue
                }
                message = toastMessage
            default:
                continue
            }
            return webAuthorizationRequired(
                message: LogRedactor.text(message),
                baseURL: readyBaseURL
            )
        } while deadline.timeIntervalSinceNow > 0
        return nil
    }

    static func canHandle(site: SiteConfiguration, baseURL: URL?) -> Bool {
        guard (site.type == 3 || site.type == 4),
              (site.extra["okNodeRuntime"] == .bool(true) || site.api.hasPrefix("node:")),
              (site.extra["okNodeModuleKind"]?.stringValue ?? "video") == "video",
              site.extra["okNodeUnsupportedModule"] != .bool(true),
              !site.api.isEmpty,
              let baseURL,
              baseURL.scheme?.lowercased() == "http",
              ["127.0.0.1", "localhost", "::1", "[::1]"].contains(
                baseURL.host?.lowercased() ?? ""
              ) else {
            return false
        }
        return (try? FongMiNodeRoute.url(api: site.api, baseURL: baseURL)) != nil
    }

    init(
        site: SiteConfiguration,
        baseURL: URL,
        httpClient: HTTPClient,
        aggregateSearchHTTPClient: HTTPClient? = nil,
        searchMemory: CatPawSearchMemory? = nil,
        diagnosticReporter: (@Sendable (NodeDiagnosticEvent) -> Void)? = nil,
        ensureRuntimeReady: (@Sendable () async throws -> URL)? = nil,
        quarkPasscodeStore: QuarkPasscodeStoring = QuarkPasscodeDisabledStore(),
        configurationIdentity: String? = nil,
        configurationSemanticRevision: String? = nil,
        vipFlags: [String] = []
    ) throws {
        guard Self.canHandle(site: site, baseURL: baseURL) else {
            throw AppError.spider(L10n.string("provider.node.configuration.invalid", fallback: "The Node provider configuration is invalid."))
        }
        self.site = site
        self.vipFlags = vipFlags
        self.baseURL = baseURL
        self.httpClient = httpClient
        self.aggregateSearchHTTPClient = aggregateSearchHTTPClient ?? httpClient
        self.searchMemory = searchMemory
        self.diagnosticReporter = diagnosticReporter
        self.ensureRuntimeReady = ensureRuntimeReady
        routeClient = CatPawRouteClient(
            site: site,
            baseURL: baseURL,
            httpClient: httpClient,
            ensureRuntimeReady: ensureRuntimeReady
        )
        hostMessageBridge = CatPawHostMessageBridge(httpClient: httpClient)
        authorizationCoordinator = CatPawAuthorizationCoordinator(
            site: site,
            hostMessageBridge: hostMessageBridge
        )
        _ = quarkPasscodeStore
        let normalizedConfigurationIdentity = configurationIdentity?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self.configurationIdentity = normalizedConfigurationIdentity?.isEmpty == false
            ? normalizedConfigurationIdentity
            : nil
        let normalizedSemanticRevision = configurationSemanticRevision?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self.configurationSemanticRevision = normalizedSemanticRevision?.isEmpty
            == false
            ? normalizedSemanticRevision
            : nil
    }

    func home() async throws -> SiteHome {
        let home = try await invoke(
            method: "home",
            body: ["filter": .bool(true)],
            maximumAttempts: 2
        )
        var homeVideo = try await optionalInvocation(method: "homeVod", body: [:])
        if homeVideo == nil || homeVideo?.isEmpty == true {
            homeVideo = try await optionalInvocation(method: "homeVideo", body: [:])
        }
        var result = try SpiderResponseMapper.home(
            home.value,
            homeVideoValue: homeVideo?.value,
            site: site,
            baseURL: home.baseURL
        )
        for index in result.categories.indices
        where result.categories[index].resolvedContentKind == .media {
            if await ownedLegacyConfigurationWebsite(
                result.categories[index].id,
                runtimeBaseURL: home.baseURL
            ) != nil {
                result.categories[index].contentKind = .action
            }
        }
        result.recommendations = Self.normalizingRuntimePosterURLs(
            result.recommendations,
            baseURL: home.baseURL
        )
        guard !site.categories.isEmpty else { return result }
        let allowed = Set(site.categories)
        return SiteHome(
            categories: result.categories.filter { allowed.contains($0.name) },
            recommendations: result.recommendations,
            actionItems: result.actionItems
        )
    }

    func category(
        id: String,
        page: Int,
        filters: [String: String]
    ) async throws -> VideoPage {
        let readyBaseURL = try await runtimeBaseURL()
        let isLegacyConfiguration = await ownedLegacyConfigurationWebsite(
            id,
            runtimeBaseURL: readyBaseURL
        ) != nil
        return try await category(
            id: id,
            page: page,
            filters: filters,
            awaitsHostAction: isLegacyConfiguration,
            mapsEntirePageAsActions: isLegacyConfiguration
        )
    }

    func actionCategory(
        id: String,
        page: Int,
        filters: [String: String]
    ) async throws -> VideoPage {
        try await category(
            id: id,
            page: page,
            filters: filters,
            awaitsHostAction: true,
            mapsEntirePageAsActions: true
        )
    }

    private func category(
        id: String,
        page: Int,
        filters: [String: String],
        awaitsHostAction: Bool,
        mapsEntirePageAsActions: Bool
    ) async throws -> VideoPage {
        let values = filters.mapValues(JSONValue.string)
        let invocation = try await invoke(
            method: "category",
            body: [
                "id": .string(id),
                "tid": .string(id),
                "page": .string(String(page)),
                "pg": .string(String(page)),
                "filter": .bool(true),
                "extend": .object(values),
                "filters": .object(values)
            ],
            maximumAttempts: 2,
            hostMessageWaitMilliseconds: awaitsHostAction ? 1_000 : 0
        )
        if let hostMessage = invocation.hostMessage {
            if hostMessage.action == "openInternalWebview" {
                throw try await webAuthorizationRequired(
                    hostMessage: hostMessage,
                    invocationID: invocation.invocationID,
                    baseURL: invocation.baseURL
                )
            }
        }
        if mapsEntirePageAsActions {
            let page = try SpiderResponseMapper.actionPage(
                invocation.value,
                site: site,
                baseURL: invocation.baseURL,
                page: page
            )
            return Self.normalizingRuntimePosterURLs(
                page,
                baseURL: invocation.baseURL
            )
        }
        // A regular FongMi category may mix media, folder and explicit action
        // cards. Preserve that protocol metadata so the host can dispatch an
        // action before considering folder/detail navigation.
        let mappedPage = try SpiderResponseMapper.javaDexCategoryPage(
            invocation.value,
            site: site,
            baseURL: invocation.baseURL,
            page: page
        )
        return Self.normalizingRuntimePosterURLs(
            mappedPage,
            baseURL: invocation.baseURL
        )
    }

    func detail(id: String) async throws -> VideoDetail {
        switch try await select(id: id) {
        case .detail(let detail): return detail
        case .action:
            throw AppError.spider(L10n.string("provider.card.settings-only", fallback: "This card performs a settings action and has no video details."))
        case .search:
            throw AppError.spider(L10n.string("provider.card.discovery-only", fallback: "This card provides discovery information only and has no video details."))
        }
    }

    func select(id: String) async throws -> SiteSelectionResult {
        try await select(id: id, fallbackSummary: nil)
    }

    func select(summary: VideoSummary) async throws -> SiteSelectionResult {
        try await select(
            id: summary.videoID,
            fallbackSummary: summary,
            awaitsHostAction: summary.resolvedContentKind == .action
        )
    }

    func select(action item: SiteActionItem) async throws -> SiteSelectionResult {
        switch item.resolvedRoute {
        case .actionCategory:
            throw AppError.spider(L10n.string("provider.category.actions-required", fallback: "A configuration category must load its actions first and cannot be opened as video details."))
        case .command(let action):
            return .action(try await self.action(action))
        case .providerSelection(let itemID):
            return try await select(
                id: itemID,
                fallbackSummary: item.selectionSummary,
                awaitsHostAction: true
            )
        }
    }

    private func select(
        id: String,
        fallbackSummary: VideoSummary?,
        awaitsHostAction: Bool = false
    ) async throws -> SiteSelectionResult {
        let invocation = try await invoke(
            method: "detail",
            body: [
                "id": .string(id),
                "ids": .array([.string(id)])
            ],
            maximumAttempts: 2,
            hostMessageWaitMilliseconds: awaitsHostAction ? 1_000 : 0
        )
        if let hostMessage = invocation.hostMessage {
            if hostMessage.action == "openInternalWebview" {
                throw try await webAuthorizationRequired(
                    hostMessage: hostMessage,
                    invocationID: invocation.invocationID,
                    baseURL: invocation.baseURL
                )
            }
        }
        do {
            let selection = try SpiderResponseMapper.selection(
                invocation.value,
                site: site,
                baseURL: invocation.baseURL,
                fallbackSummary: fallbackSummary,
                allowsPlaceholderAction:
                    fallbackSummary?.resolvedContentKind == .action
            )
            if !awaitsHostAction,
               Self.shouldAwaitLateConfigurationMessage(after: selection),
               let hostMessage = try await awaitRelevantHostMessageWithPerformanceTrace(
                initial: nil,
                invocationID: invocation.invocationID,
                baseURL: invocation.baseURL,
                waitMilliseconds: 1_250
               ), hostMessage.action == "openInternalWebview" {
                throw try await webAuthorizationRequired(
                    hostMessage: hostMessage,
                    invocationID: invocation.invocationID,
                    baseURL: invocation.baseURL
                )
            }
            return attachDurableEpisodeReferences(to: selection)
        } catch let authorization as NodeWebAuthorizationRequired {
            throw authorization
        } catch {
            if !awaitsHostAction,
               let hostMessage = try? await awaitRelevantHostMessageWithPerformanceTrace(
                initial: nil,
                invocationID: invocation.invocationID,
                baseURL: invocation.baseURL,
                waitMilliseconds: 1_250
               ), hostMessage.action == "openInternalWebview" {
                throw try await webAuthorizationRequired(
                    hostMessage: hostMessage,
                    invocationID: invocation.invocationID,
                    baseURL: invocation.baseURL
                )
            }
            throw error
        }
    }

    func search(keyword: String, page: Int, quick: Bool) async throws -> VideoPage {
        try await search(
            keyword: keyword,
            page: page,
            quick: quick,
            usesAggregateSearchTransport: false
        )
    }

    func aggregateSearch(
        keyword: String,
        page: Int,
        quick: Bool
    ) async throws -> VideoPage {
        try Task.checkCancellation()
        let key = CatPawSearchMemory.Key(owner: searchOwner, keyword: keyword, page: page, quick: quick)
        let cached = searchMemory?.lookup(key)
        if let page = cached?.1 { return page }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let result = try await search(keyword: keyword, page: page, quick: quick, usesAggregateSearchTransport: true)
            try Task.checkCancellation()
            searchMemory?.record(owner: searchOwner, elapsed: ProcessInfo.processInfo.systemUptime - started, succeeded: true)
            if let generation = cached?.0 { searchMemory?.insert(result, for: key, generation: generation) }
            return result
        } catch {
            if !Task.isCancelled {
                searchMemory?.record(owner: searchOwner, elapsed: ProcessInfo.processInfo.systemUptime - started, succeeded: false)
            }
            throw error
        }
    }

    private func search(
        keyword: String,
        page: Int,
        quick: Bool,
        usesAggregateSearchTransport: Bool
    ) async throws -> VideoPage {
        // CatPawOpen's `searchable` field describes catalogue/UI state, not a
        // trustworthy route capability. Aggregate searches deliberately try
        // every enabled Node route once; an exact route 404 is cheap and is
        // reported as unsupported without hiding the site from future runs.
        guard !quick || site.quickSearch == 1 else {
            return VideoPage(
                items: [],
                pagination: Pagination(page: page, pageCount: 0)
            )
        }
        if await routeClient.capabilityState(for: .search) == .unsupported {
            throw SiteSearchError(
                L10n.string("provider.search.route-unregistered", fallback: "%@ search failed: this Bundle and Profile do not register a search route.", site.name),
                category: .unsupportedRoute
            )
        }
        let invocation: InvocationResult
        do {
            invocation = try await invoke(
                method: "search",
                body: [
                    "wd": .string(keyword),
                    "key": .string(keyword),
                    "quick": .bool(quick),
                    "page": .string(String(page)),
                    "pg": .string(String(page))
                ],
                // A first-pass aggregate search must invoke each CatPawOpen route
                // exactly once. Retrying here occupies another Node worker and
                // delays sites that have not received their first request yet.
                maximumAttempts: 1,
                usesAggregateSearchTransport: usesAggregateSearchTransport
            )
        } catch let error as SiteSearchError {
            if error.category == .unsupportedRoute {
                await routeClient.recordUnsupported(.search)
            }
            throw error
        }
        let result = Self.normalizingRuntimePosterURLs(
            try SpiderResponseMapper.searchPage(
                invocation.value,
                site: site,
                baseURL: invocation.baseURL,
                page: page
            ),
            baseURL: invocation.baseURL
        )
        if result.items.isEmpty,
           let message = Self.serverMessage(from: invocation.value),
           Self.isUpstreamUnavailableMessage(message) {
            throw SiteSearchError(
                L10n.string("provider.search.failed", fallback: "%1$@ search failed: %2$@", site.name, message),
                category: .upstreamUnavailable
            )
        }
        return result
    }

    func supportsContent(_ value: String) async throws -> Bool {
        do {
            let invocation = try await invoke(
                method: CatPawRoute.support.rawValue,
                body: [
                    "clip": .string(value),
                    "url": .string(value),
                    "id": .string(value)
                ],
                maximumAttempts: 1
            )
            return Self.supportBoolean(from: invocation.value)
        } catch let error as CatPawRouteError {
            if case .unsupportedRoute = error { return false }
            throw error
        }
    }

    func videoDecision(_ url: URL) async -> Bool? {
        do {
            let endpoint = try await runtimeBaseURL()
            if videoSupport.value(for: endpoint) == nil {
                let probe = try await optionalInvocation(method: "support", body: ["clip": .string("")])
                videoSupport.set(probe != nil && probe?.isEmpty == false, for: endpoint)
            }
            guard videoSupport.value(for: endpoint) == true else { return nil }
            guard let result = try await optionalInvocation(method: "support", body: ["clip": .string(url.absoluteString)]),
                  !result.isEmpty else {
                videoSupport.set(false, for: endpoint)
                return false
            }
            return Self.supportBoolean(from: result.value)
        } catch { return nil }
    }

    func player(flag: String, episodeURL: String) async throws -> SitePlaybackResult {
        let locatorCandidate = episodeURL.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !NodePlaybackReplayReference.isLocator(locatorCandidate),
              !NodeProviderLocatorReference.isLocator(locatorCandidate),
              !NodePlaybackReplayReference.isPersistedOpaqueIdentity(
                  locatorCandidate
              ),
              !locatorCandidate.hasPrefix("runtime-v1."),
              !locatorCandidate.hasPrefix(QuarkEpisodeReference.durableReferencePrefix + ".") else {
            throw ProviderPlaybackError(
                L10n.string("provider.history.internal-reference", fallback: "A CatPaw internal history reference cannot be used as a media URL. Refresh the current details first.")
            )
        }
        do {
            // Provider-owned tokens must remain intact, including shareFidToken.
            // AppState performs one same-resource detail refresh on failure.
            return try await resolvePlayer(flag: flag, episodeURL: episodeURL)
        } catch let authorization as NodeWebAuthorizationRequired {
            if (CatPawCloudProvider.resolve(flag: flag) == .quark
                || QuarkEpisodeReference.identity(from: episodeURL) != nil),
               await quarkLoginIsCurrentlyValid(authorization) {
                try Task.checkCancellation()
                throw ProviderPlaybackError(L10n.string("provider.quark.resource-refresh-required", fallback: "Quark login is valid, but the file could not be played. Refresh the resource details and retry."))
            }
            throw authorization
        } catch {
            // Some Node spiders put an already playable URL directly in the
            // episode field even though their optional play resolver is down.
            // Preserve that valid fallback instead of turning a resolver 500
            // into a total playback failure.
            if MediaURLClassifier.isDirectMediaURL(episodeURL) {
                let readyBaseURL = try await runtimeBaseURL()
                return SitePlaybackResult(
                    url: Self.normalizePlaybackURL(
                        episodeURL,
                        baseURL: readyBaseURL
                    ),
                    needsParsing: false,
                    flag: flag,
                    headers: HTTPHeaders(site.header),
                    validationPolicy: .playerAuthoritative
                )
            }
            throw error
        }
    }

    func player(
        flag: String,
        episodeURL: String,
        transferContext: NodeTransferPlaybackContext
    ) async throws -> SitePlaybackResult {
        try await NodeTransferPlaybackTaskContext.$current.withValue(
            transferContext
        ) {
            try await player(flag: flag, episodeURL: episodeURL)
        }
    }

    func refreshPlayback(
        _ request: PlaybackRefreshRequest
    ) async throws -> RefreshedSitePlayback {
        // Reconstruct credentials through current detail even when a stable
        // Quark identity exists. A recent play-cache hit is not replay evidence.
        return try await refreshPlaybackBySelection(request)
    }

    func refreshPlayback(
        _ request: PlaybackRefreshRequest,
        transferContext: NodeTransferPlaybackContext
    ) async throws -> RefreshedSitePlayback {
        try await NodeTransferPlaybackTaskContext.$current.withValue(
            transferContext
        ) {
            try await refreshPlayback(request)
        }
    }

    private func refreshPlaybackBySelection(
        _ request: PlaybackRefreshRequest
    ) async throws -> RefreshedSitePlayback {
        let selected = try await currentPlaybackSelection(request)
        var result = try await player(
            flag: selected.source.name,
            episodeURL: selected.episode.url
        )
        result.mediaSession?.refreshPerformed = true
        return RefreshedSitePlayback(
            detail: selected.detail,
            source: selected.source,
            episode: selected.episode,
            playbackResult: result
        )
    }

    /// Durable references identify a file, not its expiring transfer capability.
    /// Always ask current detail for the complete provider-owned play token.
    private func currentPlaybackSelection(_ request: PlaybackRefreshRequest) async throws ->
        (detail: VideoDetail, source: PlaySource, episode: PlayEpisode) {
        func match(_ detail: VideoDetail) -> (VideoDetail, PlaySource, PlayEpisode)? {
            let identity = request.providerResourceReference.flatMap {
                acceptsPlaybackResourceReference($0) ? QuarkEpisodeReference.identity(from: $0.stableResourceLocator) : nil
            }
            let matches = detail.playSources.flatMap { source in
                source.episodes.compactMap { episode -> (VideoDetail, PlaySource, PlayEpisode)? in
                    guard source.stableIdentity == request.sourceIdentity || source.name == request.sourceName else { return nil }
                    if let identity {
                        // Never fall back to a same-name file when the saved identity differs.
                        return QuarkEpisodeReference.identity(from: episode.url) == identity ? (detail, source, episode) : nil
                    }
                    return episode.stableIdentity == request.resourceIdentity
                        || episode.url == request.episodeReference
                        || episode.name == request.episodeName ? (detail, source, episode) : nil
                }
            }
            return matches.count == 1 ? matches[0] : nil
        }
        func load(_ summary: VideoSummary) async throws -> VideoDetail? {
            guard case .detail(let detail) = try await select(summary: summary) else { return nil }
            return detail
        }
        if !NodePlaybackReplayReference.isPersistedOpaqueIdentity(request.videoID),
           let detail = try await loadRefreshDetail(load, summary: VideoSummary(siteKey: site.key,
               siteName: site.name, videoID: request.videoID, title: request.title)),
           let selected = match(detail) { return selected }

        let page = try await search(keyword: request.title, page: 1, quick: false)
        var matches: [(VideoDetail, PlaySource, PlayEpisode)] = []
        for summary in page.items.filter({ $0.title.compare(request.title,
            options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]) == .orderedSame }).prefix(20) {
            try Task.checkCancellation()
            if let detail = try await loadRefreshDetail(load, summary: summary), let selected = match(detail) {
                matches.append(selected)
            }
        }
        guard matches.count == 1, let selected = matches.first else {
            throw ProviderPlaybackError(L10n.string("provider.history.resource-not-unique", fallback: "Unable to uniquely locate the original stream and episode in current details. Choose the resource again."))
        }
        return selected
    }

    private func loadRefreshDetail(_ load: (VideoSummary) async throws -> VideoDetail?, summary: VideoSummary) async throws -> VideoDetail? {
        do { return try await load(summary) }
        catch is CancellationError { throw CancellationError() }
        catch let authorization as NodeWebAuthorizationRequired { throw authorization }
        catch { return nil }
    }

    /// New CatPawOpen versions can turn every upstream 403 into "Cookie expired",
    /// including a missing share_fid_token. Consult only its fresh, credential-free
    /// local account status before accepting this ambiguous authorization claim.
    private func quarkLoginIsCurrentlyValid(_ authorization: NodeWebAuthorizationRequired) async -> Bool {
        let website = authorization.websiteURL
        guard website.scheme == "http", ["127.0.0.1", "localhost", "::1"].contains(website.host ?? ""),
              let endpoint = URL(string: "/website/api/status", relativeTo: website)?.absoluteURL else { return false }
        guard let response = try? await httpClient.send(HTTPRequest(url: endpoint,
            timeout: 5, maximumResponseBytes: 1_024 * 1_024, maximumRedirects: 0,
            retryPolicy: .none, allowsNonSuccessfulStatus: true)), response.statusCode == 200,
              let value = try? JSONDecoder().decode(JSONValue.self, from: response.body),
              let quark = value.objectValue?["data"]?.objectValue?["providers"]?.objectValue?["quark"]?.objectValue else { return false }
        return quark["configured"] == .bool(true) && quark["login"] == .bool(true)
    }

    func acceptsPlaybackResourceReference(
        _ reference: PlaybackResourceReference
    ) -> Bool {
        guard let configurationIdentity else {
            return false
        }
        if let expiresAt = reference.expiresAt, expiresAt <= Date() {
            return false
        }
        let locator = reference.stableResourceLocator.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard reference.schemaVersion == 1
            && reference.configurationIdentity == configurationIdentity
            && reference.siteIdentity == site.key
            && reference.providerKind == "node-http-spider"
            && reference.providerVersion == 1
            && reference.stability == .providerStable
            && !reference.sourceIdentity.isEmpty
            && !reference.episodeIdentity.isEmpty,
              locator == reference.stableResourceLocator,
              PlaybackPersistencePolicy.sanitizedProviderResourceReference(
                  reference
              ) == reference else {
            return false
        }
        return QuarkEpisodeReference.identity(from: locator) != nil
    }

    var nativePlaybackModulePath: String? { Self.runtimeModulePath(from: site.api) }

    private func resolvePlayer(
        flag: String,
        episodeURL: String
    ) async throws -> SitePlaybackResult {
        pushedDanmakuLock.lock(); danmakuMonitor?.cancel(); danmakuMonitor = nil; pushedDanmakuLock.unlock()
        if let context = NodeTransferPlaybackTaskContext.current {
            discardPushedDanmaku(for: context.requestID)
        }
        let body: [String: JSONValue] = [
            "flag": .string(flag),
            "id": .string(episodeURL),
            "vipFlags": .array(vipFlags.map(JSONValue.string)),
            "flags": .array(vipFlags.map(JSONValue.string))
        ]
        var lifecycleHeaders: HTTPHeaders = [:]
        if let context = NodeTransferPlaybackTaskContext.current {
            // Keep CatPawOpen's provider-owned /play JSON contract unchanged.
            // The deterministic lifecycle patch consumes these host-private
            // headers; ordinary CatPaw modules simply ignore them.
            lifecycleHeaders["X-OKVideo-Transfer-Request-ID"] =
                context.requestID.uuidString.lowercased()
            lifecycleHeaders["X-OKVideo-Transfer-Generation"] =
                String(context.requestGeneration)
            lifecycleHeaders["X-OKVideo-Authorization-Challenge-ID"] =
                context.authorizationChallengeID.uuidString.lowercased()
            if let configurationIdentity {
                lifecycleHeaders["X-OKVideo-Configuration-ID"] =
                    configurationIdentity
            }
            if let configurationSemanticRevision {
                lifecycleHeaders["X-OKVideo-Semantic-Revision"] =
                    configurationSemanticRevision
            }
            if let siteIdentity = site.extra["okNodeSiteIdentity"]?.stringValue {
                lifecycleHeaders["X-OKVideo-Site-Identity"] = siteIdentity
            }
            if let profileRevision = site.extra[
                "okNodeProfileRevision"
            ]?.stringValue {
                lifecycleHeaders["X-OKVideo-Profile-Revision"] = profileRevision
            }
        }
        let invocation = try await invoke(
            method: "play",
            body: body,
            additionalHeaders: lifecycleHeaders,
            // POST /play may perform a cloud transfer. Blindly repeating
            // it cannot repair an expired token and can duplicate work.
            maximumAttempts: 1
        )
        if let hostMessage = invocation.hostMessage {
            if hostMessage.action == "danmuPush" {
                capturePushedDanmaku(hostMessage, baseURL: invocation.baseURL)
            }
            if hostMessage.action == "openInternalWebview" {
                throw try await webAuthorizationRequired(
                    hostMessage: hostMessage,
                    invocationID: invocation.invocationID,
                    baseURL: invocation.baseURL
                )
            }
            if let authorization = playbackAuthorizationRequired(
                hostMessage: hostMessage,
                flag: flag,
                phase: .play,
                baseURL: invocation.baseURL
            ) {
                throw authorization
            }
        }
        var result: SitePlaybackResult
        do {
            result = try SpiderResponseMapper.player(
                invocation.value,
                site: site
            )
        } catch let providerError as ProviderPlaybackError {
            if Self.shouldAwaitLateAuthorizationMessage(
                providerError.localizedDescription,
                flag: flag
            ), let hostMessage = try? await awaitHostMessage(
                invocationID: invocation.invocationID,
                baseURL: invocation.baseURL,
                waitMilliseconds: 1_250
            ) {
                if hostMessage.action == "openInternalWebview" {
                    throw try await webAuthorizationRequired(
                        hostMessage: hostMessage,
                        invocationID: invocation.invocationID,
                        baseURL: invocation.baseURL
                    )
                }
                if let authorization = playbackAuthorizationRequired(
                    hostMessage: hostMessage,
                    flag: flag,
                    phase: .play,
                    baseURL: invocation.baseURL
                ) {
                    throw authorization
                }
            }
            if let authorization = playbackAuthorizationRequired(
                message: providerError.localizedDescription,
                flag: flag,
                baseURL: invocation.baseURL
            ) {
                throw authorization
            }
            throw providerError
        }
        if let transferContext = NodeTransferPlaybackTaskContext.current {
            let pushed = takePushedDanmaku(for: transferContext.requestID)
            // A source-authored player result has higher authority than an
            // auxiliary push from the same invocation.
            if result.danmaku == nil {
                result.danmaku = pushed
            }
        }
        // Site-level headers (for example Referer/User-Agent) are part of the
        // provider contract. Player-response headers override them, but must
        // not replace the whole request context.
        if result.flag.isEmpty { result.flag = flag }
        result.headers = HTTPHeaders(site.header).merging(result.headers)
        result.resourceReference = playbackResourceReference(
            flag: flag,
            episodeURL: episodeURL,
            providerDescriptor: SpiderResponseMapper
                .providerPlaybackResourceDescriptor(invocation.value)
        )
        result.url = Self.normalizePlaybackURL(
            result.url,
            baseURL: invocation.baseURL
        )
        guard MediaURLClassifier.isSupportedAbsoluteMediaURL(result.url) else {
            throw ProviderPlaybackError(
                L10n.string("provider.playback.absolute-url-missing", fallback: "The CatPaw playback response did not return a usable absolute media URL.")
            )
        }
        result.qualities = result.qualities.compactMap {
            let normalizedURL = Self.normalizePlaybackURL(
                $0.url,
                baseURL: invocation.baseURL
            )
            guard MediaURLClassifier.isSupportedAbsoluteMediaURL(
                normalizedURL
            ) else {
                return nil
            }
            return PlaybackQuality(
                name: $0.name,
                url: normalizedURL
            )
        }
        let selectedProviderURL = result.url
        let transportSelection = await preferredPlaybackTransport(
            selectedURL: selectedProviderURL,
            headers: result.headers,
            baseURL: invocation.baseURL
        )
        result.url = transportSelection.url
        guard MediaURLClassifier.isSupportedAbsoluteMediaURL(result.url) else {
            throw ProviderPlaybackError(
                L10n.string("provider.playback.transport-url-missing", fallback: "The CatPaw playback transport did not return a usable absolute media URL.")
            )
        }
        if result.url != selectedProviderURL {
            result.qualities = result.qualities.map { quality in
                guard quality.url == selectedProviderURL else {
                    return quality
                }
                return PlaybackQuality(
                    name: quality.name,
                    url: result.url
                )
            }
        }
        if let transferContext = NodeTransferPlaybackTaskContext.current {
            result.url = Self.playbackCorrelatedProxyURL(
                result.url,
                baseURL: invocation.baseURL,
                transferContext: transferContext,
                modulePath: Self.runtimeModulePath(from: site.api)
            )
            result.qualities = result.qualities.map { quality in
                PlaybackQuality(
                    name: quality.name,
                    url: Self.playbackCorrelatedProxyURL(
                        quality.url,
                        baseURL: invocation.baseURL,
                        transferContext: transferContext,
                        modulePath: Self.runtimeModulePath(from: site.api)
                    )
                )
            }
        }
        // CatPaw's cloud routes are active capabilities, not passive files:
        // `/proxy/.../down` streams through its range-aware cache, while
        // `/proxy/.../redirect` mints a short-lived download URL. A host probe
        // would become the first consumer and make libmpv repeat that work (or
        // consume a one-shot redirect), so the player must issue the only
        // media request for both loopback and remote provider transports.
        result.validationPolicy = .playerAuthoritative
        result.subtitleTracks = result.subtitleTracks.compactMap { subtitle in
            guard let url = Self.normalizeSubtitleURL(
                subtitle.url.absoluteString,
                baseURL: invocation.baseURL
            ) else { return nil }
            var subtitle = subtitle
            subtitle.url = url
            return subtitle
        }
        if let timeshift = result.timeshift {
            result.timeshift = PlaybackTimeshift(urlTemplate: Self.normalizePlaybackURL(timeshift.urlTemplate, baseURL: invocation.baseURL),
                startMilliseconds: timeshift.startMilliseconds, windowMilliseconds: timeshift.windowMilliseconds)
        }
        result.danmakuSearchCapabilities = [.providerWebPage(url: invocation.baseURL.appendingPathComponent("website/danmu/fe"), headers: [:])]
        if let payload = result.danmaku {
            let resources = DanmakuSourceNormalizer.sources(from: payload, provider: site.key,
                baseURL: invocation.baseURL, inheritedHeaders: result.headers, runtimeGeneration: 1)
            if !resources.isEmpty {
                result.danmaku = .array(resources.map { resource in
                    if let data = resource.runtime.inlineData { return .string(String(decoding: data, as: UTF8.self)) }
                    return .object(["url": .string(resource.runtime.url.absoluteString),
                        "name": .string(resource.stable.displayName), "default": .bool(resource.isPreferred),
                        "headers": .object(resource.runtime.headers.dictionary.mapValues(JSONValue.string))])
                })
            }
        }
        if NodeTransferPlaybackTaskContext.current != nil, site.extra["okNodeHostMessageBridge"] == .bool(true) {
            let task = Task { [weak self] in
                // Bounded post-response channel; never invoke /play again to obtain danmaku.
                for _ in 0..<20 {
                    guard !Task.isCancelled, let self else { return }
                    do {
                        if let message = try await self.awaitHostMessage(invocationID: invocation.invocationID,
                            baseURL: invocation.baseURL, waitMilliseconds: 1_000) {
                            if message.action == "danmuPush" {
                                self.capturePushedDanmaku(message, baseURL: invocation.baseURL)
                            }
                        }
                        try await Task.sleep(nanoseconds: 100_000_000)
                    } catch { return }
                }
            }
            pushedDanmakuLock.lock(); danmakuMonitor = task; pushedDanmakuLock.unlock()
        }
        result.url = await registerDASHTransport(result.url, headers: result.headers, baseURL: invocation.baseURL)
        for index in result.qualities.indices {
            let quality = result.qualities[index]
            result.qualities[index] = PlaybackQuality(name: quality.name,
                url: await registerDASHTransport(quality.url, headers: result.headers, baseURL: invocation.baseURL))
        }
        // Media-session identity is runtime-only. Generic Node playback still
        // needs transport/range metadata even when there is no safe durable
        // history reference. Its hashed reference is never exposed through
        // `result.resourceReference` and is rejected by persistence policy.
        let mediaReference = result.resourceReference
            ?? runtimeMediaReference(flag: flag, episodeURL: episodeURL)
        result.mediaSession = playbackMediaSession(
            result: result,
            reference: mediaReference,
            baseURL: invocation.baseURL,
            rangePolicy: transportSelection.rangePolicy
        )
        return result
    }

    private func registerDASHTransport(_ value: String, headers: HTTPHeaders, baseURL: URL) async -> String {
        guard let url = URL(string: value), isOwnedByRuntime(value, baseURL: baseURL),
              url.pathExtension.lowercased() == "mpd" || url.pathComponents.contains("mpd") else { return value }
        let payload = BaiduRuntimeMediaRegistration(url: value, headers: headers.dictionary)
        guard let body = try? JSONEncoder().encode(payload),
              let response = try? await httpClient.send(HTTPRequest(
                url: baseURL.appendingPathComponent("__okvideo/dash"), method: .post,
                headers: ["Content-Type": "application/json"], body: body, timeout: 4,
                maximumResponseBytes: 8192, maximumRedirects: 0, retryPolicy: .none)),
              response.statusCode == 201,
              let registration = try? JSONDecoder().decode(BaiduRuntimeMediaRegistrationResponse.self, from: response.body),
              let relay = URL(string: registration.url), isOwnedByRuntime(registration.url, baseURL: baseURL),
              relay.path.hasPrefix("/__okvideo/dash/") else { return value }
        return registration.url
    }

    private func runtimeMediaReference(
        flag: String,
        episodeURL: String
    ) -> PlaybackResourceReference {
        let digest = SHA256.hash(
            data: Data("\(flag)\u{0}\(episodeURL)".utf8)
        ).map { String(format: "%02x", $0) }.joined()
        return PlaybackResourceReference(
            configurationIdentity: configurationIdentity ?? "runtime-only",
            siteIdentity: site.key,
            providerKind: "node-http-spider-runtime",
            providerVersion: 1,
            stableResourceLocator: "runtime-v1.\(digest)",
            sourceIdentity: PlaybackReferenceIdentity.source(
                explicitIdentity: "node-http-source:\(site.key):\(flag)",
                episodes: []
            ),
            episodeIdentity: "runtime-sha256:\(digest)",
            stability: .providerReplay,
            expiresAt: nil
        )
    }

    private func playbackResourceReference(
        flag: String,
        episodeURL: String,
        providerDescriptor: ProviderPlaybackResourceDescriptor?
    ) -> PlaybackResourceReference? {
        if let captured = capturedPlaybackReference(
            flag: flag,
            episodeURL: episodeURL
        ) {
            return captured
        }
        guard let configurationIdentity else {
            return nil
        }

        let durableLocator = providerDescriptor?.stableDescription.flatMap(
            QuarkEpisodeReference.durableHistoryReference
        ) ?? {
            guard QuarkEpisodeReference.identity(from: episodeURL) != nil else {
                return nil
            }
            return QuarkEpisodeReference.durableHistoryReference(episodeURL)
        }()
        if let durableLocator {
            guard QuarkEpisodeReference.requiresShareTokenRefresh(durableLocator) else {
                return nil
            }
            return PlaybackResourceReference(
                configurationIdentity: configurationIdentity,
                siteIdentity: site.key,
                providerKind: "node-http-spider",
                providerVersion: 1,
                stableResourceLocator: durableLocator,
                sourceIdentity: PlaybackReferenceIdentity.source(
                    explicitIdentity: "node-http-source:\(site.key):\(flag)",
                    episodes: []
                ),
                episodeIdentity: PlaybackReferenceIdentity.episode(
                    explicitIdentity: "node-http-quark:\(durableLocator)",
                    name: "",
                    reference: ""
                ),
                stability: .providerStable,
                expiresAt: nil
            )
        }

        return nil
    }

    private func attachDurableEpisodeReferences(
        to selection: SiteSelectionResult
    ) -> SiteSelectionResult {
        guard case .detail(var detail) = selection else { return selection }
        let performanceTrace = DetailPerformanceContext.current
        let historyBuildStart = performanceTrace?.beginHistoryBuild(
            playSourceCount: detail.playSources.count,
            episodeCount: detail.playSources.reduce(0) {
                $0 + $1.episodes.count
            }
        )
        var generatedIdentityCount = 0
        detail.playSources = detail.playSources.map { source in
            var source = source
            source.episodes = source.episodes.enumerated().map {
                episodeIndex, episode in
                guard let reference = historyPlaybackResourceReference(
                    videoID: detail.summary.videoID,
                    flag: source.name,
                    episode: episode,
                    episodeIndex: episodeIndex,
                    persistsProtectedReplay: false
                ) else {
                    return episode
                }
                if performanceTrace != nil {
                    generatedIdentityCount += 1
                }
                var episode = episode
                episode.referenceIdentity = reference.episodeIdentity
                episode.providerResourceReference = reference
                return episode
            }
            if let sourceIdentity = source.episodes.compactMap({
                $0.providerResourceReference?.sourceIdentity
            }).first {
                source.referenceIdentity = sourceIdentity
            }
            return source
        }
        if let historyBuildStart {
            performanceTrace?.endHistoryBuild(
                startedAt: historyBuildStart,
                generatedIdentityCount: generatedIdentityCount
            )
        }
        return .detail(detail)
    }

    private func historyPlaybackResourceReference(
        videoID: String,
        flag: String,
        episode: PlayEpisode,
        episodeIndex: Int,
        persistsProtectedReplay: Bool
    ) -> PlaybackResourceReference? {
        // CatPaw detail IDs and episode tokens are runtime replay capabilities,
        // not durable history identities. History is navigation-first and keeps
        // only a provider-attested, credential-free resource such as qhr1.
        // The unused parameters remain part of this private boundary so detail
        // attachment and selection-time capture share exactly the same policy.
        _ = videoID
        _ = episodeIndex
        _ = persistsProtectedReplay
        return playbackResourceReference(
            flag: flag,
            episodeURL: episode.url,
            providerDescriptor: nil
        )
    }

    /// Called at the user-selection boundary. Only provider-attested,
    /// credential-free references are eligible for history persistence.
    func captureHistoryPlaybackResourceReference(
        videoID: String,
        flag: String,
        episode: PlayEpisode,
        episodeIndex: Int
    ) -> PlaybackResourceReference? {
        guard let reference = historyPlaybackResourceReference(
            videoID: videoID,
            flag: flag,
            episode: episode,
            episodeIndex: episodeIndex,
            persistsProtectedReplay: true
        ) else { return nil }
        capturedPlaybackReferenceLock.lock()
        capturedPlaybackReferences[
            capturedPlaybackReferenceKey(flag: flag, episodeURL: episode.url)
        ] = reference
        if capturedPlaybackReferences.count > 64,
           let firstKey = capturedPlaybackReferences.keys.first {
            capturedPlaybackReferences.removeValue(forKey: firstKey)
        }
        capturedPlaybackReferenceLock.unlock()
        return reference
    }

    private func capturedPlaybackReference(
        flag: String,
        episodeURL: String
    ) -> PlaybackResourceReference? {
        let key = capturedPlaybackReferenceKey(
            flag: flag,
            episodeURL: episodeURL
        )
        capturedPlaybackReferenceLock.lock()
        defer { capturedPlaybackReferenceLock.unlock() }
        return capturedPlaybackReferences[key]
    }

    private func capturedPlaybackReferenceKey(
        flag: String,
        episodeURL: String
    ) -> String {
        SHA256.hash(data: Data("\(flag)\u{0}\(episodeURL)".utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private func playbackMediaSession(
        result: SitePlaybackResult,
        reference: PlaybackResourceReference,
        baseURL: URL,
        rangePolicy: PlaybackMediaSession.RangePolicy
    ) -> PlaybackMediaSession {
        var fingerprintData = Data(result.url.utf8)
        for (name, value) in result.headers.dictionary.sorted(by: {
            $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending
        }) {
            fingerprintData.append(0)
            fingerprintData.append(contentsOf: name.lowercased().utf8)
            fingerprintData.append(0)
            fingerprintData.append(contentsOf: value.utf8)
        }
        let fingerprint = SHA256.hash(data: fingerprintData)
            .map { String(format: "%02x", $0) }
            .joined()
        return PlaybackMediaSession(
            sessionID: UUID().uuidString.lowercased(),
            transport: isOwnedByRuntime(result.url, baseURL: baseURL)
                ? .providerLoopback
                : .compatibilityDirect,
            mediaURL: result.url,
            headers: result.headers,
            upstreamResourceFingerprint: fingerprint,
            refreshPerformed: false,
            redirectPolicy: .providerDefined,
            rangePolicy: rangePolicy,
            resourceReference: reference
        )
    }

    func action(_ action: String) async throws -> JSONValue {
        let optional = try await optionalInvocation(
            method: "action",
            body: ["action": .string(action)],
            hostMessageWaitMilliseconds: 1_000
        )
        guard let invocation = optional else {
            let route = try FongMiNodeRoute.url(api: site.api, baseURL: baseURL)
            guard route.path == "/spider/baseset/3" else { return .null }
            return try await invoke(method: "detail", body: ["id": .string(action)]).value
        }
        if let hostMessage = invocation.hostMessage,
           hostMessage.action == "openInternalWebview" {
            throw try await webAuthorizationRequired(
                hostMessage: hostMessage,
                invocationID: invocation.invocationID,
                baseURL: invocation.baseURL
            )
        }
        return invocation.value
    }

    func liveContent(url: String) async throws -> JSONValue {
        try await liveContentResponse(url: url).value
    }

    func liveContentResponse(url: String) async throws -> (value: JSONValue, baseURL: URL) {
        let result = try await invoke(method: "live", body: ["url": .string(url)])
        return (Self.normalizeLiveDocument(result.value, baseURL: result.baseURL), result.baseURL)
    }

    static func normalizeLiveDocument(_ value: JSONValue, baseURL: URL) -> JSONValue {
        switch value {
        case .string(let text):
            let start = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if start.hasPrefix("[") || start.hasPrefix("{"),
               let data = text.data(using: .utf8), let structured = try? JSONDecoder().decode(JSONValue.self, from: data) {
                return normalizeLiveDocument(structured, baseURL: baseURL)
            }
            let endpoint = baseURL.absoluteString.hasSuffix("/") ? String(baseURL.absoluteString.dropLast()) : baseURL.absoluteString
            return .string(text.replacingOccurrences(of: "js2p://_WEB_", with: endpoint, options: .caseInsensitive))
        case .array(let values): return .array(values.map { normalizeLiveDocument($0, baseURL: baseURL) })
        case .object(let values): return .object(values.mapValues { normalizeLiveDocument($0, baseURL: baseURL) })
        default: return value
        }
    }

    private func optionalInvocation(method: String, body: [String: JSONValue],
                                    hostMessageWaitMilliseconds: Int = 0) async throws -> InvocationResult? {
        do {
            try Task.checkCancellation()
            return try await invoke(method: method, body: body,
                hostMessageWaitMilliseconds: hostMessageWaitMilliseconds)
        } catch let error as CatPawRouteError {
            if case .unsupportedRoute = error { return nil }
            throw error
        } catch HTTPClientError.statusCode(404) {
            return nil
        }
    }

    private func invoke(
        method: String,
        body: [String: JSONValue],
        additionalHeaders: HTTPHeaders = [:],
        maximumAttempts: Int = 1,
        hostMessageWaitMilliseconds: Int = 0,
        usesAggregateSearchTransport: Bool = false
    ) async throws -> InvocationResult {
        guard let route = CatPawRoute(rawValue: method) else {
            throw AppError.spider(
                L10n.string(
                    "provider.catpaw.route.unknown",
                    fallback: "Unknown CatPaw route: %@",
                    method
                )
            )
        }
        let attempts = max(1, maximumAttempts)
        let requestHTTPClient = usesAggregateSearchTransport
            ? aggregateSearchHTTPClient
            : httpClient
        var lastEndpoint = baseURL
        for attempt in 0..<attempts {
            do {
                let prepared: CatPawPreparedInvocation
                do {
                    prepared = try await routeClient.prepare(route: route, payload: body,
                        additionalHeaders: additionalHeaders, initializationHTTPClient: requestHTTPClient)
                } catch let initialization as CatPawInitializationWebRequired {
                    throw try await webAuthorizationRequired(hostMessage: initialization.message,
                        invocationID: initialization.invocationID, baseURL: initialization.baseURL)
                }
                let readyBaseURL = prepared.baseURL
                let invocationID = prepared.invocationID
                let routeRequest = prepared.request
                lastEndpoint = routeRequest.url
                if route == .detail {
                    DetailPerformanceContext.current?.markDetailRequest(
                        invocationID: invocationID
                    )
                }
                let response: HTTPResponse
                if route == .play,
                   site.extra["okNodeHostMessageBridge"] == .bool(true) {
                    let event = try await withThrowingTaskGroup(
                        of: PlaybackInvocationEvent.self
                    ) { group in
                        group.addTask { [httpClient] in
                            .response(try await httpClient.send(routeRequest))
                        }
                        group.addTask { [self] in
                            .authorization(
                                try await monitorPlaybackHostMessages(
                                    invocationID: invocationID,
                                    baseURL: readyBaseURL,
                                    flag: body["flag"]?.stringValue ?? ""
                                )
                            )
                        }
                        guard let event = try await group.next() else {
                            throw CancellationError()
                        }
                        group.cancelAll()
                        return event
                    }
                    switch event {
                    case .response(let routeResponse):
                        response = routeResponse
                    case .authorization(let authorization):
                        Task { @MainActor in
                            NodeHostSniffBridge.cancel()
                        }
                        throw authorization
                    }
                } else {
                    response = try await requestHTTPClient.send(routeRequest)
                }
                let effectiveHostInvocation = response.headers["X-OKVideo-Invocation-ID"] ?? invocationID
                var responseHostMessage = hostMessageBridge.decodeHeader(response.headers["X-OKVideo-Host-Message"])
                if responseHostMessage == nil, response.headers["X-OKVideo-Host-Message-Pending"] == "1" {
                    responseHostMessage = try await awaitHostMessage(invocationID: effectiveHostInvocation,
                        baseURL: readyBaseURL, waitMilliseconds: 0)
                }
                // A provider can request its browser from any route, including
                // an empty/invalid-JSON action response. Do not lose the owned
                // interaction while attempting to decode that response body.
                if let message = responseHostMessage, message.action == "openInternalWebview" {
                    throw try await webAuthorizationRequired(hostMessage: message,
                        invocationID: effectiveHostInvocation, baseURL: readyBaseURL)
                }
                // Optional FongMi routes use HTTP 404 even with an HTML/empty
                // body. Classify status before attempting JSON decoding.
                if response.statusCode == 404,
                   [.homeVod, .homeVideo, .support, .action, .live].contains(route) {
                    await routeClient.recordUnsupported(route)
                    throw CatPawRouteError.unsupportedRoute(route: route, message: "Node optional route unavailable")
                }
                if route == .detail {
                    DetailPerformanceContext.current?.markNodeResult(
                        statusCode: response.statusCode
                    )
                }
                let value: JSONValue
                if response.body.isEmpty {
                    value = .null
                } else {
                    do {
                        value = try JSONDecoder().decode(
                            JSONValue.self,
                            from: response.body
                        )
                    } catch {
                        if route == .live {
                            value = .string(try response.text())
                        } else {
                            throw AppError.spider(
                                L10n.string(
                                    "provider.node.response.not-json",
                                    fallback: "The %1$@ response from Node site %2$@ is not valid JSON.",
                                    method,
                                    site.name
                                )
                            )
                        }
                    }
                }
                guard !(200...299).contains(response.statusCode) else {
                    await routeClient.recordSupported(route)
                    let immediateHostMessage = responseHostMessage
                    let effectiveInvocationID = response.headers[
                        "X-OKVideo-Invocation-ID"
                    ] ?? invocationID
                    let hostMessage: HostMessage?
                    if hostMessageWaitMilliseconds > 0 {
                        hostMessage = try await awaitRelevantHostMessage(
                            initial: immediateHostMessage,
                            invocationID: effectiveInvocationID,
                            baseURL: readyBaseURL,
                            waitMilliseconds: hostMessageWaitMilliseconds
                        )
                    } else if let immediateHostMessage {
                        hostMessage = immediateHostMessage
                    } else {
                        hostMessage = nil
                    }
                    return InvocationResult(
                        value: value,
                        isEmpty: response.body.isEmpty,
                        baseURL: readyBaseURL,
                        invocationID: effectiveInvocationID,
                        hostMessage: hostMessage
                    )
                }
                let message = Self.serverMessage(from: value)
                    ?? L10n.string(
                        "common.http-status",
                        fallback: "HTTP status %lld",
                        response.statusCode
                    )
                if CatPawRouteClient.isExactRouteNotFound(
                    statusCode: response.statusCode,
                    message: message,
                    route: route
                ) {
                    await routeClient.recordUnsupported(route)
                }
                if route == .play {
                    let flag = body["flag"]?.stringValue ?? ""
                    let effectiveInvocationID = response.headers[
                        "X-OKVideo-Invocation-ID"
                    ] ?? invocationID
                    var hostMessage = hostMessageBridge.decodeHeader(
                        response.headers["X-OKVideo-Host-Message"]
                    )
                    if hostMessage == nil,
                       Self.shouldAwaitLateAuthorizationMessage(
                           message,
                           flag: flag
                       ) {
                        hostMessage = try? await awaitHostMessage(
                            invocationID: effectiveInvocationID,
                            baseURL: readyBaseURL,
                            waitMilliseconds: 1_250
                        )
                    }
                    if let hostMessage {
                        if hostMessage.action == "openInternalWebview" {
                            throw try await webAuthorizationRequired(
                                hostMessage: hostMessage,
                                invocationID: effectiveInvocationID,
                                baseURL: readyBaseURL
                            )
                        }
                        if let authorization = playbackAuthorizationRequired(
                            hostMessage: hostMessage,
                            flag: flag,
                            phase: .play,
                            baseURL: readyBaseURL
                        ) {
                            throw authorization
                        }
                    }
                    if let authorization = playbackAuthorizationRequired(
                        message: message,
                        flag: flag,
                        baseURL: readyBaseURL
                    ) {
                        throw authorization
                    }
                }
                if route != .play, Self.isAuthorizationMessage(message) {
                    throw webAuthorizationRequired(
                        message: message,
                        baseURL: readyBaseURL
                    )
                }
                if route == .search {
                    throw Self.searchError(
                        siteName: site.name,
                        statusCode: response.statusCode,
                        message: message
                    )
                }
                if attempt + 1 < attempts,
                   Self.isTransientHTTPStatus(response.statusCode) {
                    try await retryDelay(after: attempt)
                    continue
                }
                throw AppError.spider(
                    L10n.string(
                        "provider.node.method.failed",
                        fallback: "%1$@ %2$@ failed: %3$@",
                        site.name,
                        method,
                        message
                    )
                )
            } catch let authorization as NodeWebAuthorizationRequired {
                throw authorization
            } catch let error as SiteSearchError {
                throw error
            } catch let error as CatPawRouteError {
                if route == .search,
                   case .unsupportedRoute = error {
                    throw SiteSearchError(
                        L10n.string(
                            "provider.search.failed",
                            fallback: "%1$@ search failed: %2$@",
                            site.name,
                            error.localizedDescription
                        ),
                        category: .unsupportedRoute
                    )
                }
                throw error
            } catch {
                if attempt + 1 < attempts,
                   Self.isTransientTransportError(error) {
                    try await retryDelay(after: attempt)
                    continue
                }
                let classification = NodeDiagnosticClassifier.classify(
                    error,
                    context: .spiderSite
                )
                diagnosticReporter?(
                    NodeDiagnosticEvent(
                        category: classification.category,
                        severity: .error,
                        code: classification.code,
                        message: error.localizedDescription,
                        siteKey: site.key,
                        operation: method,
                        originalURL: lastEndpoint
                    )
                )
                if route == .search {
                    throw Self.searchTransportError(
                        siteName: site.name,
                        error: error
                    )
                }
                throw error
            }
        }
        throw AppError.spider(
            L10n.string(
                "provider.node.request.failed",
                fallback: "The %1$@ request to Node site %2$@ failed.",
                method,
                site.name
            )
        )
    }

    private static func isTransientHTTPStatus(_ statusCode: Int) -> Bool {
        statusCode == 502 || statusCode == 503 || statusCode == 504
    }

    private static func supportBoolean(from value: JSONValue) -> Bool {
        switch value {
        case .bool(let value): return value
        case .integer(let value): return value != 0
        case .number(let value): return value != 0
        case .string(let value):
            return ["1", "true", "yes", "supported"].contains(
                value.trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
            )
        case .object(let object):
            for key in ["support", "supported", "result", "value"] {
                if let nested = object[key] {
                    return supportBoolean(from: nested)
                }
            }
            return false
        case .array, .null:
            return false
        }
    }

    private static func searchError(
        siteName: String,
        statusCode: Int,
        message: String
    ) -> SiteSearchError {
        let fullMessage = L10n.string(
            "provider.search.failed",
            fallback: "%1$@ search failed: %2$@",
            siteName,
            message
        )
        let value = message.lowercased()
        if statusCode == 404,
           value.contains("route post:"),
           value.contains("/search"),
           value.contains("not found") {
            return SiteSearchError(
                fullMessage,
                category: .unsupportedRoute
            )
        }
        if isAuthorizationMessage(message)
            || value.contains("账号")
            || value.contains("挂载")
            || value.contains("cookie")
            || value.contains("token") {
            return SiteSearchError(
                fullMessage,
                category: .configurationRequired
            )
        }
        if value.contains("typeerror")
            || value.contains("referenceerror")
            || value.contains("cannot read properties")
            || value.contains("is not a function") {
            return SiteSearchError(fullMessage, category: .scriptError)
        }
        // CatPawOpen commonly wraps an upstream socket failure in its own
        // HTTP 500 JSON response. Preserve the underlying transport meaning
        // so the aggregate scheduler retries it once after every site's first
        // pass instead of reporting a permanent provider/business failure.
        if isTransientTransportMessage(message) {
            return SiteSearchError(
                fullMessage,
                category: .transport,
                isRetryable: true
            )
        }
        if statusCode == 408 || statusCode == 429 {
            return SiteSearchError(
                fullMessage,
                category: .upstreamUnavailable,
                isRetryable: true
            )
        }
        if isTransientHTTPStatus(statusCode) {
            return SiteSearchError(
                fullMessage,
                category: .upstreamUnavailable,
                isRetryable: true
            )
        }
        if isUpstreamUnavailableMessage(message) {
            return SiteSearchError(
                fullMessage,
                category: .upstreamUnavailable
            )
        }
        return SiteSearchError(fullMessage, category: .provider)
    }

    private static func searchTransportError(
        siteName: String,
        error: Error
    ) -> SiteSearchError {
        let message = L10n.string(
            "provider.search.failed",
            fallback: "%1$@ search failed: %2$@",
            siteName,
            error.localizedDescription
        )
        guard let clientError = error as? HTTPClientError else {
            return SiteSearchError(
                message,
                category: SearchFailure.classify(error.localizedDescription)
            )
        }
        switch clientError {
        case .timeout:
            return SiteSearchError(
                message,
                category: .timeout,
                isRetryable: true
            )
        case .transport, .invalidResponse:
            return SiteSearchError(
                message,
                category: .transport,
                isRetryable: true
            )
        case .statusCode(let code):
            return searchError(
                siteName: siteName,
                statusCode: code,
                message: error.localizedDescription
            )
        case .cancelled:
            return SiteSearchError(message, category: .transport)
        case .invalidScheme, .responseTooLarge, .tooManyRedirects,
             .redirectRejected:
            return SiteSearchError(message, category: .provider)
        }
    }

    private static func isUpstreamUnavailableMessage(_ message: String) -> Bool {
        let value = message.lowercased()
        return value.contains("上游")
            || value.contains("all upstream")
            || value.contains("no upstream")
            || value.contains("bad gateway")
            || value.contains("service unavailable")
    }

    private static func isTransientTransportMessage(_ message: String) -> Bool {
        let value = message.lowercased()
        return value.contains("econnreset")
            || value.contains("econnrefused")
            || value.contains("etimedout")
            || value.contains("eai_again")
            || value.contains("enotfound")
            || value.contains("epipe")
            || value.contains("socket hang up")
            || value.contains("connection reset")
            || value.contains("connection closed")
            || value.contains("network connection was lost")
            || value.contains("unexpected eof")
    }

    private static func isTransientTransportError(_ error: Error) -> Bool {
        guard !Task.isCancelled else { return false }
        guard let error = error as? HTTPClientError else { return false }
        switch error {
        case .timeout, .transport:
            return true
        case .statusCode(let code):
            return isTransientHTTPStatus(code)
        case .invalidScheme, .responseTooLarge, .tooManyRedirects,
             .redirectRejected,
             .invalidResponse, .cancelled:
            return false
        }
    }

    private func monitorPlaybackHostMessages(
        invocationID: String,
        baseURL: URL,
        flag: String
    ) async throws -> NodeWebAuthorizationRequired {
        while !Task.isCancelled {
            if let message = try await awaitHostMessage(
                invocationID: invocationID,
                baseURL: baseURL,
                waitMilliseconds: 1_000
            ) {
                if message.action == "danmuPush" {
                    capturePushedDanmaku(message, baseURL: baseURL)
                    continue
                }
                if message.action == "sniff" {
                    await performHostSniff(
                        message,
                        invocationID: invocationID,
                        baseURL: baseURL
                    )
                    continue
                }
                if message.action == "openInternalWebview" {
                    return try await webAuthorizationRequired(
                        hostMessage: message,
                        invocationID: invocationID,
                        baseURL: baseURL
                    )
                }
                if let authorization = playbackAuthorizationRequired(
                    hostMessage: message,
                    flag: flag,
                    phase: .play,
                    baseURL: baseURL
                ) {
                    return authorization
                }
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw CancellationError()
    }

    private func capturePushedDanmaku(_ message: HostMessage, baseURL: URL) {
        guard message.action == "danmuPush",
              let context = NodeTransferPlaybackTaskContext.current,
              var options = message.opt.objectValue,
              options["playbackRequestID"]?.stringValue?
                .caseInsensitiveCompare(context.requestID.uuidString)
                    == .orderedSame,
              Self.hostMessageGeneration(options["requestGeneration"])
                == context.requestGeneration else {
            return
        }
        if let declaredModulePath = options["runtimeModulePath"]?.stringValue,
           declaredModulePath != Self.runtimeModulePath(from: site.api) {
            return
        }
        for key in [
            "challengeID", "playbackRequestID", "requestGeneration",
            "runtimeGeneration", "runtimeModulePath", "phase",
            "configurationID", "semanticRevision", "siteIdentity",
            "profileRevisionBefore"
        ] {
            options.removeValue(forKey: key)
        }
        pushedDanmakuLock.lock()
        pushedDanmakuByPlaybackRequest[context.requestID] = .object(options)
        if pushedDanmakuByPlaybackRequest.count > 16 {
            pushedDanmakuByPlaybackRequest = [
                context.requestID: .object(options)
            ]
        }
        pushedDanmakuLock.unlock()
        let event = DanmakuPushEvent(requestID: context.requestID, siteKey: site.key, baseURL: baseURL, payload: .object(options))
        Task { @MainActor in DanmakuPushEvent.publish(event) }
    }

    private func takePushedDanmaku(for requestID: UUID) -> JSONValue? {
        pushedDanmakuLock.lock()
        defer { pushedDanmakuLock.unlock() }
        return pushedDanmakuByPlaybackRequest.removeValue(forKey: requestID)
    }

    private func discardPushedDanmaku(for requestID: UUID) {
        pushedDanmakuLock.lock()
        pushedDanmakuByPlaybackRequest.removeValue(forKey: requestID)
        pushedDanmakuLock.unlock()
    }

    private static func hostMessageGeneration(_ value: JSONValue?) -> UInt64? {
        switch value {
        case .integer(let value) where value > 0:
            return UInt64(value)
        case .number(let value) where value.isFinite && value > 0:
            return UInt64(value)
        case .string(let value):
            return UInt64(value)
        default:
            return nil
        }
    }

    private func performHostSniff(
        _ message: HostMessage,
        invocationID: String,
        baseURL: URL
    ) async {
        guard let requestID = message.requestID,
              Self.isValidHostMessageIdentifier(requestID),
              let options = message.opt.objectValue,
              let rawURL = options["url"]?.stringValue,
              let pageURL = URL(string: rawURL),
              Self.isSafeExternalSniffURL(pageURL) else {
            try? await sendHostMessageReply(
                .null,
                invocationID: invocationID,
                requestID: message.requestID ?? "invalid",
                baseURL: baseURL
            )
            return
        }
        var headers: [String: String] = [:]
        if let publishedHeaders = options["headers"]?.objectValue {
            for (name, value) in publishedHeaders.prefix(64) {
                guard name.utf8.count <= 128,
                      let headerValue = value.stringValue,
                      headerValue.utf8.count <= 8 * 1_024 else { continue }
                headers[name] = headerValue
            }
        }
        let patterns: [String]
        switch options["rule"] {
        case .string(let value):
            patterns = [value]
        case .array(let values):
            patterns = values.compactMap(\.stringValue)
        default:
            patterns = []
        }
        let timeoutMilliseconds: Double
        switch options["timeout"] {
        case .integer(let value): timeoutMilliseconds = Double(value)
        case .number(let value): timeoutMilliseconds = value
        default: timeoutMilliseconds = 15_000
        }
        let request = WebSniffRequest(
            siteKey: "node:\(site.key)",
            url: pageURL,
            headers: HTTPHeaders(headers),
            mediaPatterns: Array(patterns.prefix(32)),
            timeout: min(max(timeoutMilliseconds / 1_000, 1), 60),
            allowsPrivateNetworkAccess: false
        )
        let reply: JSONValue
        do {
            let media = try await NodeHostSniffBridge.sniff(request)
            var responseHeaders: [String: JSONValue] = [:]
            for (name, value) in media.headers.dictionary {
                responseHeaders[name.lowercased()] = .string(value)
            }
            reply = .object([
                "url": .string(media.url.absoluteString),
                "headers": .object(responseHeaders)
            ])
        } catch {
            reply = .null
        }
        try? await sendHostMessageReply(
            reply,
            invocationID: invocationID,
            requestID: requestID,
            baseURL: baseURL
        )
    }

    private func sendHostMessageReply(
        _ value: JSONValue,
        invocationID: String,
        requestID: String,
        baseURL: URL
    ) async throws {
        try await hostMessageBridge.reply(
            value,
            invocationID: invocationID,
            requestID: requestID,
            baseURL: baseURL
        )
    }

    /// Consumes only messages owned by one invocation. Sniff requests are
    /// answered in place and do not hide a following configuration challenge.
    private func awaitRelevantHostMessageWithPerformanceTrace(
        initial: HostMessage?,
        invocationID: String,
        baseURL: URL,
        waitMilliseconds: Int
    ) async throws -> HostMessage? {
        let performanceTrace = DetailPerformanceContext.current
        let start = performanceTrace?.beginAuthorizationWait()
        do {
            let message = try await awaitRelevantHostMessage(
                initial: initial,
                invocationID: invocationID,
                baseURL: baseURL,
                waitMilliseconds: waitMilliseconds
            )
            if let start {
                performanceTrace?.endAuthorizationWait(startedAt: start)
            }
            return message
        } catch {
            if let start {
                performanceTrace?.endAuthorizationWait(startedAt: start)
            }
            throw error
        }
    }

    private func awaitRelevantHostMessage(
        initial: HostMessage?,
        invocationID: String,
        baseURL: URL,
        waitMilliseconds: Int
    ) async throws -> HostMessage? {
        let deadline = Date().addingTimeInterval(
            TimeInterval(max(waitMilliseconds, 0)) / 1_000
        )
        var message = initial
        while !Task.isCancelled {
            if let current = message {
                if current.action == "sniff" {
                    await performHostSniff(
                        current,
                        invocationID: invocationID,
                        baseURL: baseURL
                    )
                    message = nil
                } else {
                    return current
                }
            }
            let remaining = Int(
                max(0, deadline.timeIntervalSinceNow * 1_000)
            )
            guard remaining > 0 else { return nil }
            message = try await awaitHostMessage(
                invocationID: invocationID,
                baseURL: baseURL,
                waitMilliseconds: min(remaining, 2_000)
            )
        }
        throw CancellationError()
    }

    private func ownedLegacyConfigurationWebsite(
        _ rawValue: String,
        runtimeBaseURL: URL
    ) async -> URL? {
        guard Self.isLegacyConfigurationWebsiteCandidate(rawValue) else {
            return nil
        }
        var components = URLComponents(
            url: runtimeBaseURL
                .appendingPathComponent("__okvideo")
                .appendingPathComponent("owned-loopback"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "url", value: rawValue)]
        guard let endpoint = components?.url,
              let response = try? await httpClient.send(
                HTTPRequest(
                    url: endpoint,
                    method: .get,
                    timeout: 2,
                    maximumResponseBytes: 4 * 1_024,
                    retryPolicy: .none,
                    allowsNonSuccessfulStatus: true
                )
              ), response.statusCode == 200,
              let value = try? JSONDecoder().decode(
                JSONValue.self,
                from: response.body
              ), let normalized = value.objectValue?["url"]?.stringValue,
              let url = URL(string: normalized),
              Self.isNormalizedOwnedConfigurationWebsite(url) else {
            return nil
        }
        return url
    }

    private static func isLegacyConfigurationWebsiteCandidate(
        _ rawValue: String
    ) -> Bool {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 2_048,
              let url = URL(string: value),
              url.scheme?.lowercased() == "http",
              url.port != nil else {
            return false
        }
        return url.path == "/website" || url.path == "/website/"
    }

    private static func isNormalizedOwnedConfigurationWebsite(
        _ url: URL
    ) -> Bool {
        guard url.scheme?.lowercased() == "http",
              ["127.0.0.1", "localhost", "::1"].contains(
                url.host?.lowercased() ?? ""
              ), url.port != nil else {
            return false
        }
        return url.path == "/website" || url.path == "/website/"
    }

    private static func shouldAwaitLateConfigurationMessage(
        after selection: SiteSelectionResult
    ) -> Bool {
        switch selection {
        case .detail(let detail):
            return detail.playSources.allSatisfy { $0.episodes.isEmpty }
        case .action, .search:
            return true
        }
    }

    private static func isValidHostMessageIdentifier(_ value: String) -> Bool {
        guard (8...128).contains(value.count) else { return false }
        return value.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0)
                || ".-_".unicodeScalars.contains($0)
        }
    }

    private static func isSafeExternalSniffURL(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased(),
              !host.isEmpty,
              host != "localhost",
              !host.hasSuffix(".localhost"),
              !host.hasSuffix(".local"),
              !host.contains(":") else {
            return false
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return true }
        guard parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        return !(parts[0] == 0
            || parts[0] == 10
            || parts[0] == 127
            || (parts[0] == 100 && (64...127).contains(parts[1]))
            || (parts[0] == 169 && parts[1] == 254)
            || (parts[0] == 172 && (16...31).contains(parts[1]))
            || (parts[0] == 192 && parts[1] == 168)
            || parts[0] >= 224)
    }

    private func awaitHostMessage(
        invocationID: String,
        baseURL: URL,
        waitMilliseconds: Int
    ) async throws -> HostMessage? {
        try await hostMessageBridge.poll(
            invocationID: invocationID,
            baseURL: baseURL,
            waitMilliseconds: waitMilliseconds
        )
    }

    private func webAuthorizationRequired(
        message: String,
        baseURL: URL
    ) -> NodeWebAuthorizationRequired {
        authorizationCoordinator.legacyAuthorizationRequired(
            message: message,
            baseURL: baseURL
        )
    }

    private func webAuthorizationRequired(
        hostMessage: HostMessage,
        invocationID: String,
        baseURL: URL
    ) async throws -> NodeWebAuthorizationRequired {
        try await authorizationCoordinator.authorizationRequired(
            hostMessage: hostMessage,
            invocationID: invocationID,
            baseURL: baseURL
        )
    }

    private func playbackAuthorizationRequired(
        hostMessage: HostMessage,
        flag: String,
        phase: CatPawAuthorizationPhase,
        baseURL: URL,
        transferContext: NodeTransferPlaybackContext? = nil
    ) -> NodeWebAuthorizationRequired? {
        guard let options = hostMessage.opt.objectValue,
              let scope = playbackAuthorizationScope(
                  options: options,
                  baseURL: baseURL,
                  transferContext: transferContext
              ), let challenge = CatPawAuthorizationClassifier.challenge(
                  action: hostMessage.action,
                  options: options,
                  flag: flag,
                  phase: phase,
                  scope: scope
              ), let message = CatPawAuthorizationClassifier.message(
                  from: options
              ) else {
            return nil
        }
        return authorizationCoordinator.playbackAuthorizationRequired(
            challenge: challenge,
            message: LogRedactor.text(message),
            baseURL: baseURL
        )
    }

    private func playbackAuthorizationRequired(
        message: String,
        flag: String,
        baseURL: URL,
        transferContext: NodeTransferPlaybackContext? = nil
    ) -> NodeWebAuthorizationRequired? {
        playbackAuthorizationRequired(
            hostMessage: HostMessage(
                action: "toast",
                requestID: nil,
                opt: .object(["message": .string(message)])
            ),
            flag: flag,
            phase: .play,
            baseURL: baseURL,
            transferContext: transferContext
        )
    }

    private func playbackAuthorizationScope(
        options: [String: JSONValue],
        baseURL: URL,
        transferContext: NodeTransferPlaybackContext?
    ) -> CatPawAuthorizationScope? {
        guard let context = transferContext
            ?? NodeTransferPlaybackTaskContext.current else {
            return nil
        }
        let normalizedRequestID = context.requestID.uuidString.lowercased()
        if let declared = nodeNonEmpty(
            options["playbackRequestID"]?.stringValue
        )?.lowercased(), declared != normalizedRequestID {
            return nil
        }
        if let declared = Self.unsignedInteger(
            options["requestGeneration"]
        ), declared != context.requestGeneration {
            return nil
        }
        if let declared = nodeNonEmpty(options["challengeID"]?.stringValue),
           declared.caseInsensitiveCompare(
               context.authorizationChallengeID.uuidString
           ) != .orderedSame {
            return nil
        }
        let expectedModulePath = Self.runtimeModulePath(from: site.api)
        if let declared = nodeNonEmpty(
            options["runtimeModulePath"]?.stringValue
        ), declared != expectedModulePath {
            return nil
        }
        if let declared = nodeNonEmpty(
            options["configurationID"]?.stringValue
        )?.lowercased(), let configurationIdentity,
           declared != configurationIdentity {
            return nil
        }
        if let declared = nodeNonEmpty(
            options["semanticRevision"]?.stringValue
        )?.lowercased(), let configurationSemanticRevision,
           declared != configurationSemanticRevision {
            return nil
        }
        let expectedSiteIdentity = site.extra[
            "okNodeSiteIdentity"
        ]?.stringValue
        if let declared = nodeNonEmpty(options["siteIdentity"]?.stringValue),
           let expectedSiteIdentity, declared != expectedSiteIdentity {
            return nil
        }
        return CatPawAuthorizationScope(
            challengeID: context.authorizationChallengeID,
            playbackRequestID: context.requestID,
            requestGeneration: context.requestGeneration,
            configurationIdentity: configurationIdentity,
            semanticRevision: configurationSemanticRevision,
            runtimeGeneration: nodeNonEmpty(
                options["runtimeGeneration"]?.stringValue
            ) ?? baseURL.absoluteString,
            siteIdentity: expectedSiteIdentity,
            modulePath: expectedModulePath,
            profileRevisionBefore: site.extra[
                "okNodeProfileRevision"
            ]?.stringValue
        )
    }

    private static func unsignedInteger(_ value: JSONValue?) -> UInt64? {
        switch value {
        case .integer(let value): return UInt64(exactly: value)
        case .number(let value) where value.rounded() == value && value >= 0:
            return UInt64(value)
        case .string(let value): return UInt64(value)
        default: return nil
        }
    }

    private static func decodeHostMessage(_ encoded: String?) -> HostMessage? {
        guard let encoded,
              encoded.utf8.count <= 8 * 1_024,
              let data = Data(base64Encoded: encoded),
              data.count <= 4 * 1_024 else {
            return nil
        }
        return try? JSONDecoder().decode(HostMessage.self, from: data)
    }

    private func retryDelay(after attempt: Int) async throws {
        let nanoseconds = UInt64(250_000_000 * (attempt + 1))
        try await Task.sleep(nanoseconds: nanoseconds)
    }

    private func runtimeBaseURL() async throws -> URL {
        if let ensureRuntimeReady {
            return try await ensureRuntimeReady()
        }
        return baseURL
    }

    static func normalizePlaybackURL(
        _ rawValue: String,
        baseURL: URL
    ) -> String {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return value }
        if value.hasPrefix("/spider/")
            || value.hasPrefix("/proxy/")
            || value.hasPrefix("/__okvideo/") {
            return CatPawRuntimeURLResolver.normalize(value, baseURL: baseURL)
        }
        guard var components = URLComponents(string: value) else {
            return value
        }
        if components.scheme?.lowercased() == "js2p" {
            guard components.host?.lowercased() == "_web_",
                  components.path.hasPrefix("/spider/")
                    || components.path.hasPrefix("/proxy/"),
                  baseURL.scheme?.lowercased() == "http",
                  ["127.0.0.1", "localhost", "::1"].contains(
                    baseURL.host?.lowercased() ?? ""
                  ) else {
                return value
            }
            return CatPawRuntimeURLResolver.normalize(value, baseURL: baseURL)
        }
        guard
              let port = components.port,
              port == baseURL.port,
              components.path.hasPrefix("/spider/")
                || components.path.hasPrefix("/proxy/") else {
            return value
        }
        components.scheme = baseURL.scheme
        components.host = baseURL.host
        components.port = baseURL.port
        return components.url?.absoluteString ?? value
    }

    static func normalizeRuntimePosterURL(
        _ posterURL: URL?,
        baseURL: URL
    ) -> URL? {
        guard let posterURL else { return nil }
        return URL(
            string: normalizePlaybackURL(
                posterURL.absoluteString,
                baseURL: baseURL
            )
        ) ?? posterURL
    }

    /// Subtitle locators may be ordinary relative files within this runtime.
    /// Keep this separate from opaque media IDs and the media route allowlist.
    static func normalizeSubtitleURL(_ raw: String, baseURL: URL) -> URL? {
        let normalized = normalizePlaybackURL(raw, baseURL: baseURL)
        guard !normalized.isEmpty, let components = URLComponents(string: normalized) else { return nil }
        let url: URL?
        if components.scheme == nil {
            guard components.host == nil,
                  (try? FongMiNodeRoute.url(api: "/", baseURL: baseURL)) != nil else { return nil }
            url = URL(string: normalized, relativeTo: baseURL)?.absoluteURL
        } else {
            url = components.url
        }
        guard let url, MediaURLClassifier.isSupportedAbsoluteMediaURL(url) else { return nil }
        return url
    }

    private static func normalizingRuntimePosterURLs(
        _ items: [VideoSummary],
        baseURL: URL
    ) -> [VideoSummary] {
        items.map { item in
            var item = item
            item.posterURL = normalizeRuntimePosterURL(
                item.posterURL,
                baseURL: baseURL
            )
            return item
        }
    }

    private static func normalizingRuntimePosterURLs(
        _ page: VideoPage,
        baseURL: URL
    ) -> VideoPage {
        VideoPage(
            items: normalizingRuntimePosterURLs(
                page.items,
                baseURL: baseURL
            ),
            pagination: page.pagination
        )
    }

    private struct PlaybackTransportSelection {
        let url: String
        let rangePolicy: PlaybackMediaSession.RangePolicy
    }

    private struct BaiduRuntimeMediaRegistration: Encodable {
        let url: String
        let headers: [String: String]
    }

    private struct BaiduRuntimeMediaRegistrationResponse: Decodable {
        let url: String
    }

    /// Honor the transport selected by the Spider response. Network probing is
    /// intentionally not performed here because CatPaw loopback URLs may mint
    /// a short-lived redirect or begin a provider-managed streaming session.
    private func preferredPlaybackTransport(
        selectedURL: String,
        headers: HTTPHeaders,
        baseURL: URL
    ) async -> PlaybackTransportSelection {
        if let registered = await registeredBaiduRuntimeTransport(
            selectedURL: selectedURL,
            headers: headers,
            baseURL: baseURL
        ) {
            return registered
        }
        if let prepared = await preparedBaiduOriginalTransport(
            selectedURL: selectedURL,
            headers: headers
        ) {
            return prepared
        }
        return PlaybackTransportSelection(
            url: selectedURL,
            rangePolicy: .providerDefined
        )
    }

    /// Adds only opaque lifecycle identifiers to CatPaw-owned loopback media
    /// URLs. Contract-B removes these private query items before dispatching
    /// to the third-party module, so its proxy semantics remain unchanged.
    /// Remote/CDN URLs are never rewritten.
    private static func playbackCorrelatedProxyURL(
        _ rawURL: String,
        baseURL: URL,
        transferContext: NodeTransferPlaybackContext,
        modulePath: String?
    ) -> String {
        guard var components = URLComponents(string: rawURL),
              components.scheme?.lowercased() == baseURL.scheme?.lowercased(),
              components.host?.lowercased() == baseURL.host?.lowercased(),
              components.port == baseURL.port else {
            return rawURL
        }
        let path = components.percentEncodedPath
        let isOwnedProxy = path.hasPrefix("/proxy/")
            || path.hasPrefix("/__okvideo/baidu-media/")
            || modulePath.map { path.hasPrefix("\($0)/proxy/") } == true
        guard isOwnedProxy else { return rawURL }
        let existingQuery = components.percentEncodedQuery
            .map { $0.isEmpty ? nil : $0 } ?? nil
        // These values contain only UUID hex/hyphens and decimal digits. Add
        // them to the encoded query tail directly: parsing an existing CatPaw
        // query into URLQueryItem would decode and re-encode nested signed
        // media URLs and could invalidate the provider signature.
        let lifecycleQuery = [
            "__okvideo_playback_request="
                + transferContext.requestID.uuidString.lowercased(),
            "__okvideo_playback_generation="
                + String(transferContext.requestGeneration),
            "__okvideo_authorization_challenge="
                + transferContext.authorizationChallengeID
                    .uuidString.lowercased()
        ].joined(separator: "&")
        components.percentEncodedQuery = [existingQuery, lifecycleQuery]
            .compactMap { $0 }
            .joined(separator: "&")
        return components.string ?? rawURL
    }

    /// CatPaw's Baidu App-share URL is accepted only when the provider User-
    /// Agent survives every CDN request and seek. libmpv/FFmpeg may rebuild a
    /// request after the signed gateway redirect, so register this one Baidu-
    /// only capability with the managed CatPaw Runtime. The loopback relay
    /// owns Range forwarding and the upstream headers; no other provider host
    /// can be registered on this route.
    private func registeredBaiduRuntimeTransport(
        selectedURL: String,
        headers: HTTPHeaders,
        baseURL: URL
    ) async -> PlaybackTransportSelection? {
        let exactSignedURL = selectedURL.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard let upstreamURL = URL(string: exactSignedURL),
              upstreamURL.scheme?.lowercased() == "https",
              upstreamURL.host?.lowercased() == "d.pcs.baidu.com",
              headers["User-Agent"]?.isEmpty == false,
              baseURL.scheme?.lowercased() == "http",
              ["127.0.0.1", "localhost", "::1"].contains(
                  baseURL.host?.lowercased() ?? ""
              ) else {
            return nil
        }
        let endpoint = baseURL.appendingPathComponent(
            "__okvideo/baidu-media",
            isDirectory: false
        )
        let payload = BaiduRuntimeMediaRegistration(
            // Baidu's App-share signature covers the publisher's exact URL
            // bytes. Foundation's `absoluteString` percent-encodes characters
            // such as the `|` in `devuid`, invalidating an otherwise fresh
            // CatPawOpen dlink. Parse only to validate the authority, then
            // register the untouched signed string.
            url: exactSignedURL,
            headers: headers.dictionary
        )
        guard let body = try? JSONEncoder().encode(payload),
              let response = try? await httpClient.send(
                  HTTPRequest(
                      url: endpoint,
                      method: .post,
                      headers: ["Content-Type": "application/json; charset=utf-8"],
                      body: body,
                      timeout: 4,
                      maximumResponseBytes: 8 * 1_024,
                      maximumRedirects: 0,
                      retryPolicy: .none
                  )
              ),
              (200...299).contains(response.statusCode),
              let registration = try? JSONDecoder().decode(
                  BaiduRuntimeMediaRegistrationResponse.self,
                  from: response.body
              ),
              let relayURL = URL(string: registration.url),
              relayURL.scheme?.lowercased() == baseURL.scheme?.lowercased(),
              relayURL.port == baseURL.port,
              ["127.0.0.1", "localhost", "::1"].contains(
                  relayURL.host?.lowercased() ?? ""
              ),
              relayURL.path.hasPrefix("/__okvideo/baidu-media/") else {
            return nil
        }
        return PlaybackTransportSelection(
            url: relayURL.absoluteString,
            rangePolicy: .forward
        )
    }

    /// CatPaw's Baidu adapter currently returns the signed `d.pcs.baidu.com`
    /// gateway together with a provider-specific User-Agent and Referer. The
    /// gateway immediately redirects to a CDN host. Preparing that redirect
    /// with the exact provider headers avoids a libmpv/FFmpeg redirect race on
    /// a reused player client, and moves only one byte before playback. The
    /// resulting CDN URL is still short-lived and remains runtime-only.
    private func preparedBaiduOriginalTransport(
        selectedURL: String,
        headers: HTTPHeaders
    ) async -> PlaybackTransportSelection? {
        guard let url = URL(string: selectedURL),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "d.pcs.baidu.com",
              headers["User-Agent"]?.isEmpty == false,
              headers["Referer"]?.isEmpty == false else {
            return nil
        }

        var probeHeaders = headers
        probeHeaders["Range"] = "bytes=0-0"
        do {
            let response = try await httpClient.send(
                HTTPRequest(
                    url: url,
                    headers: probeHeaders,
                    timeout: 8,
                    maximumResponseBytes: 64 * 1_024,
                    maximumRedirects: 4,
                    redirectedHeaderFields: [
                        "Range",
                        "Referer",
                        "User-Agent"
                    ],
                    retryPolicy: .none,
                    allowsNonSuccessfulStatus: true
                )
            )
            guard (200...299).contains(response.statusCode),
                  ["http", "https"].contains(
                    response.url.scheme?.lowercased() ?? ""
                  ) else {
                return nil
            }
            let rangePolicy: PlaybackMediaSession.RangePolicy =
                response.statusCode == 206
                    || response.headers["Content-Range"]?.isEmpty == false
                ? .forward
                : .providerDefined
            return PlaybackTransportSelection(
                url: response.url.absoluteString,
                rangePolicy: rangePolicy
            )
        } catch {
            // Compatibility fallback: a bundle may return a valid signed URL
            // whose CDN rejects a one-byte probe. Let libmpv remain the
            // authoritative consumer instead of turning preparation into a
            // new playback failure.
            return nil
        }
    }

    private static func runtimeModulePath(from api: String) -> String? {
        let encodedPath = URLComponents(string: api)?.percentEncodedPath
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let encodedPath, !encodedPath.isEmpty else { return nil }
        let parts = encodedPath.split(
            separator: "/",
            omittingEmptySubsequences: true
        )
        guard parts.count >= 3,
              parts[0].lowercased() == "spider" else {
            return nil
        }
        return "/" + parts.prefix(3).joined(separator: "/")
    }

    private static func toastMessage(
        from options: [String: JSONValue]
    ) -> String? {
        for key in ["message", "msg", "text", "title"] {
            if let value = options[key]?.stringValue?.trimmingCharacters(
                in: .whitespacesAndNewlines
            ), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func isOwnedByRuntime(
        _ rawValue: String,
        baseURL: URL
    ) -> Bool {
        guard let candidate = URL(string: rawValue),
              let candidateHost = candidate.host,
              let baseHost = baseURL.host else {
            return false
        }
        return candidate.scheme?.caseInsensitiveCompare(baseURL.scheme ?? "")
                == .orderedSame
            && candidateHost.caseInsensitiveCompare(baseHost) == .orderedSame
            && candidate.port == baseURL.port
    }

    private static func serverMessage(
        from value: JSONValue,
        depth: Int = 0
    ) -> String? {
        guard depth < 4 else { return nil }
        switch value {
        case .string(let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .object(let object):
            for key in ["message", "msg", "error", "errMsg", "detail", "reason"] {
                if let value = object[key],
                   let message = serverMessage(from: value, depth: depth + 1) {
                    return message
                }
            }
            return nil
        case .array(let values):
            for value in values {
                if let message = serverMessage(from: value, depth: depth + 1) {
                    return message
                }
            }
            return nil
        case .integer(let value):
            return String(value)
        case .number(let value):
            return String(value)
        case .bool, .null:
            return nil
        }
    }

    private static func serverCode(from value: JSONValue) -> String? {
        guard case .object(let object) = value else { return nil }
        for key in ["code", "errorCode", "error_code", "errno"] {
            switch object[key] {
            case .integer(let value):
                return String(value)
            case .number(let value):
                return value.rounded() == value
                    ? String(Int64(value))
                    : String(value)
            case .string(let value):
                let trimmed = value.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                if !trimmed.isEmpty { return trimmed }
            default:
                continue
            }
        }
        return nil
    }

    private static func isExpiredQuarkShareTokenMessage(
        _ message: String
    ) -> Bool {
        CatPawAuthorizationClassifier.isExpiredShareToken(message)
    }

    private static func isAuthorizationMessage(_ message: String) -> Bool {
        let normalized = message.lowercased()
        // A share stoken is independent from the user's cloud-drive login.
        // Treating 41016 as a Cookie/login problem bypasses the refresh path
        // and sends the user to an authorization screen that cannot fix it.
        if isExpiredQuarkShareTokenMessage(normalized) {
            return false
        }
        let configurationHints = [
            "请先去配置中心", "请先到配置中心",
            "还没有配置", "未登录", "还没有登录",
            "cookie", "token", "扫码登录", "验证码登录"
        ]
        let providerHints = [
            "网盘", "夸克", "uc", "百度", "115", "123",
            "天翼", "移动", "光鸭", "迅雷", "bili",
            "阿里", "阿里云盘"
        ]
        return configurationHints.contains(where: normalized.contains)
            && providerHints.contains(where: normalized.contains)
    }

    private static func isPlaybackAuthorizationMessage(
        _ message: String,
        flag: String
    ) -> Bool {
        if isExpiredQuarkShareTokenMessage(message) { return false }
        if isAuthorizationMessage(message) { return true }
        let normalized = "\(flag) \(message)".lowercased()
        let providerHints = [
            "网盘", "夸克", "uc", "百度", "115", "123",
            "天翼", "移动", "光鸭", "迅雷",
            "阿里", "阿里云盘", "ali", "alipan"
        ]
        let credentialHints = [
            "cookie", "token", "bduss", "未登录", "请先登录", "需要登录",
            "未授权", "授权失效", "登录失效", "登录过期", "扫码登录",
            "require login", "login required", "not logged in",
            "please login", "unauthorized", "credential",
            "account unavailable"
        ]
        if credentialHints.contains(where: normalized.contains) {
            return true
        }
        // The lmentor cloud adapters may deliberately hide the credential
        // detail and return only “获取原画直链失败” with an empty URL. The play
        // source still identifies the cloud provider, so route the user to the
        // bundle's own configuration page instead of opening a 0 KB player.
        let opaqueCloudFailureHints = [
            "获取原画直链失败", "获取播放直链失败", "获取播放地址失败"
        ]
        return providerHints.contains(where: normalized.contains)
            && opaqueCloudFailureHints.contains(where: normalized.contains)
    }

    private static func isStructuredProxyAuthorizationEvent(
        options: [String: JSONValue],
        message: String
    ) -> Bool {
        let statusCode: Int?
        switch options["statusCode"] {
        case .integer(let value):
            statusCode = Int(exactly: value)
        case .number(let value) where value.rounded() == value:
            statusCode = Int(value)
        case .string(let value):
            statusCode = Int(value)
        default:
            statusCode = nil
        }
        if statusCode == 401 || statusCode == 403 {
            return true
        }
        let normalized = message
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
        let describesMissingMediaAuthorization =
            normalized.contains("无法获取下载链接")
                || normalized.contains("无法获取转码信息")
        return describesMissingMediaAuthorization
            && normalized.contains("检查授权")
    }

    private static func proxyAuthorizationMessage(
        _ message: String,
        provider: String?
    ) -> String {
        let provider = provider?.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard let provider, !provider.isEmpty else { return message }
        return L10n.string(
            "provider.cloud-proxy.error",
            fallback: "Cloud-drive proxy (%1$@): %2$@",
            provider,
            message
        )
    }

    private static func shouldAwaitLateAuthorizationMessage(
        _ message: String,
        flag: String
    ) -> Bool {
        if isPlaybackAuthorizationMessage(message, flag: flag) {
            return true
        }
        let normalized = message.lowercased()
        return normalized.contains("播放地址为空")
            || normalized.contains("empty play")
            || normalized.contains("empty url")
            || normalized.contains("loading failed")
            || normalized.contains("no playable url")
    }
}
