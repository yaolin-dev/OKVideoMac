import CryptoKit
import Foundation
import OKVideoCore

/// Stable identity for the host-visible CatPaw configuration. CatPaw's raw
/// module groups also publish listener-bound website URLs, so they are a
/// transport document rather than a semantic revision. The normalized root
/// catalogue is the App's provider contract and already carries bundle,
/// profile, module and site identities; hash that contract explicitly and
/// publish the result with the configuration.
enum NodeConfigurationSemanticIdentity {
    static let fieldName = "okNodeSemanticRevision"

    private static let runtimeProjectionKeys = Set([
        "video", "read", "comic", "music", "pan", "danmaku"
    ])

    static func revision(in data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any] else {
            return nil
        }
        if let embedded = root[fieldName] as? String,
           isSHA256(embedded) {
            return embedded.lowercased()
        }
        return try? make(from: root)
    }

    static func make(from root: [String: Any]) throws -> String {
        guard let sites = root["sites"] as? [[String: Any]],
              root["okCatPawModuleCounts"] is [String: Any],
              sites.allSatisfy({ site in
                  site["okNodeRuntime"] as? Bool == true
                      && (site["okNodeSiteIdentity"] as? String)?.isEmpty == false
              }) else {
            throw AppError.configuration("Node 配置缺少稳定的模块身份")
        }

        var semanticRoot = root
        semanticRoot.removeValue(forKey: fieldName)
        // Profile is a persistence document, including share caches written
        // during detail requests. Its byte revision is not a catalogue change.
        semanticRoot["sites"] = sites.map { site in
            var contract = site
            contract.removeValue(forKey: "okNodeProfileRevision")
            return contract
        }
        for key in runtimeProjectionKeys {
            semanticRoot.removeValue(forKey: key)
        }
        let canonical = try JSONSerialization.data(
            withJSONObject: semanticRoot,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        return SHA256.hash(data: canonical).map {
            String(format: "%02x", $0)
        }.joined()
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "0123456789abcdefABCDEF")
                .contains($0)
        }
    }
}

enum NodeDiagnosticCategory: String, Codable, Equatable, Sendable {
    case transport
    case trust
    case cache
    case runtime
    case spiderSite = "spider/site"
}

enum NodeDiagnosticSeverity: String, Codable, Equatable, Sendable {
    case debug
    case info
    case warning
    case error
}

enum NodeDiagnosticCode: String, Codable, Equatable, Sendable {
    case bundleRequest = "NODE_BUNDLE_REQUEST"
    case bundleResponse = "NODE_BUNDLE_RESPONSE"
    case transportTimeout = "NODE_TRANSPORT_TIMEOUT"
    case transportReset = "NODE_TRANSPORT_RESET"
    case transportRefused = "NODE_TRANSPORT_REFUSED"
    case transportHTTPStatus = "NODE_TRANSPORT_HTTP_STATUS"
    case transportRedirectFailed = "NODE_TRANSPORT_REDIRECT_FAILED"
    case transportUnavailable = "NODE_TRANSPORT_UNAVAILABLE"
    case trustMissingPin = "NODE_TRUST_MISSING_SHA256"
    case trustSHA256Mismatch = "NODE_TRUST_SHA256_MISMATCH"
    case trustIntegrityRejected = "NODE_TRUST_INTEGRITY_REJECTED"
    case trustHashChanged = "NODE_TRUST_HASH_CHANGED"
    case trustAccepted = "NODE_TRUST_ACCEPTED"
    case cacheMissing = "NODE_CACHE_MISSING"
    case cacheInvalidMetadata = "NODE_CACHE_INVALID_METADATA"
    case cacheCorrupt = "NODE_CACHE_CORRUPT"
    case cacheLegacyDetected = "NODE_CACHE_LEGACY_DETECTED"
    case cacheLegacyMD5Mismatch = "NODE_CACHE_LEGACY_MD5_MISMATCH"
    case cacheMigrationSucceeded = "NODE_CACHE_MIGRATION_SUCCEEDED"
    case cacheMigrationFailed = "NODE_CACHE_MIGRATION_FAILED"
    case runtimeLaunchStarted = "NODE_RUNTIME_LAUNCH_STARTED"
    case runtimeContractDetected = "NODE_RUNTIME_CONTRACT_DETECTED"
    case runtimeHostAdapterReady = "NODE_RUNTIME_HOST_ADAPTER_READY"
    case runtimeConfigurationValidated = "NODE_RUNTIME_CONFIGURATION_VALIDATED"
    case runtimeListenerObserved = "NODE_RUNTIME_LISTENER_OBSERVED"
    case runtimeCapabilityValidated = "NODE_RUNTIME_CAPABILITY_VALIDATED"
    case runtimeStartRequested = "NODE_RUNTIME_START_REQUESTED"
    case runtimeStartupJoined = "NODE_RUNTIME_STARTUP_JOINED"
    case runtimeReadinessWaiting = "NODE_RUNTIME_READINESS_WAITING"
    case runtimeLaunchFailed = "NODE_RUNTIME_LAUNCH_FAILED"
    case runtimeReady = "NODE_RUNTIME_READY"
    case runtimeHealthFailed = "NODE_RUNTIME_HEALTH_FAILED"
    case runtimeExited = "NODE_RUNTIME_EXITED"
    case runtimeRestartScheduled = "NODE_RUNTIME_RESTART_SCHEDULED"
    case runtimeRestartExhausted = "NODE_RUNTIME_RESTART_EXHAUSTED"
    case runtimeEndpointInvalidated = "NODE_RUNTIME_ENDPOINT_INVALIDATED"
    case runtimeHomepageReloadRequested = "NODE_RUNTIME_HOMEPAGE_RELOAD_REQUESTED"
    case runtimeUnavailable = "NODE_RUNTIME_UNAVAILABLE"
    case spiderRequestFailed = "NODE_SPIDER_REQUEST_FAILED"
    case spiderOutput = "NODE_SPIDER_OUTPUT"
}

/// Shares one unstructured startup operation across independent callers.
/// Cancelling a waiter only resumes that waiter; the shared operation remains
/// alive until it completes or the runtime owner explicitly tears it down.
actor SharedNodeRuntimeStartup<Value: Sendable> {
    private struct Session {
        let id: UUID
        let task: Task<Value, Error>
        var waiters: [UUID: CheckedContinuation<Value, Error>] = [:]
    }

    private enum State {
        case running(Session)
        case completed(UUID, Result<Value, Error>)
    }

    private var state: State?

    func run(
        sessionID: UUID,
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if case .running(var session) = state {
                    guard session.id == sessionID else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    session.waiters[waiterID] = continuation
                    state = .running(session)
                    return
                }
                if case .completed(let completedID, let result) = state,
                   completedID == sessionID {
                    continuation.resume(with: result)
                    return
                }

                let task = Task {
                    try await operation()
                }
                state = .running(Session(
                    id: sessionID,
                    task: task,
                    waiters: [waiterID: continuation]
                ))
                Task { [weak self] in
                    let result: Result<Value, Error>
                    do {
                        result = .success(try await task.value)
                    } catch {
                        result = .failure(error)
                    }
                    await self?.complete(sessionID: sessionID, result: result)
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiterID) }
        }
    }

    func cancel() {
        guard case .running(let session) = state else {
            state = nil
            return
        }
        state = nil
        session.task.cancel()
        for continuation in session.waiters.values {
            continuation.resume(throwing: CancellationError())
        }
    }

    private func cancelWaiter(_ waiterID: UUID) {
        guard case .running(var session) = state,
              let continuation = session.waiters.removeValue(forKey: waiterID)
        else { return }
        state = .running(session)
        continuation.resume(throwing: CancellationError())
    }

    private func complete(
        sessionID: UUID,
        result: Result<Value, Error>
    ) {
        guard case .running(let session) = state,
              session.id == sessionID else { return }
        state = .completed(sessionID, result)
        for continuation in session.waiters.values {
            continuation.resume(with: result)
        }
    }
}

enum NodeTrustDiagnosticState: String, Codable, Equatable, Sendable {
    case httpsTransport
    case publisherPinned
    case legacyTOFU
    case untrusted
    case hashChanged
}

struct NodeRedirectDiagnostic: Codable, Equatable, Sendable {
    let statusCode: Int
    let sourceURL: String
    let destinationURL: String
    let crossedScheme: Bool
    let crossedHost: Bool
    let downgradedHTTPS: Bool

    init(_ hop: HTTPRedirectHop) {
        statusCode = hop.statusCode
        sourceURL = LogRedactor.url(hop.sourceURL)
        destinationURL = LogRedactor.url(hop.destinationURL)
        crossedScheme = hop.crossesScheme
        crossedHost = hop.crossesHost
        downgradedHTTPS = hop.downgradesHTTPS
    }
}

struct NodeDiagnosticEvent: Codable, Equatable, Sendable {
    let timestamp: Date
    let category: NodeDiagnosticCategory
    let severity: NodeDiagnosticSeverity
    let code: NodeDiagnosticCode
    let message: String
    let sourceID: String?
    let siteKey: String?
    let operation: String?
    let cacheKey: String?
    let originalURL: String?
    let finalURL: String?
    let redirects: [NodeRedirectDiagnostic]
    let httpStatus: Int?
    let contentType: String?
    let contentLength: Int?
    let durationMilliseconds: Int?
    let downgradedHTTPS: Bool?
    let crossedScheme: Bool?
    let crossedHost: Bool?
    let trustState: NodeTrustDiagnosticState?
    let nodePID: Int32?
    let localPort: Int?

    init(
        timestamp: Date = Date(),
        category: NodeDiagnosticCategory,
        severity: NodeDiagnosticSeverity,
        code: NodeDiagnosticCode,
        message: String,
        sourceID: String? = nil,
        siteKey: String? = nil,
        operation: String? = nil,
        cacheKey: String? = nil,
        originalURL: URL? = nil,
        finalURL: URL? = nil,
        responseDiagnostics: HTTPResponseDiagnostics? = nil,
        httpStatus: Int? = nil,
        contentType: String? = nil,
        contentLength: Int? = nil,
        trustState: NodeTrustDiagnosticState? = nil,
        nodePID: Int32? = nil,
        localPort: Int? = nil
    ) {
        self.timestamp = timestamp
        self.category = category
        self.severity = severity
        self.code = code
        self.message = LogRedactor.text(message)
        self.sourceID = sourceID.map(LogRedactor.text)
        self.siteKey = siteKey.map(LogRedactor.text)
        self.operation = operation.map(LogRedactor.text)
        self.cacheKey = cacheKey
        let diagnostics = responseDiagnostics
        self.originalURL = (diagnostics?.originalURL ?? originalURL).map(LogRedactor.url)
        self.finalURL = (diagnostics?.finalURL ?? finalURL).map(LogRedactor.url)
        redirects = diagnostics?.redirects.map(NodeRedirectDiagnostic.init) ?? []
        self.httpStatus = diagnostics?.statusCode ?? httpStatus
        self.contentType = (diagnostics?.contentType ?? contentType).map(LogRedactor.text)
        self.contentLength = diagnostics?.contentLength ?? contentLength
        durationMilliseconds = diagnostics.map { Int(($0.duration * 1_000).rounded()) }
        downgradedHTTPS = diagnostics?.redirectedFromHTTPSIntoHTTP
        crossedScheme = diagnostics?.crossedScheme
        crossedHost = diagnostics?.crossedHost
        self.trustState = trustState
        self.nodePID = nodePID
        self.localPort = localPort
    }
}

struct NodeDiagnosticClassification: Equatable, Sendable {
    let category: NodeDiagnosticCategory
    let code: NodeDiagnosticCode
}

enum NodeDiagnosticContext: Equatable, Sendable {
    case bundleTransport
    case runtime
    case spiderSite
}

enum NodeDiagnosticClassifier {
    static func classify(
        _ error: Error,
        context: NodeDiagnosticContext
    ) -> NodeDiagnosticClassification {
        if let nodeError = error as? NodeBundleRuntimeError {
            return nodeError.diagnosticClassification
        }
        if context == .spiderSite {
            return NodeDiagnosticClassification(
                category: .spiderSite,
                code: .spiderRequestFailed
            )
        }
        if let httpError = error as? HTTPClientError {
            switch httpError {
            case .timeout:
                return .init(category: .transport, code: .transportTimeout)
            case .statusCode:
                return .init(category: .transport, code: .transportHTTPStatus)
            case .tooManyRedirects:
                return .init(category: .transport, code: .transportRedirectFailed)
            case .transport(let message):
                let lowercased = message.lowercased()
                if lowercased.contains("econnreset")
                    || lowercased.contains("connection reset") {
                    return .init(category: .transport, code: .transportReset)
                }
                if lowercased.contains("refused") || lowercased.contains("econnrefused") {
                    return .init(category: .transport, code: .transportRefused)
                }
                return .init(category: .transport, code: .transportUnavailable)
            default:
                return .init(category: .transport, code: .transportUnavailable)
            }
        }
        return NodeDiagnosticClassification(
            category: context == .runtime ? .runtime : .transport,
            code: context == .runtime ? .runtimeUnavailable : .transportUnavailable
        )
    }
}

final class NodeDiagnosticLogWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let logURL: URL
    private let maximumBytes: Int
    private let retainedFileCount: Int
    private var handle: FileHandle?
    private var pendingNodeOutput = Data()

    init(logURL: URL, maximumBytes: Int, retainedFileCount: Int) {
        self.logURL = logURL
        self.maximumBytes = max(1_024, maximumBytes)
        self.retainedFileCount = max(1, retainedFileCount)
        prepareFileIfPossible()
    }

    func write(_ event: NodeDiagnosticEvent) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(event) else { return }
        data.append(0x0A)
        append(data)
    }

    func writeNodeOutput(_ data: Data) {
        lock.lock()
        pendingNodeOutput.append(data)
        var lines: [Data] = []
        while let newline = pendingNodeOutput.firstIndex(of: 0x0A) {
            lines.append(pendingNodeOutput.prefix(upTo: newline))
            pendingNodeOutput.removeSubrange(...newline)
        }
        lock.unlock()
        for line in lines {
            writeNodeLine(line)
        }
    }

    func flushNodeOutput() {
        lock.lock()
        let remaining = pendingNodeOutput
        pendingNodeOutput.removeAll(keepingCapacity: false)
        lock.unlock()
        if !remaining.isEmpty { writeNodeLine(remaining) }
    }

    func close() {
        flushNodeOutput()
        lock.lock()
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
        lock.unlock()
    }

    private func writeNodeLine(_ data: Data) {
        let raw = String(decoding: data, as: UTF8.self)
        let sanitized = String(
            Self.sanitizedNodeOutput(raw).prefix(64 * 1_024)
        )
        write(
            NodeDiagnosticEvent(
                category: .spiderSite,
                severity: .info,
                code: .spiderOutput,
                message: sanitized
            )
        )
    }

    /// Runtime proxy URLs may carry an opaque, encoded request context in a
    /// query item whose name is chosen by the third-party bundle. Generic log
    /// redaction cannot safely enumerate those names, so diagnostic output
    /// retains the proxy route while dropping its entire query capability.
    private static func sanitizedNodeOutput(_ raw: String) -> String {
        LogRedactor.text(redactingRuntimeProxyQueries(in: raw))
    }

    private static func redactingRuntimeProxyQueries(in text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?i)(/proxy/[^?\s<>\"']+)\?[^\s<>\"']+"#
        ) else {
            return text
        }
        return regex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: "$1?<redacted>"
        )
    }

    private func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard ensureHandle(), let handle else { return }
        let currentSize = (try? handle.offset()) ?? 0
        if currentSize > 0, currentSize + UInt64(data.count) > UInt64(maximumBytes) {
            rotateLocked()
        }
        guard ensureHandle(), let activeHandle = self.handle else { return }
        try? activeHandle.write(contentsOf: data)
    }

    private func prepareFileIfPossible() {
        lock.lock()
        defer { lock.unlock() }
        let directory = logURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
        purgeLegacyUnsanitizedLogsIfNeeded(in: directory)
        _ = ensureHandle()
    }

    private func purgeLegacyUnsanitizedLogsIfNeeded(in directory: URL) {
        let marker = directory.appendingPathComponent("diagnostics-v2.marker")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        let manager = FileManager.default
        try? manager.removeItem(at: logURL)
        for index in 1...retainedFileCount {
            try? manager.removeItem(at: rotatedURL(index))
        }
        _ = manager.createFile(
            atPath: marker.path,
            contents: Data("sanitized-jsonl\n".utf8),
            attributes: [.posixPermissions: 0o600]
        )
        try? manager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: marker.path
        )
    }

    @discardableResult
    private func ensureHandle() -> Bool {
        if handle != nil { return true }
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(
                atPath: logURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            )
        }
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: logURL.path
        )
        guard let opened = try? FileHandle(forWritingTo: logURL) else { return false }
        _ = try? opened.seekToEnd()
        handle = opened
        return true
    }

    private func rotateLocked() {
        try? handle?.close()
        handle = nil
        let manager = FileManager.default
        let oldest = rotatedURL(retainedFileCount)
        try? manager.removeItem(at: oldest)
        if retainedFileCount > 1 {
            for index in stride(from: retainedFileCount - 1, through: 1, by: -1) {
                let source = rotatedURL(index)
                let destination = rotatedURL(index + 1)
                if manager.fileExists(atPath: source.path) {
                    try? manager.moveItem(at: source, to: destination)
                }
            }
        }
        if manager.fileExists(atPath: logURL.path) {
            try? manager.moveItem(at: logURL, to: rotatedURL(1))
        }
        _ = ensureHandle()
    }

    private func rotatedURL(_ index: Int) -> URL {
        URL(fileURLWithPath: logURL.path + ".\(index)")
    }
}

final class NodePortCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var capturedPort: Int?

    var port: Int? {
        lock.lock()
        defer { lock.unlock() }
        return capturedPort
    }

    func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        if buffer.count > 256 * 1_024 {
            buffer = Data(buffer.suffix(256 * 1_024))
        }
        let text = String(decoding: buffer, as: UTF8.self)
        let pattern = #"http://127\.0\.0\.1:(\d+)"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.matches(
                in: text,
                range: NSRange(text.startIndex..., in: text)
              ).last,
              let range = Range(match.range(at: 1), in: text) else { return }
        capturedPort = Int(text[range])
    }
}

enum NodeBundleRuntimeError: Error, Equatable, LocalizedError {
    case downloadFailed(resource: String, detail: String)
    case missingTrustedSHA256(finalURL: URL)
    case sha256Mismatch(expected: String, actual: String, finalURL: URL)
    case integrityRejected(String)
    case legacyCacheUnavailable(String)
    case legacyMD5Mismatch(expected: String, actual: String)
    case legacyMigrationFailed(String)
    case invalidCacheMetadata(String)
    case bundledNodeMissing
    case invalidNodeEnvironment(String)
    case nodeLaunchFailed(String)
    case nodeExitedUnexpectedly(String)
    case endpointUnavailable(String)
    case unsupportedHostContract
    case configurationContractInvalid
    case companionConfigurationSyntaxUnsupported
    case hostCapabilityUnavailable
    case portAllocationFailed
    case loopbackEnforcementFailed
    case contractBReadinessFailed

    var errorDescription: String? {
        switch self {
        case .downloadFailed(let resource, let detail):
            return "Node \(resource)下载失败：\(detail)"
        case .missingTrustedSHA256(let finalURL):
            return "安全拒绝：HTTP Node 可执行 bundle 缺少可信 SHA-256（最终地址：\(LogRedactor.url(finalURL))）"
        case .sha256Mismatch(let expected, let actual, let finalURL):
            return "安全拒绝：Node bundle SHA-256 不匹配（最终地址：\(LogRedactor.url(finalURL))，期望 \(expected)，实际 \(actual)）"
        case .integrityRejected(let detail):
            return "安全拒绝：Node bundle 完整性校验失败：\(detail)"
        case .legacyCacheUnavailable(let detail):
            return "Node bundle 下载失败，且没有可迁移的离线旧缓存：\(detail)"
        case .legacyMD5Mismatch(let expected, let actual):
            return "安全拒绝：旧缓存 MD5 不匹配（期望 \(expected)，实际 \(actual)）"
        case .legacyMigrationFailed(let detail):
            return "Node 旧缓存迁移失败：\(detail)"
        case .invalidCacheMetadata(let detail):
            return "安全拒绝：Node 缓存元数据无效：\(detail)"
        case .bundledNodeMissing:
            return "内置 Node 缺失：应用包中没有可执行的 NodeRuntime/node，请重新安装 Release 版本"
        case .invalidNodeEnvironment(let detail):
            return "Node 运行环境不满足安全要求：\(detail)"
        case .nodeLaunchFailed(let detail):
            return "内置 Node 启动失败：\(detail)"
        case .nodeExitedUnexpectedly(let detail):
            return "Node 运行进程意外退出：\(detail)"
        case .endpointUnavailable(let detail):
            return "Node 服务端点不可用：\(detail)"
        case .unsupportedHostContract:
            return "Node 运行协议不受支持"
        case .configurationContractInvalid:
            return "Node 配置不是安全的 JSON 对象，或超出大小/深度限制"
        case .companionConfigurationSyntaxUnsupported:
            return "Node 配套 index.config.js 包含不受支持的语法；仅允许静态 JSON 兼容对象"
        case .hostCapabilityUnavailable:
            return "Node 宿主能力初始化失败"
        case .portAllocationFailed:
            return "Node 本地服务端口分配失败"
        case .loopbackEnforcementFailed:
            return "Node 本地服务未通过回环地址安全校验"
        case .contractBReadinessFailed:
            return "Node 本地服务能力校验失败"
        }
    }

    var allowsCachedFallback: Bool {
        switch self {
        case .downloadFailed, .missingTrustedSHA256:
            // Never execute the just-downloaded unpinned HTTP bytes. A
            // pre-existing cache may still be used after its own MD5/SHA-256
            // validation (including one-time legacy TOFU migration).
            return true
        default:
            return false
        }
    }

    var diagnosticClassification: NodeDiagnosticClassification {
        switch self {
        case .downloadFailed:
            return .init(category: .transport, code: .transportUnavailable)
        case .missingTrustedSHA256:
            return .init(category: .trust, code: .trustMissingPin)
        case .sha256Mismatch:
            return .init(category: .trust, code: .trustSHA256Mismatch)
        case .integrityRejected:
            return .init(category: .trust, code: .trustIntegrityRejected)
        case .legacyCacheUnavailable:
            return .init(category: .cache, code: .cacheMissing)
        case .legacyMD5Mismatch:
            return .init(category: .cache, code: .cacheLegacyMD5Mismatch)
        case .legacyMigrationFailed:
            return .init(category: .cache, code: .cacheMigrationFailed)
        case .invalidCacheMetadata:
            return .init(category: .cache, code: .cacheInvalidMetadata)
        case .bundledNodeMissing, .invalidNodeEnvironment, .nodeLaunchFailed,
             .unsupportedHostContract, .configurationContractInvalid,
             .companionConfigurationSyntaxUnsupported,
             .hostCapabilityUnavailable, .portAllocationFailed,
             .loopbackEnforcementFailed, .contractBReadinessFailed:
            return .init(category: .runtime, code: .runtimeLaunchFailed)
        case .nodeExitedUnexpectedly:
            return .init(category: .runtime, code: .runtimeExited)
        case .endpointUnavailable:
            return .init(category: .runtime, code: .runtimeUnavailable)
        }
    }
}

enum DASHRuntimeCompatibility {
    static let moduleSHA256 = "17025171585c027c1efb94b2dde55cc1fb2d5c2c121a2eb60c42610173c937dd"
}

struct NodeBundleDeterministicPatch: Equatable, Sendable {
    static let quarkLifecycleV3 = NodeBundleDeterministicPatch(
        identifier: "catpaw-quark-lifecycle-v3",
        requestedChecksumURL: URL(
            string: "https://raw.githubusercontent.com/Darklessing/catvod/refs/heads/main/douer/index.js.md5"
        )!,
        immutableChecksumURL: URL(
            string: "https://raw.githubusercontent.com/Darklessing/catvod/c47d135469d4a32a4178531ce1b8f4e2e936f0b8/douer/index.js.md5"
        )!,
        immutableScriptURL: URL(
            string: "https://raw.githubusercontent.com/Darklessing/catvod/c47d135469d4a32a4178531ce1b8f4e2e936f0b8/douer/index.js"
        )!,
        inputSHA256: "0ad3ed101dc961e6d73b758a5089ac1e10a12d27666468436e1fff2e39df01cc",
        outputSHA256: "3cbc0e9576270e077974769d05fd322aac318faead78188d08ec27bc3242e0d1",
        patchResourceName: "catpaw-quark-lifecycle.patch",
        patchResourceSHA256: "40e440be69398eed52f998b1293ece798841f8cc2193b28b60cfc083b8744466",
        moduleResourceName: "catpaw-quark-transfer-lifecycle",
        moduleResourceSHA256: "92673dc877eadb0881bb5e4c2f4988ce7a2493bcc088f59c05ce813221c05e70",
        rangeResourceName: "catpaw-range-stream",
        rangeResourceSHA256: "0b3aab09fe1cb9e4bbd86110ad2c74bad70b5ace55dd13597c1563dcd453b8d7",
        legacyCacheKeys: [
            // Sealed v3 cache may be upgraded offline after validating both
            // the complete old artifact and the immutable source prefix.
            "6a43d24782ca295bd08fc260efd50ba4da0ddf35ca74f0585f66362393541ca4",
            // Cache identity of the formerly unpinned refs/heads/main URL.
            // Migration still requires the exact fixed input SHA before the
            // patch is applied; an updated main cache is rejected.
            "28bb4a27df65c977b31ca64b04eb6effe82958b245ed7900f151dcf2c1d3a110"
        ]
    )

    let identifier: String
    let requestedChecksumURL: URL
    let immutableChecksumURL: URL
    let immutableScriptURL: URL
    let inputSHA256: String
    let outputSHA256: String
    let patchResourceName: String
    let patchResourceSHA256: String
    let moduleResourceName: String
    let moduleResourceSHA256: String
    let rangeResourceName: String
    let rangeResourceSHA256: String
    let legacyCacheKeys: [String]

    static func matching(_ checksumURL: URL) -> Self? {
        let normalized = checksumURL.absoluteString
        return normalized == quarkLifecycleV3.requestedChecksumURL.absoluteString
            ? quarkLifecycleV3
            : nil
    }
}

struct NodeBundleSourceDescriptor: Equatable, Sendable {
    static let checksumSuffix = ".js.md5"

    let originalURL: URL
    let checksumURL: URL
    let scriptURL: URL
    let authorizationHeader: String?
    let sourceID: String?
    let declaredVersion: String?
    let expectedInputSHA256: String?
    let expectedSHA256: String?
    let deterministicPatch: NodeBundleDeterministicPatch?
    let pinIdentity: String
    let cacheKey: String
    let legacyCacheKey: String
    let fallbackCacheKeys: [String]

    var companionConfigurationScriptURL: URL? {
        Self.companionConfigurationURL(for: scriptURL, checksum: false)
    }

    var companionConfigurationChecksumURL: URL? {
        Self.companionConfigurationURL(for: scriptURL, checksum: true)
    }

    var manifestURL: URL? {
        guard var components = URLComponents(url: scriptURL, resolvingAgainstBaseURL: false),
              components.percentEncodedPath.lowercased().hasSuffix(".js") else { return nil }
        components.percentEncodedPath = String(components.percentEncodedPath.dropLast(3)) + ".manifest.json"
        return components.url
    }

    static func supports(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return false
        }
        return url.path.lowercased().hasSuffix(checksumSuffix)
    }

    init(url: URL) throws {
        guard Self.supports(url),
              var components = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
              ) else {
            throw AppError.configuration(
                "Node 资源地址必须以 .js.md5 结尾"
            )
        }
        let username = components.user
        let password = components.password
        guard (username == nil) == (password == nil) else {
            throw AppError.configuration("Node 资源地址的账号和密码必须同时提供")
        }

        let fragmentValues = Self.fragmentValues(components.fragment)
        let expectedSHA256 = fragmentValues["sha256"]?.lowercased()
        if let expectedSHA256,
           expectedSHA256.range(
            of: "^[0-9a-f]{64}$",
            options: .regularExpression
           ) == nil {
            throw AppError.configuration(
                "Node 资源 URL fragment 中的 sha256 必须是 64 位十六进制"
            )
        }
        let requestedSourceID = Self.nonEmptyFragmentValue(fragmentValues["source"])
        let requestedVersion = Self.nonEmptyFragmentValue(fragmentValues["version"])
        components.fragment = nil

        // Credentials must never travel over cleartext HTTP. Existing source
        // lists commonly publish an http:// URL even though the same host has
        // HTTPS enabled, so authenticated Node bundles are upgraded here.
        if components.scheme?.lowercased() == "http", username != nil {
            components.scheme = "https"
        }
        components.user = nil
        components.password = nil
        guard let requestedChecksumURL = components.url else {
            throw AppError.configuration("Node 资源校验地址无效")
        }

        let authorizationHeader: String?
        if let username, let password {
            authorizationHeader = "Basic "
                + Data("\(username):\(password)".utf8).base64EncodedString()
        } else {
            authorizationHeader = nil
        }

        let deterministicPatch = NodeBundleDeterministicPatch.matching(
            requestedChecksumURL
        )
        if let deterministicPatch,
           let expectedSHA256,
           expectedSHA256 != deterministicPatch.inputSHA256 {
            throw AppError.configuration(
                "CatPaw 固定输入的显式 SHA-256 与当前发布版本不一致"
            )
        }

        let checksumURL: URL
        let scriptURL: URL
        let sourceID: String?
        let declaredVersion: String?
        let expectedInputSHA256: String?
        let executionSHA256: String?
        if let deterministicPatch {
            checksumURL = deterministicPatch.immutableChecksumURL
            scriptURL = deterministicPatch.immutableScriptURL
            sourceID = requestedSourceID ?? "darklessing-catvod"
            declaredVersion = requestedVersion ?? deterministicPatch.identifier
            expectedInputSHA256 = deterministicPatch.inputSHA256
            executionSHA256 = deterministicPatch.outputSHA256
        } else {
            let checksumPath = components.percentEncodedPath
            guard checksumPath.lowercased().hasSuffix(".md5") else {
                throw AppError.configuration("Node 资源校验地址缺少 .md5 后缀")
            }
            components.percentEncodedPath = String(checksumPath.dropLast(4))
            guard let resolvedScriptURL = components.url else {
                throw AppError.configuration("Node 资源脚本地址无效")
            }
            checksumURL = requestedChecksumURL
            scriptURL = resolvedScriptURL
            sourceID = requestedSourceID
            declaredVersion = requestedVersion
            expectedInputSHA256 = expectedSHA256
            executionSHA256 = expectedSHA256
        }

        self.originalURL = url
        self.checksumURL = checksumURL
        self.scriptURL = scriptURL
        self.authorizationHeader = authorizationHeader
        self.sourceID = sourceID
        self.declaredVersion = declaredVersion
        self.expectedInputSHA256 = expectedInputSHA256
        self.expectedSHA256 = executionSHA256
        self.deterministicPatch = deterministicPatch
        pinIdentity = [
            "request=\(checksumURL.absoluteString)",
            "source=\(sourceID ?? "-")",
            "version=\(declaredVersion ?? "-")"
        ].joined(separator: "\n")
        cacheKey = Self.sha256Hex(
            Data(
                ([
                    pinIdentity,
                    "pin=\(executionSHA256 ?? "-")",
                    "authorization=\(authorizationHeader ?? "-")"
                ].joined(separator: "\n"))
                    .utf8
            )
        )
        legacyCacheKey = Self.sha256Hex(
            Data(
                (checksumURL.absoluteString + "\n" + (authorizationHeader ?? ""))
                    .utf8
            )
        )
        fallbackCacheKeys = deterministicPatch?.legacyCacheKeys ?? []
    }

    private static func fragmentValues(_ fragment: String?) -> [String: String] {
        guard let fragment, !fragment.isEmpty else { return [:] }
        var parser = URLComponents()
        parser.percentEncodedQuery = fragment
        return (parser.queryItems ?? []).reduce(into: [:]) { values, item in
            guard let value = item.value else { return }
            values[item.name.lowercased()] = value
        }
    }

    private static func nonEmptyFragmentValue(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func companionConfigurationURL(
        for scriptURL: URL,
        checksum: Bool
    ) -> URL? {
        guard var components = URLComponents(
            url: scriptURL,
            resolvingAgainstBaseURL: false
        ) else { return nil }
        let path = components.percentEncodedPath
        guard path.lowercased().hasSuffix(".js") else { return nil }
        components.percentEncodedPath = String(path.dropLast(3))
            + ".config.js"
            + (checksum ? ".md5" : "")
        return components.url
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct NodeRuntimeProfileNamespace: Equatable, Sendable {
    let configurationIdentity: String
    let sourceIdentity: String
    let publisherIdentity: String
    let storageKey: String
    let networkContext: ConfigurationRequestContext?

    init(
        configurationID: UUID?,
        descriptor: NodeBundleSourceDescriptor,
        networkContext: ConfigurationRequestContext? = nil
    ) {
        self.networkContext = networkContext
        configurationIdentity = configurationID?.uuidString.lowercased()
            ?? "unassigned"
        sourceIdentity = descriptor.checksumURL.absoluteString
        publisherIdentity = descriptor.sourceID?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).nonEmptyProfileValue ?? Self.originIdentity(for: descriptor.checksumURL)
        storageKey = Self.sha256Hex(
            Data(
                [
                    configurationIdentity,
                    sourceIdentity,
                    publisherIdentity
                ]
                    .joined(separator: "\u{0}")
                    .utf8
            )
        )
    }

    static func originIdentityForMigration(sourceURLString: String?) -> String {
        guard let sourceURLString, let url = URL(string: sourceURLString) else {
            return "unknown-publisher"
        }
        return originIdentity(for: url)
    }

    private static func originIdentity(for url: URL) -> String {
        var components = URLComponents()
        components.scheme = url.scheme?.lowercased()
        components.host = url.host?.lowercased()
        components.port = url.port
        return components.string ?? url.host?.lowercased() ?? "unknown-publisher"
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private extension String {
    var nonEmptyProfileValue: String? {
        isEmpty ? nil : self
    }
}

enum NodeBundleTrustState: String, Codable, Equatable, Sendable {
    case httpsTransport
    case publisherSHA256
    case legacyTOFU
}

private extension NodeBundleTrustState {
    var diagnosticState: NodeTrustDiagnosticState {
        switch self {
        case .httpsTransport: return .httpsTransport
        case .publisherSHA256: return .publisherPinned
        case .legacyTOFU: return .legacyTOFU
        }
    }
}

enum NodeRuntimeStatus: Equatable, Sendable {
    case stopped
    case starting
    case running(URL)
    case restarting(attempt: Int, reason: String)
    case failed(String)
}

struct NodeRuntimePlaybackLease: Equatable, Sendable {
    fileprivate let id: UUID
    fileprivate let processGeneration: UUID
}

enum NodeTransferLifecycleStatus: String, Codable, Equatable, Sendable {
    case leased
    case cleaned
    case alreadyMissing
    case stillInUse
    case retryScheduled
    case permanentFailure
    case receiptNotFound
    case accountUnavailable
}

struct NodeTransferLifecycleResult: Codable, Equatable, Sendable {
    let status: NodeTransferLifecycleStatus
    let receiptID: UUID?
}

enum NodeTransferCleanupReason: String, Sendable {
    case staleGeneration
    case resolutionFailed
    case playerLoadFailed
    case mediaReleased
    case playerClosed
    case appShutdown
}

enum NodeRuntimePlaybackLeasePolicy {
    static func owns(
        _ mediaSession: PlaybackMediaSession,
        serviceBaseURL: URL
    ) -> Bool {
        guard mediaSession.transport == .providerLoopback,
              mediaSession.resourceReference.providerKind
                .hasPrefix("node-http-spider"),
              let mediaURL = URL(string: mediaSession.mediaURL),
              mediaURL.scheme?.lowercased() == serviceBaseURL.scheme?.lowercased(),
              mediaURL.port == serviceBaseURL.port,
              ["127.0.0.1", "localhost", "::1"].contains(
                  mediaURL.host?.lowercased() ?? ""
              ),
              ["127.0.0.1", "localhost", "::1"].contains(
                  serviceBaseURL.host?.lowercased() ?? ""
              ) else {
            return false
        }
        return mediaURL.path.hasPrefix("/spider/")
            || mediaURL.path.hasPrefix("/proxy/")
            || mediaURL.path.hasPrefix("/__okvideo/baidu-media/")
    }
}

enum NodeBundleStartupStrategy: Equatable, Sendable {
    /// Preserve the update-oriented behavior used by explicit imports: try the
    /// publisher first, then fall back to the validated on-disk bundle.
    case remoteFirst

    /// Never wait for publisher I/O. This is used when restoring a previously
    /// imported configuration so its validated cache can become useful
    /// immediately; a separate background refresh revalidates the publisher.
    case cacheOnly
}

enum NodeRuntimeStartupPreemptionPolicy {
    static func shouldPreempt(
        current: NodeBundleStartupStrategy?,
        incoming: NodeBundleStartupStrategy
    ) -> Bool {
        incoming == .cacheOnly && current == .remoteFirst
    }
}

struct NodeBundleCacheSnapshot: Equatable, Sendable {
    let cacheKey: String
    let sha256: String
    let trustState: NodeBundleTrustState
}

struct NodeProfileRevisionSnapshot: Equatable, Sendable {
    let storageKey: String
    let revision: String
}

enum CatPawModuleKind: String, CaseIterable, Codable, Sendable {
    case video
    case read
    case comic
    case music
    case pan

    var localizedName: String {
        switch self {
        case .video:
            return L10n.string("node.module-kind.video", fallback: "Video")
        case .read:
            return L10n.string("node.module-kind.read", fallback: "Reading")
        case .comic:
            return L10n.string("node.module-kind.comic", fallback: "Comics")
        case .music:
            return L10n.string("node.module-kind.music", fallback: "Music")
        case .pan:
            return L10n.string("node.module-kind.pan", fallback: "Cloud Drive")
        }
    }
}

struct CatPawModuleDescriptor: Equatable, Sendable {
    let moduleKind: CatPawModuleKind
    let siteKey: String
    let displayName: String
    let spiderType: Int
    let apiPath: String
    let enabled: Bool
    let searchable: Int?
    let capabilities: Set<String>
    let metadata: JSONValue
}

enum CatPawModuleCatalog {
    static func descriptors(in root: [String: Any]) -> [CatPawModuleDescriptor] {
        CatPawModuleKind.allCases.flatMap { kind in
            rawSites(in: root, kind: kind).compactMap { raw in
                descriptor(from: raw, kind: kind)
            }
        }
    }

    private static func rawSites(
        in root: [String: Any],
        kind: CatPawModuleKind
    ) -> [[String: Any]] {
        if kind == .video, let sites = siteArray(root["sites"]) {
            return sites
        }
        guard let module = root[kind.rawValue] as? [String: Any] else {
            return []
        }
        return siteArray(module["sites"]) ?? []
    }

    private static func siteArray(_ value: Any?) -> [[String: Any]]? {
        if let sites = value as? [[String: Any]] { return sites }
        if let container = value as? [String: Any] {
            if let sites = container["list"] as? [[String: Any]] {
                return sites
            }
            if let sites = container["sites"] as? [[String: Any]] {
                return sites
            }
        }
        return nil
    }

    private static func descriptor(
        from raw: [String: Any],
        kind: CatPawModuleKind
    ) -> CatPawModuleDescriptor? {
        let key = string(raw["key"] ?? raw["id"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        let displayName = string(raw["name"] ?? raw["title"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let capabilities = stringArray(
            raw["capabilities"] ?? raw["okNodeCapabilities"]
        )
        let metadata = (try? JSONSerialization.data(
            withJSONObject: raw,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
            ?? .object([:])
        return CatPawModuleDescriptor(
            moduleKind: kind,
            siteKey: key,
            displayName: displayName.isEmpty ? key : displayName,
            spiderType: integer(raw["type"]) ?? defaultType(for: kind),
            apiPath: FongMiNodeRoute.catalogAPI(string(raw["api"]), key: key,
                type: integer(raw["type"]) ?? defaultType(for: kind)),
            enabled: boolean(raw["enable"] ?? raw["enabled"]) ?? true,
            searchable: integer(raw["searchable"]),
            capabilities: Set(capabilities),
            metadata: metadata
        )
    }

    private static func defaultType(for kind: CatPawModuleKind) -> Int {
        switch kind {
        case .video: return 3
        case .read: return 10
        case .comic: return 20
        case .music: return 30
        case .pan: return 40
        }
    }

    private static func string(_ value: Any?) -> String {
        value as? String ?? ""
    }

    private static func integer(_ value: Any?) -> Int? {
        if let value = value as? NSNumber { return value.intValue }
        if let value = value as? String { return Int(value) }
        return nil
    }

    private static func boolean(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        if let value = value as? String {
            switch value.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        }
        return nil
    }

    private static func stringArray(_ value: Any?) -> [String] {
        if let values = value as? [String] { return values }
        if let value = value as? String { return [value] }
        return []
    }
}

private enum NodeSourceRequestScope {
    @TaskLocal static var context: ConfigurationRequestContext?
}

actor NodeBundleRuntimeService {
    private struct CompanionConfiguration: Sendable {
        let sourceData: Data
        let data: Data
        let md5: String
        let sha256: String
        let finalChecksumURL: URL
        let finalScriptURL: URL
    }

    private struct CachedBundle: Sendable {
        let sourceID: String?
        let cacheKey: String
        let scriptURL: URL
        let md5: String
        let sha256: String
        let expectedSHA256: String?
        let finalChecksumURL: URL
        let finalScriptURL: URL
        let runtimeDirectory: URL
        let trustState: NodeBundleTrustState
        let configurationData: Data?
        let deterministicPatch: NodeBundleDeterministicPatch?
        let signingFingerprint: String?
        let secondarySHA256: String?
    }

    private enum StartupSource: Sendable {
        case descriptor(NodeBundleSourceDescriptor, NodeRuntimeProfileNamespace)
        case cached(CachedBundle, NodeRuntimeProfileNamespace)

        var cacheKey: String {
            switch self {
            case .descriptor(let descriptor, _): descriptor.cacheKey
            case .cached(let bundle, _): bundle.cacheKey
            }
        }

        var profileNamespace: NodeRuntimeProfileNamespace {
            switch self {
            case .descriptor(_, let namespace), .cached(_, let namespace):
                return namespace
            }
        }
    }

    struct CacheMetadata: Codable, Equatable {
        let pinIdentity: String
        let finalChecksumURL: URL
        let finalScriptURL: URL
        let md5: String
        let sha256: String
        let trustState: NodeBundleTrustState?
        let configurationMD5: String?
        let configurationSHA256: String?
        let finalConfigurationChecksumURL: URL?
        let finalConfigurationScriptURL: URL?
        let signature: FongMiNodeSignature?
        let secondarySHA256: String?

        init(
            pinIdentity: String,
            finalChecksumURL: URL,
            finalScriptURL: URL,
            md5: String,
            sha256: String,
            trustState: NodeBundleTrustState?,
            configurationMD5: String? = nil,
            configurationSHA256: String? = nil,
            finalConfigurationChecksumURL: URL? = nil,
            finalConfigurationScriptURL: URL? = nil,
            signature: FongMiNodeSignature? = nil,
            secondarySHA256: String? = nil
        ) {
            self.pinIdentity = pinIdentity
            self.finalChecksumURL = finalChecksumURL
            self.finalScriptURL = finalScriptURL
            self.md5 = md5
            self.sha256 = sha256
            self.trustState = trustState
            self.configurationMD5 = configurationMD5
            self.configurationSHA256 = configurationSHA256
            self.finalConfigurationChecksumURL = finalConfigurationChecksumURL
            self.finalConfigurationScriptURL = finalConfigurationScriptURL
            self.signature = signature
            self.secondarySHA256 = secondarySHA256
        }
    }

    private static let maximumScriptSize = 32 * 1_024 * 1_024
    private static let maximumCacheMetadataSize = 4 * 1_024 * 1_024
    private static let maximumConfigurationSize = 5 * 1_024 * 1_024

    private let applicationSupportDirectory: URL
    private let cacheDirectory: URL
    private let prepareSourceNetwork: (@Sendable (ConfigurationRequestContext) async throws -> URL)?
    private let remoteHTTPClient: HTTPClient
    private let localHTTPClient: HTTPClient
    private let nodeExecutableOverride: URL?
    private let now: () -> Date
    private let migrationCommitHook: (() throws -> Void)?
    private let diagnosticLogMaximumBytes: Int
    private let diagnosticLogRetainedFileCount: Int
    private let readinessTimeout: TimeInterval
    private let readinessPollInterval: TimeInterval
    /// Stable for this App process and deliberately changes on the next App
    /// launch. Node restarts within the same process retain it, allowing the
    /// ledger to distinguish a live mpv lease from a lease abandoned by an
    /// App crash.
    private let transferOwnerSessionID = UUID()
    private let sharedStartup = SharedNodeRuntimeStartup<URL>()

    private var process: Process?
    private var outputPipe: Pipe?
    private var activeDiagnosticWriter: NodeDiagnosticLogWriter?
    private var diagnosticWriters: [String: NodeDiagnosticLogWriter] = [:]
    private var activeBundleCacheKey: String?
    private var activeProfileStorageKey: String?
    private var activeProfileURL: URL?
    private var activeRuntimeContract: NodeRuntimeContractKind?
    private var activeContractCleanupURLs: [URL] = []
    private var serviceBaseURL: URL?
    private var status: NodeRuntimeStatus = .stopped
    private var statusContinuations: [UUID: AsyncStream<NodeRuntimeStatus>.Continuation] = [:]
    private var profileRevisionContinuations:
        [UUID: AsyncStream<NodeProfileRevisionSnapshot>.Continuation] = [:]
    private var desiredBundle: CachedBundle?
    private var desiredProfileNamespace: NodeRuntimeProfileNamespace?
    private var processGeneration = UUID()
    private var restartTask: Task<Void, Never>?
    private var healthMonitorTask: Task<Void, Never>?
    private var profileMonitorTask: Task<Void, Never>?
    private var nativeHostTask: Task<Void, Never>?
    private var nativePlaybackHandler: NodePlaybackHost.Handler?
    private var lastProfileRevisionSnapshot: NodeProfileRevisionSnapshot?
    private var restartAttempt = 0
    private var startupCacheKey: String?
    private var startupProfileStorageKey: String?
    private var startupNetworkContext: ConfigurationRequestContext?
    private var startupGeneration: UUID?
    private var startupStrategy: NodeBundleStartupStrategy?
    private var playbackLeases: [UUID: NodeRuntimePlaybackLease] = [:]
    private var stopRequestedAfterPlayback = false

    static let restartDelays: [TimeInterval] = [1, 2, 5]

    init(
        applicationSupportDirectory: URL,
        cacheDirectory: URL,
        remoteHTTPClient: HTTPClient,
        nodeExecutableURL: URL? = nil,
        now: @escaping () -> Date = Date.init,
        migrationCommitHook: (() throws -> Void)? = nil,
        diagnosticLogMaximumBytes: Int = 4 * 1_024 * 1_024,
        diagnosticLogRetainedFileCount: Int = 3,
        readinessTimeout: TimeInterval = 90,
        readinessPollInterval: TimeInterval = 0.1,
        prepareSourceNetwork: (@Sendable (ConfigurationRequestContext) async throws -> URL)? = nil
    ) {
        self.applicationSupportDirectory = applicationSupportDirectory
        self.cacheDirectory = cacheDirectory
        self.remoteHTTPClient = remoteHTTPClient
        self.prepareSourceNetwork = prepareSourceNetwork
        nodeExecutableOverride = nodeExecutableURL
        self.now = now
        self.migrationCommitHook = migrationCommitHook
        self.diagnosticLogMaximumBytes = diagnosticLogMaximumBytes
        self.diagnosticLogRetainedFileCount = diagnosticLogRetainedFileCount
        self.readinessTimeout = max(0.1, readinessTimeout)
        self.readinessPollInterval = max(0.01, readinessPollInterval)
        Self.purgeLegacyNodeLogsIfNeeded(
            applicationSupportDirectory: applicationSupportDirectory
        )

        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        localHTTPClient = URLSessionHTTPClient(configuration: configuration)
    }

    private static func purgeLegacyNodeLogsIfNeeded(
        applicationSupportDirectory: URL
    ) {
        let manager = FileManager.default
        let root = applicationSupportDirectory
            .appendingPathComponent("NodeRuntime", isDirectory: true)
        let marker = root.appendingPathComponent("diagnostics-v2.marker")
        guard !manager.fileExists(atPath: marker.path) else { return }
        try? manager.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        if let directories = try? manager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for directory in directories {
                guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]))?
                    .isDirectory == true,
                    let files = try? manager.contentsOfDirectory(
                        at: directory,
                        includingPropertiesForKeys: nil
                    ) else { continue }
                for file in files where file.lastPathComponent == "node.log"
                    || file.lastPathComponent.hasPrefix("node.log.") {
                    try? manager.removeItem(at: file)
                }
            }
        }
        _ = manager.createFile(
            atPath: marker.path,
            contents: Data("sanitized-jsonl\n".utf8),
            attributes: [.posixPermissions: 0o600]
        )
        try? manager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: marker.path
        )
    }

    static func supports(_ url: URL) -> Bool {
        NodeBundleSourceDescriptor.supports(url)
    }

    func loadConfiguration(
        from sourceURL: URL,
        configurationID: UUID? = nil,
        startupStrategy: NodeBundleStartupStrategy = .remoteFirst,
        networkContext: ConfigurationRequestContext? = nil
    ) async throws -> LoadedConfiguration {
        let baseURL = try await ensureReady(
            from: sourceURL,
            configurationID: configurationID,
            startupStrategy: startupStrategy,
            networkContext: networkContext
        )
        return try await loadConfiguration(
            from: sourceURL,
            baseURL: baseURL
        )
    }

    /// Revalidates the publisher without delaying cache restoration. A changed
    /// bundle is restarted from the newly validated cache; an unchanged bundle
    /// keeps its current loopback endpoint.
    func refreshConfiguration(
        from sourceURL: URL,
        configurationID: UUID? = nil,
        networkContext: ConfigurationRequestContext? = nil
    ) async throws -> LoadedConfiguration {
        let descriptor = try NodeBundleSourceDescriptor(url: sourceURL)
        let namespace = NodeRuntimeProfileNamespace(
            configurationID: configurationID,
            descriptor: descriptor,
            networkContext: networkContext
        )
        let refreshedBundle = try await NodeSourceRequestScope.$context.withValue(networkContext) {
            try await downloadBundle(descriptor)
        }
        try Task.checkCancellation()
        try validateBundleForExecution(refreshedBundle)
        let baseURL = try await ensureReady(
            source: .cached(refreshedBundle, namespace),
            automaticRestart: false
        )
        try Task.checkCancellation()
        return try await loadConfiguration(
            from: sourceURL,
            baseURL: baseURL
        )
    }

    private func loadConfiguration(
        from sourceURL: URL,
        baseURL: URL
    ) async throws -> LoadedConfiguration {
        try Task.checkCancellation()
        let configURL = baseURL.appendingPathComponent("config")
        let response = try await localHTTPClient.send(
            HTTPRequest(
                url: configURL,
                timeout: 60,
                maximumResponseBytes: Self.maximumConfigurationSize,
                retryPolicy: HTTPRetryPolicy(maximumRetries: 1, initialDelay: 0.25)
            )
        )
        try Task.checkCancellation()
        // CatPawOpen's `/config` intentionally contains only currently enabled
        // sites. `/full-config` is the authoritative capability catalogue used
        // by its own settings UI. Read it best-effort so user-disabled and
        // dynamically configured AList/TG providers remain discoverable
        // without making that optional endpoint a readiness requirement.
        let fullConfigResponse = try? await localHTTPClient.send(
            HTTPRequest(
                url: baseURL.appendingPathComponent("full-config"),
                timeout: 5,
                maximumResponseBytes: Self.maximumConfigurationSize,
                maximumRedirects: 0,
                retryPolicy: .none
            )
        )
        let catalogData = fullConfigResponse.flatMap { response in
            (200..<300).contains(response.statusCode) ? response.body : nil
        }
        let normalized = try Self.normalizeConfiguration(
            response.body,
            catalogData: catalogData,
            bundleIdentity: activeBundleCacheKey,
            profileIdentity: activeProfileStorageKey,
            profileRevision: Self.profileRevision(at: activeProfileURL),
            supportsHostMessageBridge: activeRuntimeContract == .hostIntegrated
        )
        try Task.checkCancellation()
        let parsed = try ConfigurationParser().parse(normalized)
        try Task.checkCancellation()
        return LoadedConfiguration(
            source: .remote(sourceURL),
            baseURL: baseURL,
            rawData: normalized,
            configuration: parsed,
            loadedAt: now()
        )
    }

    /// Returns only after the selected contract's readiness policy succeeds.
    /// Contract A retains its `/health` identity check; Contract B requires an
    /// observed managed listener plus a validated loopback `/config` capability.
    func ensureReady(
        from sourceURL: URL,
        configurationID: UUID? = nil,
        startupStrategy: NodeBundleStartupStrategy = .remoteFirst,
        networkContext: ConfigurationRequestContext? = nil
    ) async throws -> URL {
        let descriptor = try NodeBundleSourceDescriptor(url: sourceURL)
        let profileNamespace = NodeRuntimeProfileNamespace(
            configurationID: configurationID,
            descriptor: descriptor,
            networkContext: networkContext
        )
        return try await ensureReady(
            source: .descriptor(descriptor, profileNamespace),
            automaticRestart: false,
            startupStrategy: startupStrategy
        )
    }

    func stop(force: Bool = false) async {
        if !force, !playbackLeases.isEmpty {
            // CatPaw HLS manifests, segments and keys continue to call the
            // provider-owned runtime after `/play` returns. Defer ordinary
            // configuration teardown until the player releases its lease.
            stopRequestedAfterPlayback = true
            return
        }
        stopRequestedAfterPlayback = false
        playbackLeases.removeAll()
        restartTask?.cancel()
        restartTask = nil
        healthMonitorTask?.cancel()
        healthMonitorTask = nil
        profileMonitorTask?.cancel()
        profileMonitorTask = nil
        startupGeneration = nil
        startupCacheKey = nil
        startupProfileStorageKey = nil
        startupStrategy = nil
        await sharedStartup.cancel()
        desiredBundle = nil
        desiredProfileNamespace = nil
        restartAttempt = 0
        stopProcess(publishing: .stopped)
    }

    func acquirePlaybackLease(
        for mediaSession: PlaybackMediaSession
    ) -> NodeRuntimePlaybackLease? {
        guard process?.isRunning == true,
              let serviceBaseURL,
              NodeRuntimePlaybackLeasePolicy.owns(
                  mediaSession,
                  serviceBaseURL: serviceBaseURL
              ) else {
            return nil
        }
        let lease = NodeRuntimePlaybackLease(
            id: UUID(),
            processGeneration: processGeneration
        )
        playbackLeases[lease.id] = lease
        return lease
    }

    func releasePlaybackLease(_ lease: NodeRuntimePlaybackLease) async {
        guard playbackLeases[lease.id] == lease else { return }
        playbackLeases[lease.id] = nil
        guard playbackLeases.isEmpty, stopRequestedAfterPlayback else { return }
        await stop(force: true)
    }

    func acquireTransferLease(
        receiptID: UUID
    ) async -> NodeTransferLifecycleResult {
        await invokeTransferLifecycle(
            route: "acquire",
            receiptID: receiptID,
            reason: nil
        )
    }

    func releaseTransferLease(
        receiptID: UUID,
        reason: NodeTransferCleanupReason = .mediaReleased
    ) async -> NodeTransferLifecycleResult {
        await invokeTransferLifecycle(
            route: "release",
            receiptID: receiptID,
            reason: reason
        )
    }

    func cleanupTransfer(
        receiptID: UUID,
        reason: NodeTransferCleanupReason
    ) async -> NodeTransferLifecycleResult {
        await invokeTransferLifecycle(
            route: "cleanup",
            receiptID: receiptID,
            reason: reason
        )
    }

    private func invokeTransferLifecycle(
        route: String,
        receiptID: UUID,
        reason: NodeTransferCleanupReason?
    ) async -> NodeTransferLifecycleResult {
        guard activeRuntimeContract == .hostIntegrated,
              let serviceBaseURL else {
            return NodeTransferLifecycleResult(
                status: .accountUnavailable,
                receiptID: receiptID
            )
        }
        var object: [String: Any] = [
            "receiptID": receiptID.uuidString.lowercased()
        ]
        if let reason { object["reason"] = reason.rawValue }
        guard let body = try? JSONSerialization.data(withJSONObject: object) else {
            return NodeTransferLifecycleResult(
                status: .permanentFailure,
                receiptID: receiptID
            )
        }
        do {
            let response = try await localHTTPClient.send(
                HTTPRequest(
                    url: serviceBaseURL.appendingPathComponent(
                        "__okvideo/transfers/\(route)"
                    ),
                    method: .post,
                    headers: ["Content-Type": "application/json"],
                    body: body,
                    timeout: 15,
                    maximumResponseBytes: 64 * 1_024,
                    maximumRedirects: 0,
                    retryPolicy: .none,
                    allowsNonSuccessfulStatus: true
                )
            )
            guard (200...299).contains(response.statusCode) else {
                return NodeTransferLifecycleResult(
                    status: response.statusCode == 404
                        ? .receiptNotFound
                        : .retryScheduled,
                    receiptID: receiptID
                )
            }
            let decoded = try JSONDecoder().decode(
                NodeTransferLifecycleResult.self,
                from: response.body
            )
            guard decoded.receiptID == nil || decoded.receiptID == receiptID else {
                return NodeTransferLifecycleResult(
                    status: .permanentFailure,
                    receiptID: receiptID
                )
            }
            return decoded
        } catch {
            return NodeTransferLifecycleResult(
                status: .retryScheduled,
                receiptID: receiptID
            )
        }
    }

    func activePlaybackLeaseCountForTesting() -> Int {
        playbackLeases.count
    }

    func recordDiagnosticEvent(_ event: NodeDiagnosticEvent) {
        activeDiagnosticWriter?.write(event)
    }

    func statusUpdates() -> AsyncStream<NodeRuntimeStatus> {
        let id = UUID()
        return AsyncStream { continuation in
            statusContinuations[id] = continuation
            continuation.yield(status)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeStatusContinuation(id) }
            }
        }
    }

    func profileRevisionUpdates() -> AsyncStream<NodeProfileRevisionSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            profileRevisionContinuations[id] = continuation
            if let lastProfileRevisionSnapshot {
                continuation.yield(lastProfileRevisionSnapshot)
            }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeProfileRevisionContinuation(id) }
            }
        }
    }

    @discardableResult
    /// A profile file is meaningful only for the active host-integrated bundle.
    /// Checking capability must not start or switch a runtime from a details page.
    func supportsProfileImport(configurationID: UUID) -> Bool {
        activeProfileURL != nil
            && activeProfileStorageKey == desiredProfileNamespace?.storageKey
            && desiredProfileNamespace?.configurationIdentity
                == configurationID.uuidString.lowercased()
    }

    func importProfile(
        _ data: Data,
        from sourceURL: URL,
        configurationID: UUID
    ) async throws -> NodeProfileRevisionSnapshot {
        try ContractBConfigBuilder.validateProfile(data)
        let descriptor = try NodeBundleSourceDescriptor(url: sourceURL)
        let namespace = NodeRuntimeProfileNamespace(
            configurationID: configurationID,
            descriptor: descriptor,
            networkContext: desiredProfileNamespace?.configurationIdentity == configurationID.uuidString.lowercased()
                ? desiredProfileNamespace?.networkContext : nil
        )
        _ = try await ensureReady(
            source: .descriptor(descriptor, namespace),
            automaticRestart: false
        )
        guard playbackLeases.isEmpty else {
            throw NodeBundleRuntimeError.endpointUnavailable(
                "CatPaw 播放仍在使用当前 Runtime，请关闭播放器后再导入 profile"
            )
        }
        guard let bundle = desiredBundle else {
            throw NodeBundleRuntimeError.endpointUnavailable(
                "Node Runtime 尚未准备好"
            )
        }
        let bundleData = try Data(
            contentsOf: bundle.scriptURL,
            options: .mappedIfSafe
        )
        guard try NodeRuntimeContractDetector.detect(
            validatedBundleData: bundleData
        ) == .hostIntegrated else {
            throw NodeBundleRuntimeError.configurationContractInvalid
        }
        let profileURL = try contractBProfileURL(
            for: namespace,
            currentBundle: bundle
        )
        try data.write(to: profileURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: profileURL.path
        )

        restartTask?.cancel()
        restartTask = nil
        stopProcess(publishing: .starting)
        _ = try await ensureReady(
            source: .cached(bundle, namespace),
            automaticRestart: false
        )
        let snapshot = NodeProfileRevisionSnapshot(
            storageKey: namespace.storageKey,
            revision: Self.profileRevision(at: profileURL)
        )
        publishProfileRevision(snapshot)
        return snapshot
    }

    func currentStatus() -> NodeRuntimeStatus {
        status
    }

    func prepareBundleForTesting(
        from sourceURL: URL,
        startupStrategy: NodeBundleStartupStrategy = .remoteFirst
    ) async throws -> NodeBundleCacheSnapshot {
        let descriptor = try NodeBundleSourceDescriptor(url: sourceURL)
        let bundle = try await obtainBundle(
            descriptor,
            startupStrategy: startupStrategy
        )
        return NodeBundleCacheSnapshot(
            cacheKey: descriptor.cacheKey,
            sha256: bundle.sha256,
            trustState: bundle.trustState
        )
    }

    static func normalizeConfiguration(
        _ data: Data,
        catalogData: Data? = nil,
        bundleIdentity: String? = nil,
        profileIdentity: String? = nil,
        profileRevision: String? = nil,
        supportsHostMessageBridge: Bool = false
    ) throws -> Data {
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppError.configuration("Node 服务的 /config 未返回 JSON 对象")
        }
        if let wrapped = root["data"] as? [String: Any] { root = wrapped }
        // FongMi exposes the video object as the configuration. Preserve its
        // flags/parsers/rules alongside the existing CatPaw module catalogue.
        if let video = root["video"] as? [String: Any] {
            for (key, value) in video where key != "sites" && root[key] == nil {
                root[key] = value
            }
        }
        let activeDescriptors = CatPawModuleCatalog.descriptors(in: root)
        guard !activeDescriptors.isEmpty else {
            throw AppError.configuration(
                "Node 服务的 /config 没有可识别的 video/read/comic/music/pan 模块"
            )
        }
        let catalogRoot = catalogData.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }.map { ($0["data"] as? [String: Any]) ?? $0 }
        let catalogDescriptors = catalogRoot.map {
            CatPawModuleCatalog.descriptors(in: $0)
        } ?? []

        if let video = root["video"] as? [String: Any],
           root["danmaku"] == nil,
           let danmaku = video["danmuSearchUrl"] as? String,
           !danmaku.isEmpty {
            root["danmaku"] = danmaku
        }

        func rawMetadata(
            _ descriptor: CatPawModuleDescriptor
        ) -> [String: Any] {
            guard let data = try? JSONEncoder().encode(descriptor.metadata),
                  let object = try? JSONSerialization.jsonObject(with: data)
                    as? [String: Any] else {
                return [:]
            }
            return object
        }

        func scopedIdentity(
            kind: CatPawModuleKind,
            key: String
        ) -> String {
            let value = [
                bundleIdentity ?? "unknown-bundle",
                profileIdentity ?? "default-profile",
                kind.rawValue,
                key
            ].joined(separator: "\u{0}")
            return SHA256.hash(data: Data(value.utf8))
                .map { String(format: "%02x", $0) }
                .joined()
        }

        func decoratedVideoSite(
            _ descriptor: CatPawModuleDescriptor,
            catalogDisabled: Bool
        ) -> [String: Any] {
            var site = rawMetadata(descriptor)
            site["key"] = descriptor.siteKey
            site["name"] = descriptor.displayName
            // Node modules implement the Spider protocol even when their
            // published route carries another module type. Keep that type in
            // the route and metadata, as FongMi NodeConfigMapper does.
            site["type"] = 3
            site["api"] = descriptor.apiPath
            site["okNodeRuntime"] = true
            site["okNodeModuleKind"] = CatPawModuleKind.video.rawValue
            site["okNodeSpiderType"] = descriptor.spiderType
            site["okNodeHostMessageBridge"] = supportsHostMessageBridge
            let indexValue: Int
            if let value = site["indexs"] as? NSNumber {
                indexValue = value.intValue
            } else if let value = site["indexs"] as? Int {
                indexValue = value
            } else {
                indexValue = 0
            }
            site["okNodeNavigationMode"] = indexValue == 1
                ? "discovery"
                : "detail"
            site["okNodeSiteIdentity"] = scopedIdentity(
                kind: .video,
                key: descriptor.siteKey
            )
            let publishedCapabilities = (
                (site["okNodeCapabilities"] as? [Any])?
                    .compactMap { $0 as? String }
                ?? (site["capabilities"] as? [Any])?
                    .compactMap { $0 as? String }
                ?? descriptor.capabilities.sorted()
            )
            if !publishedCapabilities.isEmpty {
                let supportsSearch = descriptor.capabilities.contains("search")
                site["okNodeCapabilities"] = publishedCapabilities
                site["okNodeSearchCapabilityState"] = supportsSearch
                    ? "supported"
                    : "unsupported"
                site["searchable"] = descriptor.searchable
                    ?? (supportsSearch ? 1 : 0)
            } else if let searchable = descriptor.searchable {
                site["searchable"] = searchable
                site["okNodeSearchCapabilityState"] = searchable == 0
                    ? "unsupported"
                    : "supported"
                site["okNodeCapabilities"] = searchable == 0
                    ? []
                    : ["search"]
            } else {
                site["searchable"] = 1
                site["okNodeSearchCapabilityState"] = "unknown"
                site.removeValue(forKey: "okNodeCapabilities")
            }
            if let bundleIdentity {
                site["okNodeBundleIdentity"] = bundleIdentity
            }
            if let profileIdentity {
                site["okNodeProfileIdentity"] = profileIdentity
            }
            if let profileRevision {
                site["okNodeProfileRevision"] = profileRevision
            }
            if !descriptor.enabled || catalogDisabled {
                site["hide"] = 1
            }
            if catalogDisabled {
                site["okNodeCatalogDisabled"] = true
                let searchable = (site["searchable"] as? NSNumber)?.intValue ?? 0
                if searchable != 0 { site["searchable"] = 2 }
            }
            return site
        }

        var sites: [[String: Any]] = activeDescriptors
            .filter { $0.moduleKind == .video }
            .map { decoratedVideoSite($0, catalogDisabled: false) }
        var knownVideoKeys = Set(
            activeDescriptors.lazy
                .filter { $0.moduleKind == .video }
                .map(\.siteKey)
        )
        for descriptor in catalogDescriptors where descriptor.moduleKind == .video {
            guard knownVideoKeys.insert(descriptor.siteKey).inserted else {
                continue
            }
            sites.append(decoratedVideoSite(descriptor, catalogDisabled: true))
        }

        // The macOS product intentionally exposes only video modules. Keep
        // parsing every descriptor so runtime diagnostics remain accurate,
        // but do not turn read/comic/music/pan modules into host sites or
        // construct providers for content surfaces the app does not offer.
        // Cloud-drive credentials, `/website` configuration and `/proxy/*`
        // playback remain runtime-owned video dependencies and are not part
        // of this catalogue filter.

        root["okCatPawModuleCounts"] = Dictionary(
            uniqueKeysWithValues: CatPawModuleKind.allCases.map { kind in
                (
                    kind.rawValue,
                    activeDescriptors.filter { $0.moduleKind == kind }.count
                )
            }
        )
        root["sites"] = sites
        root[NodeConfigurationSemanticIdentity.fieldName] = try
            NodeConfigurationSemanticIdentity.make(from: root)

        do {
            return try JSONSerialization.data(
                withJSONObject: root,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
        } catch {
            throw AppError.configuration(
                "无法转换 Node 服务配置：\(error.localizedDescription)"
            )
        }
    }

    private static func profileRevision(at url: URL?) -> String {
        guard let url,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count <= 1_024 * 1_024 else {
            return "unconfigured"
        }
        return SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func md5Hex(_ data: Data) -> String {
        Insecure.MD5.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func requiresTrustedSHA256(
        finalChecksumURL: URL,
        finalScriptURL: URL
    ) throws -> Bool {
        let schemes = [finalChecksumURL, finalScriptURL].map {
            $0.scheme?.lowercased() ?? ""
        }
        guard schemes.allSatisfy({ $0 == "http" || $0 == "https" }) else {
            throw NodeBundleRuntimeError.integrityRejected(
                "重定向后的地址不是 HTTP/HTTPS"
            )
        }
        return schemes.contains("http")
    }

    static func validateTrustedSHA256(
        expected: String?,
        actual: String,
        requiresTrustedSHA256: Bool,
        finalScriptURL: URL
    ) throws {
        if requiresTrustedSHA256, expected == nil {
            throw NodeBundleRuntimeError.missingTrustedSHA256(
                finalURL: finalScriptURL
            )
        }
        guard let expected else { return }
        guard expected == actual else {
            throw NodeBundleRuntimeError.sha256Mismatch(
                expected: expected,
                actual: actual,
                finalURL: finalScriptURL
            )
        }
    }

    static func sanitizedNodeEnvironment(
        bundlePath: URL,
        runtimeDirectory: URL,
        temporaryDirectory: URL,
        parentPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        contractAdditions: [String: String] = [:]
    ) throws -> [String: String] {
        var environment = [
            "HOST": "127.0.0.1",
            "PORT": "0",
            "NODE_ENV": "production",
            "HOME": runtimeDirectory.path,
            "TMPDIR": temporaryDirectory.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8",
            "LC_CTYPE": "UTF-8",
            "OKVIDEO_BUNDLE_PATH": bundlePath.path,
            "OKVIDEO_PARENT_PID": String(parentPID)
        ]
        let allowedContractBNames = Set([
            "DEV_HTTP_HOST",
            "DEV_HTTP_PORT",
            "OKVIDEO_CONTRACT_B_CONFIG_PATH",
            "OKVIDEO_CONTRACT_B_STATE_PATH",
            "OKVIDEO_CONTRACT_B_PROFILE_PATH",
            "OKVIDEO_CONTRACT_B_HOST_TOKEN",
            "OKVIDEO_TRANSFER_PATCH_MODULE",
            "OKVIDEO_DASH_TRANSPORT_MODULE",
            "OKVIDEO_TRANSFER_LEDGER_PATH",
            "OKVIDEO_INSTALLATION_UUID",
            "OKVIDEO_INSTALLATION_HMAC_KEY",
            "OKVIDEO_TRANSFER_OWNER_SESSION_ID",
            "OKVIDEO_SOURCE_NETWORK_MODULE",
            "OKVIDEO_SOURCE_NETWORK_CONTEXT"
        ])
        guard Set(contractAdditions.keys).isSubset(of: allowedContractBNames) else {
            throw NodeBundleRuntimeError.invalidNodeEnvironment(
                "Contract 注入了未授权环境变量"
            )
        }
        environment.merge(contractAdditions) { _, addition in addition }
        let forbiddenNames = environment.keys.filter {
            $0 == "NODE_OPTIONS"
                || $0 == "NODE_PATH"
                || $0.hasPrefix("DYLD_")
                || $0.hasPrefix("LD_")
        }
        guard forbiddenNames.isEmpty else {
            throw NodeBundleRuntimeError.invalidNodeEnvironment(
                "包含禁止变量：\(forbiddenNames.sorted().joined(separator: ", "))"
            )
        }
        return environment
    }

    static func validateBundleDataForExecution(
        _ data: Data,
        expectedMD5: String,
        expectedInternalSHA256: String,
        trustedSHA256: String?,
        finalChecksumURL: URL,
        finalScriptURL: URL
    ) throws {
        guard data.count <= Self.maximumScriptSize else {
            throw NodeBundleRuntimeError.integrityRejected(
                "执行前脚本超过 32 MiB 限制"
            )
        }
        let actualMD5 = Self.md5Hex(data)
        guard actualMD5 == expectedMD5 else {
            throw NodeBundleRuntimeError.integrityRejected(
                "执行前 MD5 不匹配，缓存可能已被篡改"
            )
        }
        let actualSHA256 = Self.sha256Hex(data)
        guard actualSHA256 == expectedInternalSHA256 else {
            throw NodeBundleRuntimeError.integrityRejected(
                "执行前 SHA-256 不匹配，缓存可能已被篡改"
            )
        }
        try Self.validateTrustedSHA256(
            expected: trustedSHA256,
            actual: actualSHA256,
            requiresTrustedSHA256: try Self.requiresTrustedSHA256(
                finalChecksumURL: finalChecksumURL,
                finalScriptURL: finalScriptURL
            ),
            finalScriptURL: finalScriptURL
        )
    }

    private func obtainBundle(
        _ descriptor: NodeBundleSourceDescriptor,
        startupStrategy: NodeBundleStartupStrategy = .remoteFirst
    ) async throws -> CachedBundle {
        let writer = diagnosticWriter(for: descriptor)
        if startupStrategy == .cacheOnly {
            if let cached = try cachedBundleIfAvailable(
                descriptor,
                writer: writer
            ) {
                return cached
            }
            throw NodeBundleRuntimeError.legacyCacheUnavailable(
                "当前配置没有经过校验的本地 Node bundle 缓存"
            )
        }
        do {
            return try await downloadBundle(descriptor)
        } catch let downloadError {
            record(
                error: downloadError,
                context: .bundleTransport,
                descriptor: descriptor,
                writer: writer
            )
            let allowsFallback = (downloadError as? NodeBundleRuntimeError)?
                .allowsCachedFallback == true
            guard allowsFallback else { throw downloadError }

            if let cached = try cachedBundleIfAvailable(
                descriptor,
                writer: writer
            ) {
                return cached
            }
            throw NodeBundleRuntimeError.legacyCacheUnavailable(
                "\(downloadError.localizedDescription)；当前与旧缓存均不可用"
            )
        }
    }

    /// Returns a fully revalidated current cache (or a safely migrated legacy
    /// cache) without touching the network. A non-empty invalid cache fails
    /// closed instead of being mistaken for a cache miss.
    private func cachedBundleIfAvailable(
        _ descriptor: NodeBundleSourceDescriptor,
        writer: NodeDiagnosticLogWriter
    ) throws -> CachedBundle? {
        let currentCache = cacheURL(for: descriptor.cacheKey)
        if FileManager.default.fileExists(atPath: currentCache.path) {
            do {
                let cached = try loadCachedBundle(
                    descriptor,
                    cacheURL: currentCache
                )
                writer.write(
                    diagnosticEvent(
                        category: .cache,
                        severity: .info,
                        code: .trustAccepted,
                        message: "Validated current Node bundle cache",
                        descriptor: descriptor,
                        trustState: cached.trustState.diagnosticState
                    )
                )
                return cached
            } catch {
                record(
                    error: error,
                    context: .bundleTransport,
                    descriptor: descriptor,
                    writer: writer
                )
                // An empty destination can be left by an interrupted legacy
                // migration. Any executable or metadata material must fail
                // closed and must never be treated as an ordinary cache miss.
                let contents = try? FileManager.default.contentsOfDirectory(
                    at: currentCache,
                    includingPropertiesForKeys: nil
                )
                guard contents?.isEmpty == true else { throw error }
            }
        }

        do {
            writer.write(
                diagnosticEvent(
                    category: .cache,
                    severity: .info,
                    code: .cacheLegacyDetected,
                    message: "Legacy Node bundle cache migration requested",
                    descriptor: descriptor
                )
            )
            return try migrateLegacyCache(descriptor)
        } catch NodeBundleRuntimeError.legacyCacheUnavailable {
            return nil
        } catch let migrationError as NodeBundleRuntimeError {
            throw migrationError
        } catch {
            throw NodeBundleRuntimeError.legacyMigrationFailed(
                error.localizedDescription
            )
        }
    }

    private func downloadBundle(
        _ descriptor: NodeBundleSourceDescriptor
    ) async throws -> CachedBundle {
        let writer = diagnosticWriter(for: descriptor)
        var headers = HTTPHeaders()
        if let authorization = descriptor.authorizationHeader {
            headers["Authorization"] = authorization
        }

        let checksumResponse: HTTPResponse
        do {
            writer.write(
                diagnosticEvent(
                    category: .transport,
                    severity: .info,
                    code: .bundleRequest,
                    message: "Requesting Node bundle checksum",
                    descriptor: descriptor,
                    originalURL: descriptor.checksumURL
                )
            )
            checksumResponse = try await sendBundleRequest(
                HTTPRequest(
                    url: descriptor.checksumURL,
                    headers: headers,
                    timeout: 20,
                    maximumResponseBytes: FongMiNodeChecksum.maximumBytes,
                    retryPolicy: HTTPRetryPolicy(maximumRetries: 2),
                    allowsNonSuccessfulStatus: true
                )
            )
            writer.write(
                diagnosticEvent(
                    category: .transport,
                    severity: .info,
                    code: .bundleResponse,
                    message: "Received Node bundle checksum response",
                    descriptor: descriptor,
                    response: checksumResponse
                )
            )
            guard (200...299).contains(checksumResponse.statusCode) else {
                throw HTTPClientError.statusCode(checksumResponse.statusCode)
            }
        } catch {
            record(
                error: error,
                context: .bundleTransport,
                descriptor: descriptor,
                writer: writer
            )
            throw NodeBundleRuntimeError.downloadFailed(
                resource: "MD5 校验文件",
                detail: error.localizedDescription
            )
        }
        let checksum = try FongMiNodeChecksum.parse(checksumResponse.body)

        let scriptResponse: HTTPResponse
        do {
            writer.write(
                diagnosticEvent(
                    category: .transport,
                    severity: .info,
                    code: .bundleRequest,
                    message: "Requesting Node executable bundle",
                    descriptor: descriptor,
                    originalURL: descriptor.scriptURL
                )
            )
            scriptResponse = try await sendBundleRequest(
                HTTPRequest(
                    url: descriptor.scriptURL,
                    headers: headers,
                    timeout: 60,
                    maximumResponseBytes: Self.maximumScriptSize,
                    retryPolicy: HTTPRetryPolicy(maximumRetries: 2),
                    allowsNonSuccessfulStatus: true
                )
            )
            writer.write(
                diagnosticEvent(
                    category: .transport,
                    severity: .info,
                    code: .bundleResponse,
                    message: "Received Node executable bundle response",
                    descriptor: descriptor,
                    response: scriptResponse
                )
            )
            guard (200...299).contains(scriptResponse.statusCode) else {
                throw HTTPClientError.statusCode(scriptResponse.statusCode)
            }
        } catch {
            record(
                error: error,
                context: .bundleTransport,
                descriptor: descriptor,
                writer: writer
            )
            throw NodeBundleRuntimeError.downloadFailed(
                resource: "可执行脚本",
                detail: error.localizedDescription
            )
        }
        let requiresTrustedSHA256 = try Self.requiresTrustedSHA256(
            finalChecksumURL: checksumResponse.url,
            finalScriptURL: scriptResponse.url
        )
        guard !scriptResponse.body.isEmpty, scriptResponse.body.count <= Self.maximumScriptSize else {
            throw NodeBundleRuntimeError.integrityRejected("Node 脚本为空或超过 32 MiB")
        }
        let inputMD5 = Self.md5Hex(scriptResponse.body)
        guard inputMD5 == checksum else {
            throw NodeBundleRuntimeError.integrityRejected(
                "上游 MD5 不匹配（期望 \(checksum)，实际 \(inputMD5)）"
            )
        }
        guard String(data: scriptResponse.body, encoding: .utf8) != nil else {
            throw NodeBundleRuntimeError.integrityRejected("脚本不是有效 UTF-8")
        }
        let inputSHA256 = Self.sha256Hex(scriptResponse.body)
        let executableData = try applyDeterministicPatchIfNeeded(
            scriptResponse.body,
            descriptor: descriptor
        )
        let actualMD5 = Self.md5Hex(executableData)
        let actualSHA256 = Self.sha256Hex(executableData)
        if let knownHash = currentLegacyTOFUHash(descriptor), knownHash != actualSHA256 {
            writer.write(
                diagnosticEvent(
                    category: .trust,
                    severity: .error,
                    code: .trustHashChanged,
                    message: "Remote Node bundle hash differs from the established legacy trust record",
                    descriptor: descriptor,
                    response: scriptResponse,
                    trustState: .hashChanged
                )
            )
        }
        // Preserve the established diagnostic ordering for unpinned HTTP
        // sources: record a mismatch with an existing TOFU cache before the
        // missing-pin rejection below. Deterministic patches independently
        // verify their exact input before returning executableData.
        try Self.validateTrustedSHA256(
            expected: descriptor.expectedInputSHA256,
            actual: inputSHA256,
            requiresTrustedSHA256: requiresTrustedSHA256,
            finalScriptURL: scriptResponse.url
        )
        try Self.validateTrustedSHA256(
            expected: descriptor.expectedSHA256,
            actual: actualSHA256,
            requiresTrustedSHA256: requiresTrustedSHA256
                || descriptor.deterministicPatch != nil,
            finalScriptURL: scriptResponse.url
        )

        let trustState: NodeBundleTrustState = descriptor.expectedSHA256 == nil
            ? .httpsTransport
            : .publisherSHA256
        let trustedKey = try trustedSigningKeyForDownload(descriptor)
        let manifest = try await downloadManifest(descriptor, headers: headers)
        guard manifest != nil || trustedKey == nil else {
            throw NodeBundleRuntimeError.integrityRejected("已签名 Node 源不能降为无签名包")
        }
        let companion = await downloadCompanionConfiguration(
            descriptor,
            headers: headers,
            writer: writer
        )
        let signature: FongMiNodeSignature?
        if let manifest {
            guard let companion else {
                throw NodeBundleRuntimeError.integrityRejected("签名 Node 包缺少有效的 index.config.js")
            }
            let proof = FongMiNodeSignature(manifest: manifest, configurationSource: companion.sourceData)
            _ = try proof.verify(originalIndexSHA256: inputSHA256,
                configuration: companion.data, trustedFingerprint: trustedKey)
            signature = proof
        } else {
            signature = nil
        }
        let secondary = try await downloadSecondary(
            for: executableData, hasConfiguration: companion != nil, requiresPin: descriptor.expectedSHA256 != nil || signature != nil
        )
        try Task.checkCancellation()
        let metadata = CacheMetadata(
            pinIdentity: descriptor.pinIdentity,
            finalChecksumURL: checksumResponse.url,
            finalScriptURL: scriptResponse.url,
            md5: actualMD5,
            sha256: actualSHA256,
            trustState: trustState,
            configurationMD5: companion?.md5,
            configurationSHA256: companion?.sha256,
            finalConfigurationChecksumURL: companion?.finalChecksumURL,
            finalConfigurationScriptURL: companion?.finalScriptURL,
            signature: signature,
            secondarySHA256: secondary.map(Self.sha256Hex)
        )
        let cacheURL = try installCacheAtomically(
            descriptor: descriptor,
            script: executableData,
            checksum: actualMD5,
            configuration: companion?.data,
            secondary: secondary,
            metadata: metadata
        )
        let cached = try loadCachedBundle(descriptor, cacheURL: cacheURL)
        writer.write(
            diagnosticEvent(
                category: .trust,
                severity: .info,
                code: .trustAccepted,
                message: "Node bundle trust validation succeeded",
                descriptor: descriptor,
                response: scriptResponse,
                trustState: cached.trustState.diagnosticState
            )
        )
        return cached
    }

    /// Never run an updater or use an unsigned HTTP pointer. Download the
    /// artifact bound by the authenticated entry via the normal source route.
    /// Do not inherit the entry's credentials, cookies or request headers.
    private func downloadSecondary(
        for entry: Data, hasConfiguration: Bool, requiresPin: Bool
    ) async throws -> Data? {
        guard let target = try NodeSecondaryArtifact.descriptor(in: entry, requiresPin: requiresPin)
        else {
            _ = try NodeRuntimeContractDetector.detect(validatedBundleData: entry)
            return nil
        }
        guard hasConfiguration else { throw NodeBundleRuntimeError.configurationContractInvalid }
        try Task.checkCancellation()
        let response = try await sendBundleRequest(HTTPRequest(
            url: target.url, timeout: 60, maximumResponseBytes: target.size,
            maximumRedirects: 0, redirectPolicy: .manual, retryPolicy: .none,
            allowsNonSuccessfulStatus: true
        ))
        try Task.checkCancellation()
        guard response.statusCode == 200, response.url == target.url else {
            throw NodeBundleRuntimeError.integrityRejected("二级模块响应或地址无效")
        }
        try Self.checkSecondary(response.body, target: target, digest: Self.sha256Hex(response.body))
        return response.body
    }

    private static func checkSecondary(
        _ data: Data, target: NodeSecondaryArtifact, digest: String
    ) throws {
        guard data.count == target.size else {
            throw NodeBundleRuntimeError.integrityRejected("二级模块长度不符")
        }
        try validateBundleDataForExecution(
            data, expectedMD5: target.md5, expectedInternalSHA256: digest,
            trustedSHA256: target.sha256, finalChecksumURL: target.url, finalScriptURL: target.url
        )
        guard try NodeRuntimeContractDetector.detect(validatedBundleData: data) == .hostIntegrated else {
            throw NodeBundleRuntimeError.unsupportedHostContract
        }
    }

    private static let secondaryName = "verified-module.cjs"

    private static func checkedSecondaryURL(
        entry: Data, directory: URL, digest: String, requiresPin: Bool
    ) throws -> URL {
        guard let target = try NodeSecondaryArtifact.descriptor(in: entry, requiresPin: requiresPin) else {
            throw NodeBundleRuntimeError.integrityRejected("二级模块未绑定入口")
        }
        let url = directory.appendingPathComponent(secondaryName)
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == target.size else {
            throw NodeBundleRuntimeError.integrityRejected("二级模块缓存无效")
        }
        try checkSecondary(Data(contentsOf: url, options: .mappedIfSafe), target: target, digest: digest)
        return url
    }

    private func downloadManifest(_ descriptor: NodeBundleSourceDescriptor, headers: HTTPHeaders) async throws -> Data? {
        guard let url = descriptor.manifestURL else {
            throw NodeBundleRuntimeError.integrityRejected("无法构造 Node 签名清单地址")
        }
        let response: HTTPResponse
        do {
            response = try await sendBundleRequest(HTTPRequest(url: url, headers: headers, timeout: 20,
                maximumResponseBytes: FongMiNodeManifest.maximumBytes,
                retryPolicy: HTTPRetryPolicy(maximumRetries: 2), allowsNonSuccessfulStatus: true))
            if response.statusCode == 404 { return nil }
            guard (200...299).contains(response.statusCode) else {
                throw HTTPClientError.statusCode(response.statusCode)
            }
        } catch {
            throw NodeBundleRuntimeError.downloadFailed(resource: "Node 签名清单", detail: error.localizedDescription)
        }
        // HTTPS -> HTTP redirects still require the publisher's pinned script
        // hash. A self-contained signature alone cannot establish that identity.
        let requiresPin = try Self.requiresTrustedSHA256(finalChecksumURL: url, finalScriptURL: response.url)
        if requiresPin, descriptor.expectedInputSHA256 == nil {
            throw NodeBundleRuntimeError.integrityRejected("Node 签名清单降级到 HTTP，且没有发布者 SHA-256 固定值")
        }
        guard !response.body.isEmpty, response.body.count <= FongMiNodeManifest.maximumBytes else {
            throw NodeBundleRuntimeError.integrityRejected("Node 签名清单为空或超过 32 KiB")
        }
        return response.body
    }

    private func signingKeyURL(_ descriptor: NodeBundleSourceDescriptor) -> URL {
        applicationSupportDirectory.appendingPathComponent("NodeSigningKeys", isDirectory: true)
            .appendingPathComponent(descriptor.legacyCacheKey + ".sha256")
    }

    private func persistedSigningKey(_ descriptor: NodeBundleSourceDescriptor) throws -> String? {
        let url = signingKeyURL(descriptor)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        guard bytes.count == 64, let fingerprint = String(data: bytes, encoding: .utf8),
              FongMiNodeManifest.isDigest(fingerprint) else {
            throw NodeBundleRuntimeError.integrityRejected("Node 签名密钥信任记录损坏")
        }
        return fingerprint.lowercased()
    }

    private func persistSigningKey(_ fingerprint: String, descriptor: NodeBundleSourceDescriptor) throws {
        if let existing = try persistedSigningKey(descriptor) {
            guard existing == fingerprint else {
                throw NodeBundleRuntimeError.integrityRejected("Node 发布者签名密钥已改变")
            }
            return
        }
        let url = signingKeyURL(descriptor)
        try secureDirectory(url.deletingLastPathComponent())
        try Data(fingerprint.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    private func trustedSigningKeyForDownload(_ descriptor: NodeBundleSourceDescriptor) throws -> String? {
        if let existing = try persistedSigningKey(descriptor) { return existing }
        // Recover a first-key commit interrupted after the atomic cache rename.
        // Verify the proof; metadata alone must never establish a trusted key.
        let cache = cacheURL(for: descriptor.cacheKey)
        guard FileManager.default.fileExists(atPath: cache.appendingPathComponent("metadata.json").path) else { return nil }
        return try loadCachedBundle(descriptor, cacheURL: cache).signingFingerprint
    }

    private func downloadCompanionConfiguration(
        _ descriptor: NodeBundleSourceDescriptor,
        headers: HTTPHeaders,
        writer: NodeDiagnosticLogWriter
    ) async -> CompanionConfiguration? {
        guard let checksumURL = descriptor.companionConfigurationChecksumURL,
              let scriptURL = descriptor.companionConfigurationScriptURL
        else { return nil }
        do {
            let checksumResponse = try await sendBundleRequest(
                HTTPRequest(
                    url: checksumURL,
                    headers: headers,
                    timeout: 20,
                    maximumResponseBytes: FongMiNodeChecksum.maximumBytes,
                    retryPolicy: HTTPRetryPolicy(maximumRetries: 2),
                    allowsNonSuccessfulStatus: true
                )
            )
            guard (200...299).contains(checksumResponse.statusCode) else {
                return nil
            }
            let checksum = try FongMiNodeChecksum.parse(checksumResponse.body)

            let scriptResponse = try await sendBundleRequest(
                HTTPRequest(
                    url: scriptURL,
                    headers: headers,
                    timeout: 30,
                    maximumResponseBytes: FongMiNodeManifest.maximumConfigurationBytes,
                    retryPolicy: HTTPRetryPolicy(maximumRetries: 2),
                    allowsNonSuccessfulStatus: true
                )
            )
            guard (200...299).contains(scriptResponse.statusCode) else {
                return nil
            }
            guard Self.md5Hex(scriptResponse.body) == checksum else {
                throw NodeBundleRuntimeError.integrityRejected(
                    "上游 index.config.js MD5 不匹配"
                )
            }
            _ = try Self.requiresTrustedSHA256(
                finalChecksumURL: checksumResponse.url,
                finalScriptURL: scriptResponse.url
            )
            let normalized = try ContractBCompanionConfigParser
                .normalizedConfiguration(from: scriptResponse.body)
            return CompanionConfiguration(
                sourceData: scriptResponse.body,
                data: normalized,
                md5: checksum,
                sha256: Self.sha256Hex(normalized),
                finalChecksumURL: checksumResponse.url,
                finalScriptURL: scriptResponse.url
            )
        } catch {
            // A companion is an optional extension to Contract B. Reject only
            // the companion on transport, integrity, or static-grammar errors;
            // the already verified executable bundle can still use the bounded
            // minimum configuration.
            record(
                error: error,
                context: .bundleTransport,
                descriptor: descriptor,
                writer: writer
            )
            return nil
        }
    }

    private func sendBundleRequest(_ request: HTTPRequest) async throws -> HTTPResponse {
        var statusAttempt = 0
        while true {
            let client: HTTPClient
            if let context = NodeSourceRequestScope.context, context.requiresRelay {
                guard let prepareSourceNetwork else { throw NodeBundleRuntimeError.endpointUnavailable("源网络转发尚未准备好") }
                client = SourceNetworkHTTPClient(base: remoteHTTPClient, context: .success(context), prepare: prepareSourceNetwork)
            } else { client = remoteHTTPClient }
            let response = try await client.send(request)
            if (200...299).contains(response.statusCode) {
                return response
            }
            let retryable = response.statusCode == 408
                || response.statusCode == 429
                || (500...599).contains(response.statusCode)
            guard retryable, statusAttempt < 2 else { return response }
            statusAttempt += 1
            try await Task.sleep(
                nanoseconds: UInt64(500_000_000 * statusAttempt)
            )
        }
    }

    private func applyDeterministicPatchIfNeeded(
        _ input: Data,
        descriptor: NodeBundleSourceDescriptor
    ) throws -> Data {
        guard let patch = descriptor.deterministicPatch else { return input }
        return try Self.applyDeterministicPatch(
            input,
            patch: patch,
            finalScriptURL: descriptor.scriptURL
        )
    }

    /// Kept internal so the integrity transform can be exercised without a
    /// network request. Production descriptors still select the only shipped
    /// patch and provide its immutable upstream URL.
    static func applyDeterministicPatch(
        _ input: Data,
        patch: NodeBundleDeterministicPatch,
        finalScriptURL: URL,
        bundle: Bundle = .main
    ) throws -> Data {
        let inputSHA256 = Self.sha256Hex(input)
        guard inputSHA256 == patch.inputSHA256 else {
            throw NodeBundleRuntimeError.sha256Mismatch(
                expected: patch.inputSHA256,
                actual: inputSHA256,
                finalURL: finalScriptURL
            )
        }
        let patchURL = try Self.validatedNodePatchResourceURL(
            named: patch.patchResourceName,
            expectedSHA256: patch.patchResourceSHA256,
            bundle: bundle
        )
        let patchData = try Data(contentsOf: patchURL, options: .mappedIfSafe)
        var output = input
        if output.last != 0x0A {
            output.append(0x0A)
        }
        output.append(patchData)
        guard output.count <= Self.maximumScriptSize else {
            throw NodeBundleRuntimeError.integrityRejected(
                "确定性补丁后的脚本超过 16 MiB 限制"
            )
        }
        let outputSHA256 = Self.sha256Hex(output)
        guard outputSHA256 == patch.outputSHA256 else {
            throw NodeBundleRuntimeError.sha256Mismatch(
                expected: patch.outputSHA256,
                actual: outputSHA256,
                finalURL: patchURL
            )
        }
        _ = try Self.validatedNodePatchResourceURL(
            named: patch.moduleResourceName,
            expectedSHA256: patch.moduleResourceSHA256,
            bundle: bundle
        )
        _ = try Self.validatedNodePatchResourceURL(
            named: patch.rangeResourceName,
            expectedSHA256: patch.rangeResourceSHA256,
            bundle: bundle
        )
        return output
    }

    static func unpatchedLegacyData(_ data: Data, patch: NodeBundleDeterministicPatch?) throws -> Data {
        guard let patch, patch.inputSHA256 == NodeBundleDeterministicPatch.quarkLifecycleV3.inputSHA256,
              Self.sha256Hex(data) == "73e5436f3e733e15bd2a6d3e39990277cd190a0da4d0e486cb34a04c57dc8f5d" else { return data }
        let original = Data(data.prefix(5_921_277))
        guard Self.sha256Hex(original) == patch.inputSHA256 else {
            throw NodeBundleRuntimeError.integrityRejected("旧补丁源前缀校验失败")
        }
        return original
    }

    private static func validatedNodePatchResourceURL(
        named name: String,
        expectedSHA256: String,
        bundle: Bundle = .main
    ) throws -> URL {
        let candidates = [
            bundle.url(
                forResource: name,
                withExtension: "js",
                subdirectory: "NodePatches"
            ),
            bundle.url(forResource: name, withExtension: "js")
        ].compactMap { $0 }
        guard let resourceURL = candidates.first else {
            throw NodeBundleRuntimeError.integrityRejected(
                "应用内置 Node 补丁资源缺失"
            )
        }
        let data = try Data(contentsOf: resourceURL, options: .mappedIfSafe)
        let actualSHA256 = sha256Hex(data)
        guard actualSHA256 == expectedSHA256 else {
            throw NodeBundleRuntimeError.sha256Mismatch(
                expected: expectedSHA256,
                actual: actualSHA256,
                finalURL: resourceURL
            )
        }
        return resourceURL
    }

    private func loadCachedBundle(
        _ descriptor: NodeBundleSourceDescriptor,
        cacheURL: URL,
        recordSigningTrust: Bool = true
    ) throws -> CachedBundle {
        let scriptURL = cacheURL.appendingPathComponent("index.js")
        let checksumURL = cacheURL.appendingPathComponent("index.js.md5")
        let configurationURL = cacheURL.appendingPathComponent(
            "index.config.json"
        )
        let metadataURL = cacheURL.appendingPathComponent("metadata.json")
        let metadata: CacheMetadata
        do {
            let bytes = try Data(contentsOf: metadataURL, options: .mappedIfSafe)
            guard bytes.count <= Self.maximumCacheMetadataSize else {
                throw NodeBundleRuntimeError.invalidCacheMetadata("缓存元数据超过 4 MiB")
            }
            metadata = try JSONDecoder().decode(CacheMetadata.self, from: bytes)
        } catch {
            throw NodeBundleRuntimeError.invalidCacheMetadata(
                error.localizedDescription
            )
        }
        guard metadata.pinIdentity == descriptor.pinIdentity else {
            throw NodeBundleRuntimeError.invalidCacheMetadata(
                "缓存身份与当前 bundle URL/source/version 不一致"
            )
        }
        let data = try Data(contentsOf: scriptURL, options: .mappedIfSafe)
        guard data.count <= Self.maximumScriptSize else {
            throw NodeBundleRuntimeError.integrityRejected("缓存超过 32 MiB 限制")
        }
        let expected = try String(contentsOf: checksumURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard expected.range(
            of: "^[0-9a-f]{32}$",
            options: .regularExpression
        ) != nil else {
            throw NodeBundleRuntimeError.invalidCacheMetadata("缓存 MD5 格式无效")
        }
        let actual = Self.md5Hex(data)
        guard expected == actual, metadata.md5 == actual else {
            throw NodeBundleRuntimeError.integrityRejected("缓存 MD5 不匹配")
        }
        let actualSHA256 = Self.sha256Hex(data)
        guard metadata.sha256 == actualSHA256 else {
            throw NodeBundleRuntimeError.integrityRejected("缓存 SHA-256 不匹配")
        }
        let requiresTrustedSHA256 = try Self.requiresTrustedSHA256(
            finalChecksumURL: metadata.finalChecksumURL,
            finalScriptURL: metadata.finalScriptURL
        )
        try Self.validateTrustedSHA256(
            expected: descriptor.expectedSHA256,
            actual: actualSHA256,
            requiresTrustedSHA256: requiresTrustedSHA256
                || descriptor.deterministicPatch != nil,
            finalScriptURL: metadata.finalScriptURL
        )
        let trustState = metadata.trustState
            ?? (descriptor.expectedSHA256 == nil ? .httpsTransport : .publisherSHA256)
        let configurationData: Data?
        if let configurationSHA256 = metadata.configurationSHA256 {
            let data = try Data(
                contentsOf: configurationURL,
                options: .mappedIfSafe
            )
            guard data.count <= Self.maximumConfigurationSize,
                  Self.sha256Hex(data) == configurationSHA256 else {
                throw NodeBundleRuntimeError.integrityRejected(
                    "缓存 index.config.json SHA-256 不匹配"
                )
            }
            try ContractBConfigBuilder.validate(data)
            configurationData = data
        } else {
            configurationData = nil
        }
        let trustedKey = try persistedSigningKey(descriptor)
        let signingFingerprint: String?
        if let proof = metadata.signature {
            signingFingerprint = try proof.verify(
                originalIndexSHA256: descriptor.deterministicPatch?.inputSHA256 ?? actualSHA256,
                configuration: configurationData, trustedFingerprint: trustedKey)
        } else {
            guard trustedKey == nil else {
                throw NodeBundleRuntimeError.integrityRejected("已签名 Node 源的缓存不能降为无签名包")
            }
            signingFingerprint = nil
        }
        if let digest = metadata.secondarySHA256 {
            guard configurationData != nil else { throw NodeBundleRuntimeError.configurationContractInvalid }
            _ = try Self.checkedSecondaryURL(
                entry: data, directory: cacheURL, digest: digest,
                requiresPin: descriptor.expectedSHA256 != nil || signingFingerprint != nil
            )
        }
        // Staging validation must not change persistent trust before commit.
        if recordSigningTrust, let signingFingerprint {
            try persistSigningKey(signingFingerprint, descriptor: descriptor)
        }
        return CachedBundle(
            sourceID: descriptor.sourceID,
            cacheKey: descriptor.cacheKey,
            scriptURL: scriptURL,
            md5: expected,
            sha256: actualSHA256,
            expectedSHA256: descriptor.expectedSHA256,
            finalChecksumURL: metadata.finalChecksumURL,
            finalScriptURL: metadata.finalScriptURL,
            runtimeDirectory: try runtimeDirectory(for: descriptor),
            trustState: trustState,
            configurationData: configurationData,
            deterministicPatch: descriptor.deterministicPatch,
            signingFingerprint: signingFingerprint,
            secondarySHA256: metadata.secondarySHA256
        )
    }

    private func migrateLegacyCache(
        _ descriptor: NodeBundleSourceDescriptor
    ) throws -> CachedBundle {
        let candidateKeys = [descriptor.legacyCacheKey]
            + descriptor.fallbackCacheKeys
        guard let legacyURL = candidateKeys
            .map(cacheURL(for:))
            .first(where: { candidate in
                FileManager.default.fileExists(
                    atPath: candidate.appendingPathComponent("index.js").path
                )
                    && FileManager.default.fileExists(
                        atPath: candidate
                            .appendingPathComponent("index.js.md5").path
                    )
            }) else {
            throw NodeBundleRuntimeError.legacyCacheUnavailable(
                "旧缓存目录不存在或缺少 index.js/index.js.md5"
            )
        }
        let scriptURL = legacyURL.appendingPathComponent("index.js")
        let checksumURL = legacyURL.appendingPathComponent("index.js.md5")
        let inputData = try Data(contentsOf: scriptURL, options: .mappedIfSafe)
        guard inputData.count <= Self.maximumScriptSize else {
            throw NodeBundleRuntimeError.integrityRejected("旧缓存超过 32 MiB 限制")
        }
        guard String(data: inputData, encoding: .utf8) != nil else {
            throw NodeBundleRuntimeError.integrityRejected("旧缓存脚本不是有效 UTF-8")
        }
        let checksum = try String(contentsOf: checksumURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard checksum.range(
            of: "^[0-9a-f]{32}$",
            options: .regularExpression
        ) != nil else {
            throw NodeBundleRuntimeError.integrityRejected("旧缓存 MD5 格式无效")
        }
        let inputMD5 = Self.md5Hex(inputData)
        guard checksum == inputMD5 else {
            throw NodeBundleRuntimeError.legacyMD5Mismatch(
                expected: checksum,
                actual: inputMD5
            )
        }
        let unpatchedData = try Self.unpatchedLegacyData(inputData, patch: descriptor.deterministicPatch)
        let inputSHA256 = Self.sha256Hex(unpatchedData)
        let requiresPin = try Self.requiresTrustedSHA256(
            finalChecksumURL: descriptor.checksumURL,
            finalScriptURL: descriptor.scriptURL
        )
        try Self.validateTrustedSHA256(
            expected: descriptor.expectedInputSHA256,
            actual: inputSHA256,
            requiresTrustedSHA256: requiresPin
                || descriptor.deterministicPatch != nil,
            finalScriptURL: descriptor.scriptURL
        )
        let data = try applyDeterministicPatchIfNeeded(
            unpatchedData,
            descriptor: descriptor
        )
        let actualMD5 = Self.md5Hex(data)
        let actualSHA256 = Self.sha256Hex(data)
        try Self.validateTrustedSHA256(
            expected: descriptor.expectedSHA256,
            actual: actualSHA256,
            requiresTrustedSHA256: requiresPin
                || descriptor.deterministicPatch != nil,
            finalScriptURL: descriptor.scriptURL
        )
        let metadata = CacheMetadata(
            pinIdentity: descriptor.pinIdentity,
            finalChecksumURL: descriptor.checksumURL,
            finalScriptURL: descriptor.scriptURL,
            md5: actualMD5,
            sha256: actualSHA256,
            trustState: descriptor.deterministicPatch == nil
                ? .legacyTOFU
                : .publisherSHA256
        )
        let installedURL: URL
        do {
            installedURL = try installCacheAtomically(
                descriptor: descriptor,
                script: data,
                checksum: actualMD5,
                metadata: metadata,
                beforeCommit: migrationCommitHook
            )
        } catch let error as NodeBundleRuntimeError {
            throw error
        } catch {
            throw NodeBundleRuntimeError.legacyMigrationFailed(
                error.localizedDescription
            )
        }
        let bundle = try loadCachedBundle(descriptor, cacheURL: installedURL)
        diagnosticWriter(for: descriptor).write(
            diagnosticEvent(
                category: .cache,
                severity: .info,
                code: .cacheMigrationSucceeded,
                message: "Legacy Node bundle cache migration succeeded",
                descriptor: descriptor,
                trustState: bundle.trustState.diagnosticState
            )
        )
        return bundle
    }

    private func installCacheAtomically(
        descriptor: NodeBundleSourceDescriptor,
        script: Data,
        checksum: String,
        configuration: Data? = nil,
        secondary: Data? = nil,
        metadata: CacheMetadata,
        beforeCommit: (() throws -> Void)? = nil
    ) throws -> URL {
        let root = cacheRootURL()
        try secureDirectory(root)
        let destination = cacheURL(for: descriptor.cacheKey)
        let staging = root.appendingPathComponent(
            ".\(descriptor.cacheKey).tmp-\(UUID().uuidString)",
            isDirectory: true
        )
        try secureDirectory(staging)
        var committed = false
        defer {
            if !committed {
                try? FileManager.default.removeItem(at: staging)
            }
        }
        let scriptURL = staging.appendingPathComponent("index.js")
        let checksumURL = staging.appendingPathComponent("index.js.md5")
        let configurationURL = staging.appendingPathComponent(
            "index.config.json"
        )
        let metadataURL = staging.appendingPathComponent("metadata.json")
        try script.write(to: scriptURL, options: .atomic)
        try Data(checksum.utf8).write(to: checksumURL, options: .atomic)
        if let configuration {
            try ContractBConfigBuilder.validate(configuration)
            try configuration.write(to: configurationURL, options: .atomic)
        }
        try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
        var files = [scriptURL, checksumURL, metadataURL]
        if let secondary {
            let url = staging.appendingPathComponent(Self.secondaryName)
            try secondary.write(to: url, options: .atomic)
            files.append(url)
        }
        if configuration != nil { files.append(configurationURL) }
        for file in files {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: file.path
            )
            let handle = try FileHandle(forWritingTo: file)
            try handle.synchronize()
            try handle.close()
        }
        _ = try loadCachedBundle(descriptor, cacheURL: staging, recordSigningTrust: false)
        try beforeCommit?()

        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(
                destination,
                withItemAt: staging,
                backupItemName: nil,
                options: [.usingNewMetadataOnly]
            )
        } else {
            try FileManager.default.moveItem(at: staging, to: destination)
        }
        committed = true
        return destination
    }

    private func cacheRootURL() -> URL {
        cacheDirectory.appendingPathComponent("NodeBundles", isDirectory: true)
    }

    private func cacheURL(for key: String) -> URL {
        cacheRootURL().appendingPathComponent(key, isDirectory: true)
    }

    private func currentLegacyTOFUHash(
        _ descriptor: NodeBundleSourceDescriptor
    ) -> String? {
        let metadataURL = cacheURL(for: descriptor.cacheKey)
            .appendingPathComponent("metadata.json")
        guard let data = try? Data(contentsOf: metadataURL),
              let metadata = try? JSONDecoder().decode(CacheMetadata.self, from: data),
              metadata.pinIdentity == descriptor.pinIdentity,
              metadata.trustState == .legacyTOFU else { return nil }
        return metadata.sha256
    }

    private func diagnosticWriter(
        for descriptor: NodeBundleSourceDescriptor
    ) -> NodeDiagnosticLogWriter {
        if let existing = diagnosticWriters[descriptor.cacheKey] {
            return existing
        }
        let directory = (try? runtimeDirectory(for: descriptor))
            ?? applicationSupportDirectory
                .appendingPathComponent("NodeRuntime", isDirectory: true)
                .appendingPathComponent(descriptor.cacheKey, isDirectory: true)
        let writer = NodeDiagnosticLogWriter(
            logURL: directory.appendingPathComponent("node.log"),
            maximumBytes: diagnosticLogMaximumBytes,
            retainedFileCount: diagnosticLogRetainedFileCount
        )
        diagnosticWriters[descriptor.cacheKey] = writer
        return writer
    }

    private func diagnosticEvent(
        category: NodeDiagnosticCategory,
        severity: NodeDiagnosticSeverity,
        code: NodeDiagnosticCode,
        message: String,
        descriptor: NodeBundleSourceDescriptor,
        originalURL: URL? = nil,
        finalURL: URL? = nil,
        response: HTTPResponse? = nil,
        trustState: NodeTrustDiagnosticState? = nil,
        nodePID: Int32? = nil,
        localPort: Int? = nil
    ) -> NodeDiagnosticEvent {
        NodeDiagnosticEvent(
            timestamp: now(),
            category: category,
            severity: severity,
            code: code,
            message: message,
            sourceID: descriptor.sourceID,
            cacheKey: descriptor.cacheKey,
            originalURL: originalURL,
            finalURL: response?.url ?? finalURL,
            responseDiagnostics: response?.diagnostics,
            httpStatus: response?.statusCode,
            contentType: response?.headers["Content-Type"],
            contentLength: response?.body.count,
            trustState: trustState,
            nodePID: nodePID,
            localPort: localPort
        )
    }

    private func record(
        error: Error,
        context: NodeDiagnosticContext,
        descriptor: NodeBundleSourceDescriptor,
        writer: NodeDiagnosticLogWriter
    ) {
        let classification = NodeDiagnosticClassifier.classify(error, context: context)
        let trustState: NodeTrustDiagnosticState? = classification.category == .trust
            ? (classification.code == .trustSHA256Mismatch ? .hashChanged : .untrusted)
            : nil
        let finalURL: URL?
        if let nodeError = error as? NodeBundleRuntimeError {
            switch nodeError {
            case .missingTrustedSHA256(let url),
                 .sha256Mismatch(_, _, let url):
                finalURL = url
            default:
                finalURL = nil
            }
        } else {
            finalURL = nil
        }
        writer.write(
            diagnosticEvent(
                category: classification.category,
                severity: .error,
                code: classification.code,
                message: error.localizedDescription,
                descriptor: descriptor,
                finalURL: finalURL,
                trustState: trustState
            )
        )
    }

    private func runtimeDirectory(
        for descriptor: NodeBundleSourceDescriptor
    ) throws -> URL {
        let runtime = applicationSupportDirectory
            .appendingPathComponent("NodeRuntime", isDirectory: true)
            .appendingPathComponent(descriptor.cacheKey, isDirectory: true)
        try secureDirectory(runtime)
        return runtime
    }

    private func contractBProfileURL(
        for namespace: NodeRuntimeProfileNamespace,
        currentBundle: CachedBundle
    ) throws -> URL {
        let profileDirectory = applicationSupportDirectory
            .appendingPathComponent("NodeProfiles", isDirectory: true)
            .appendingPathComponent(namespace.storageKey, isDirectory: true)
        try secureDirectory(profileDirectory)
        let profileURL = profileDirectory.appendingPathComponent(
            "contract-b-profile.json"
        )
        if FileManager.default.fileExists(atPath: profileURL.path) {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: profileURL.path
            )
            return profileURL
        }

        guard let legacy = try legacyProfileCandidate(
            for: namespace,
            currentBundle: currentBundle
        ) else {
            return profileURL
        }
        let data = try validatedProfileData(at: legacy.profileURL)
        let backups = profileDirectory.appendingPathComponent(
            "Backups",
            isDirectory: true
        )
        try secureDirectory(backups)
        let timestamp = Int(now().timeIntervalSince1970)
        let backupURL = backups.appendingPathComponent(
            "contract-b-profile-\(timestamp)-\(legacy.cacheKey.prefix(12)).json"
        )
        try data.write(to: backupURL, options: [.atomic])
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: backupURL.path
        )
        try data.write(to: profileURL, options: [.atomic])
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: profileURL.path
        )
        return profileURL
    }

    private func seedContractBDefaults(
        _ defaults: Data,
        profileURL: URL,
        runtimeDirectory: URL
    ) throws {
        try ContractBConfigBuilder.validate(defaults)
        let revision = Self.sha256Hex(defaults)
        try mergeContractBDefaultsIfNeeded(
            defaults,
            into: profileURL,
            markerURL: profileURL.deletingLastPathComponent()
                .appendingPathComponent("publisher-defaults.sha256"),
            revision: revision,
            createsMissingTarget: true
        )

        let databaseURL = runtimeDirectory.appendingPathComponent(
            "test0.db.json"
        )
        try mergeContractBDefaultsIfNeeded(
            defaults,
            into: databaseURL,
            markerURL: runtimeDirectory.appendingPathComponent(
                "publisher-defaults.sha256"
            ),
            revision: revision,
            createsMissingTarget: false
        )
    }

    private func mergeContractBDefaultsIfNeeded(
        _ defaults: Data,
        into targetURL: URL,
        markerURL: URL,
        revision: String,
        createsMissingTarget: Bool
    ) throws {
        if let currentRevision = try? String(
            contentsOf: markerURL,
            encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines),
           currentRevision == revision {
            return
        }

        let manager = FileManager.default
        let output: Data
        if manager.fileExists(atPath: targetURL.path) {
            let values = try targetURL.resourceValues(forKeys: [
                .isRegularFileKey,
                .isSymbolicLinkKey,
                .fileSizeKey
            ])
            guard values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let size = values.fileSize,
                  size <= Self.maximumConfigurationSize else {
                throw NodeBundleRuntimeError.configurationContractInvalid
            }
            output = try ContractBConfigBuilder.mergeDefaults(
                defaults,
                userValues: Data(contentsOf: targetURL, options: .mappedIfSafe)
            )
        } else {
            guard createsMissingTarget else { return }
            output = defaults
        }

        try output.write(to: targetURL, options: .atomic)
        try manager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: targetURL.path
        )
        try Data(revision.utf8).write(to: markerURL, options: .atomic)
        try manager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: markerURL.path
        )
    }

    private struct LegacyProfileCandidate {
        let profileURL: URL
        let cacheKey: String
        let modifiedAt: Date
    }

    private func legacyProfileCandidate(
        for namespace: NodeRuntimeProfileNamespace,
        currentBundle: CachedBundle
    ) throws -> LegacyProfileCandidate? {
        let manager = FileManager.default
        let runtimeRoot = applicationSupportDirectory.appendingPathComponent(
            "NodeRuntime",
            isDirectory: true
        )
        guard let runtimeDirectories = try? manager.contentsOfDirectory(
            at: runtimeRoot,
            includingPropertiesForKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .contentModificationDateKey
            ],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        var candidates: [LegacyProfileCandidate] = []
        for directory in runtimeDirectories {
            let values = try directory.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .contentModificationDateKey
            ])
            guard values.isDirectory == true,
                  values.isSymbolicLink != true else { continue }
            let cacheKey = directory.lastPathComponent
            let profileURL = directory.appendingPathComponent(
                "contract-b-profile.json"
            )
            guard manager.fileExists(atPath: profileURL.path) else { continue }
            let belongsToCurrentSource: Bool
            if cacheKey == currentBundle.cacheKey {
                belongsToCurrentSource = true
            } else {
                belongsToCurrentSource = legacyCacheMetadata(
                    cacheKey: cacheKey,
                    matches: namespace
                )
            }
            guard belongsToCurrentSource,
                  (try? validatedProfileData(at: profileURL)) != nil else {
                continue
            }
            let profileValues = try profileURL.resourceValues(
                forKeys: [.contentModificationDateKey]
            )
            candidates.append(
                LegacyProfileCandidate(
                    profileURL: profileURL,
                    cacheKey: cacheKey,
                    modifiedAt: profileValues.contentModificationDate
                        ?? values.contentModificationDate
                        ?? .distantPast
                )
            )
        }
        return candidates.max { $0.modifiedAt < $1.modifiedAt }
    }

    private func legacyCacheMetadata(
        cacheKey: String,
        matches namespace: NodeRuntimeProfileNamespace
    ) -> Bool {
        let metadataURL = cacheURL(for: cacheKey)
            .appendingPathComponent("metadata.json")
        guard let data = try? Data(contentsOf: metadataURL),
              let metadata = try? JSONDecoder().decode(
                  CacheMetadata.self,
                  from: data
              ) else {
            return false
        }
        let values = metadata.pinIdentity
            .split(separator: "\n")
            .reduce(into: [String: String]()) { result, line in
                let components = line.split(
                    separator: "=",
                    maxSplits: 1,
                    omittingEmptySubsequences: false
                )
                guard components.count == 2 else { return }
                result[String(components[0])] = String(components[1])
            }
        let source = values["request"]
        let publisher = values["source"].flatMap { $0 == "-" ? nil : $0 }
            ?? NodeRuntimeProfileNamespace.originIdentityForMigration(
                sourceURLString: source
            )
        return source == namespace.sourceIdentity
            && publisher == namespace.publisherIdentity
    }

    private func validatedProfileData(at url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey
        ])
        guard values.isRegularFile == true,
              values.isSymbolicLink != true,
              let size = values.fileSize,
              size <= 1_024 * 1_024 else {
            throw NodeBundleRuntimeError.configurationContractInvalid
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard (try JSONSerialization.jsonObject(with: data)) is [String: Any] else {
            throw NodeBundleRuntimeError.configurationContractInvalid
        }
        return data
    }

    private func secureDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
    }

    private func transferEnvironment(
        for bundle: CachedBundle
    ) throws -> [String: String] {
        guard let patch = bundle.deterministicPatch else { return [:] }
        let root = applicationSupportDirectory.appendingPathComponent(
            "CloudTransfers",
            isDirectory: true
        )
        try secureDirectory(root)
        let installationUUID = try stableTransferIdentityValue(
            at: root.appendingPathComponent("installation-id"),
            validate: { UUID(uuidString: $0) != nil },
            generate: { UUID().uuidString.lowercased() }
        )
        let hmacKey = try stableTransferIdentityValue(
            at: root.appendingPathComponent("installation-hmac-key"),
            validate: {
                $0.range(
                    of: "^[0-9a-f]{64}$",
                    options: .regularExpression
                ) != nil
            },
            generate: {
                var generator = SystemRandomNumberGenerator()
                let bytes = (0..<32).map { _ in
                    UInt8.random(in: .min ... .max, using: &generator)
                }
                return bytes.map { String(format: "%02x", $0) }.joined()
            }
        )
        let moduleURL = try Self.validatedNodePatchResourceURL(
            named: patch.moduleResourceName,
            expectedSHA256: patch.moduleResourceSHA256
        )
        let rangeModuleURL = try Self.validatedNodePatchResourceURL(
            named: patch.rangeResourceName,
            expectedSHA256: patch.rangeResourceSHA256
        )
        return [
            "OKVIDEO_RANGE_STREAM_MODULE": rangeModuleURL.path,
            "OKVIDEO_TRANSFER_PATCH_MODULE": moduleURL.path,
            "OKVIDEO_TRANSFER_LEDGER_PATH": root
                .appendingPathComponent("ledger-v1.json")
                .path,
            "OKVIDEO_INSTALLATION_UUID": installationUUID,
            "OKVIDEO_INSTALLATION_HMAC_KEY": hmacKey,
            "OKVIDEO_TRANSFER_OWNER_SESSION_ID": transferOwnerSessionID
                .uuidString.lowercased()
        ]
    }

    private func stableTransferIdentityValue(
        at url: URL,
        validate: (String) -> Bool,
        generate: () -> String
    ) throws -> String {
        if FileManager.default.fileExists(atPath: url.path) {
            let values = try url.resourceValues(forKeys: [
                .isRegularFileKey,
                .isSymbolicLinkKey,
                .fileSizeKey
            ])
            if values.isRegularFile == true,
               values.isSymbolicLink != true,
               let size = values.fileSize,
               size <= 512,
               let value = try? String(contentsOf: url, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               validate(value) {
                return value.lowercased()
            }
            let preserved = url.deletingLastPathComponent()
                .appendingPathComponent(
                    "\(url.lastPathComponent).invalid-"
                        + "\(Int(now().timeIntervalSince1970))-"
                        + UUID().uuidString.lowercased()
                )
            try FileManager.default.moveItem(at: url, to: preserved)
        }
        let value = generate().lowercased()
        guard validate(value) else {
            throw NodeBundleRuntimeError.integrityRejected(
                "应用安装身份生成失败"
            )
        }
        try Data((value + "\n").utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: url.path
        )
        let handle = try FileHandle(forWritingTo: url)
        try handle.synchronize()
        try handle.close()
        return value
    }

    private func ensureReady(
        source: StartupSource,
        automaticRestart: Bool,
        startupStrategy: NodeBundleStartupStrategy = .remoteFirst
    ) async throws -> URL {
        try Task.checkCancellation()
        let cacheKey = source.cacheKey
        let profileStorageKey = source.profileNamespace.storageKey
        if activeBundleCacheKey == cacheKey,
           activeProfileStorageKey == profileStorageKey,
           desiredProfileNamespace?.networkContext == source.profileNamespace.networkContext,
           process?.isRunning == true,
           let serviceBaseURL,
           case .running(let publishedURL) = status,
           publishedURL == serviceBaseURL,
           activeRuntimeMatches(source) {
            return serviceBaseURL
        }

        if process?.isRunning == true, !playbackLeases.isEmpty {
            throw NodeBundleRuntimeError.endpointUnavailable(
                "CatPaw 播放仍在使用当前 Runtime，请关闭播放器后再切换配置"
            )
        }

        if let startupCacheKey,
           let startupProfileStorageKey,
           let generation = startupGeneration {
            if NodeRuntimeStartupPreemptionPolicy.shouldPreempt(
                current: self.startupStrategy,
                incoming: startupStrategy
            ) {
                // A user-visible restoration must not join an update-oriented
                // publisher request. Cancel the shared remote startup and let
                // this request immediately validate and launch the cache.
                startupGeneration = nil
                self.startupCacheKey = nil
                self.startupProfileStorageKey = nil
                self.startupStrategy = nil
                await sharedStartup.cancel()
                try Task.checkCancellation()
                return try await ensureReady(
                    source: source,
                    automaticRestart: automaticRestart,
                    startupStrategy: startupStrategy
                )
            }
            let joinsCurrentStartup = startupCacheKey == cacheKey
                && startupProfileStorageKey == profileStorageKey
                && startupNetworkContext == source.profileNamespace.networkContext
            recordStartupLifecycle(
                code: .runtimeStartupJoined,
                message: joinsCurrentStartup
                    ? "Joined existing Node runtime startup"
                    : "Waiting for another Node runtime startup to finish",
                cacheKey: cacheKey
            )
            if joinsCurrentStartup {
                do {
                    let endpoint = try await sharedStartup.run(
                        sessionID: generation
                    ) {
                        throw CancellationError()
                    }
                    finishStartup(generation: generation)
                    try Task.checkCancellation()
                    return endpoint
                } catch {
                    if !Task.isCancelled {
                        finishStartup(generation: generation)
                    }
                    throw error
                }
            }
            do {
                _ = try await sharedStartup.run(sessionID: generation) {
                    throw CancellationError()
                }
            } catch {
                if Task.isCancelled {
                    throw error
                }
            }
            finishStartup(generation: generation)
            try Task.checkCancellation()
            return try await ensureReady(
                source: source,
                automaticRestart: automaticRestart,
                startupStrategy: startupStrategy
            )
        }

        if !automaticRestart {
            restartTask?.cancel()
            restartTask = nil
            restartAttempt = 0
        }
        let generation = UUID()
        startupGeneration = generation
        startupCacheKey = cacheKey
        startupProfileStorageKey = profileStorageKey
        startupNetworkContext = source.profileNamespace.networkContext
        self.startupStrategy = startupStrategy
        recordStartupLifecycle(
            code: .runtimeStartRequested,
            message: automaticRestart
                ? "Controlled Node runtime restart requested"
                : "Node runtime start requested",
            cacheKey: cacheKey
        )
        publish(.starting)
        recordStartupLifecycle(
            code: .runtimeReadinessWaiting,
            message: "Waiting for Node runtime health readiness",
            cacheKey: cacheKey
        )

        do {
            let endpoint = try await sharedStartup.run(
                sessionID: generation
            ) { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.performStartup(
                    source: source,
                    generation: generation,
                    startupStrategy: startupStrategy
                )
            }
            finishStartup(generation: generation)
            try Task.checkCancellation()
            return endpoint
        } catch {
            if !Task.isCancelled {
                finishStartup(generation: generation)
            }
            throw error
        }
    }

    private func finishStartup(generation: UUID) {
        guard startupGeneration == generation else { return }
        startupGeneration = nil
        startupCacheKey = nil
        startupProfileStorageKey = nil
        startupStrategy = nil
    }

    private func activeRuntimeMatches(_ source: StartupSource) -> Bool {
        switch source {
        case .descriptor:
            // A descriptor-based ordinary call is allowed to reuse the active
            // process. Explicit publisher revalidation enters with `.cached`
            // after downloading, where content equality is known.
            return true
        case .cached(let candidate, _):
            guard let desiredBundle else { return false }
            return desiredBundle.sha256 == candidate.sha256
                && desiredBundle.secondarySHA256 == candidate.secondarySHA256
                && desiredBundle.configurationData == candidate.configurationData
        }
    }

    private func performStartup(
        source: StartupSource,
        generation: UUID,
        startupStrategy: NodeBundleStartupStrategy = .remoteFirst
    ) async throws -> URL {
        do {
            let bundle: CachedBundle
            switch source {
            case .descriptor(let descriptor, _):
                bundle = try await NodeSourceRequestScope.$context.withValue(source.profileNamespace.networkContext) {
                    try await obtainBundle(descriptor, startupStrategy: startupStrategy)
                }
            case .cached(let cached, _):
                bundle = cached
            }
            try Task.checkCancellation()
            try validateBundleForExecution(bundle)
            guard startupGeneration == generation else {
                throw CancellationError()
            }
            guard playbackLeases.isEmpty else {
                throw NodeBundleRuntimeError.endpointUnavailable(
                    "CatPaw 播放仍在使用当前 Runtime，请关闭播放器后再更新"
                )
            }
            desiredBundle = bundle
            desiredProfileNamespace = source.profileNamespace
            stopProcess(publishing: .starting)
            let endpoint = try await startProcess(
                bundle,
                profileNamespace: source.profileNamespace
            )
            guard startupGeneration == generation else {
                throw CancellationError()
            }
            activeBundleCacheKey = bundle.cacheKey
            activeProfileStorageKey = source.profileNamespace.storageKey
            startProfileMonitor(
                generation: processGeneration,
                profileURL: activeProfileURL,
                storageKey: source.profileNamespace.storageKey
            )
            return endpoint
        } catch {
            if startupGeneration == generation {
                stopProcess(publishing: .failed(error.localizedDescription))
            }
            throw error
        }
    }

    private func recordStartupLifecycle(
        code: NodeDiagnosticCode,
        message: String,
        cacheKey: String
    ) {
        let writer: NodeDiagnosticLogWriter
        if let existing = diagnosticWriters[cacheKey] {
            writer = existing
        } else {
            let directory = applicationSupportDirectory
                .appendingPathComponent("NodeRuntime", isDirectory: true)
                .appendingPathComponent(cacheKey, isDirectory: true)
            do {
                try secureDirectory(directory)
            } catch {
                return
            }
            writer = NodeDiagnosticLogWriter(
                logURL: directory.appendingPathComponent("node.log"),
                maximumBytes: diagnosticLogMaximumBytes,
                retainedFileCount: diagnosticLogRetainedFileCount
            )
            diagnosticWriters[cacheKey] = writer
        }
        writer.write(
            NodeDiagnosticEvent(
                timestamp: now(),
                category: .runtime,
                severity: .info,
                code: code,
                message: message,
                cacheKey: cacheKey
            )
        )
    }

    private func startProcess(
        _ bundle: CachedBundle,
        profileNamespace: NodeRuntimeProfileNamespace
    ) async throws -> URL {
        try validateBundleForExecution(bundle)
        let validatedBundleData = try Data(
            contentsOf: bundle.scriptURL,
            options: .mappedIfSafe
        )
        let contract: NodeRuntimeContractKind
        let executableBundleURL: URL
        if let digest = bundle.secondarySHA256 {
            executableBundleURL = try Self.checkedSecondaryURL(
                entry: validatedBundleData, directory: bundle.scriptURL.deletingLastPathComponent(),
                digest: digest, requiresPin: bundle.expectedSHA256 != nil || bundle.signingFingerprint != nil
            )
            contract = .hostIntegrated
        } else {
            contract = try NodeRuntimeContractDetector.detect(validatedBundleData: validatedBundleData)
            executableBundleURL = bundle.scriptURL
        }
        activeRuntimeContract = contract
        let nodeExecutable = try nodeExecutableURL()
        let launcherURL = bundle.runtimeDirectory.appendingPathComponent("launcher.js")
        let writer = diagnosticWriters[bundle.cacheKey] ?? NodeDiagnosticLogWriter(
            logURL: bundle.runtimeDirectory.appendingPathComponent("node.log"),
            maximumBytes: diagnosticLogMaximumBytes,
            retainedFileCount: diagnosticLogRetainedFileCount
        )
        diagnosticWriters[bundle.cacheKey] = writer
        activeDiagnosticWriter = writer
        let temporaryDirectory = bundle.runtimeDirectory
            .appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let profileURL = contract == .hostIntegrated
            ? try contractBProfileURL(
                for: profileNamespace,
                currentBundle: bundle
            )
            : nil
        if contract == .hostIntegrated,
           let profileURL,
           let configurationData = bundle.configurationData {
            try seedContractBDefaults(
                configurationData,
                profileURL: profileURL,
                runtimeDirectory: bundle.runtimeDirectory
            )
        }
        activeProfileURL = profileURL
        var playbackEnvironment = try transferEnvironment(for: bundle)
        if let context = profileNamespace.networkContext, context.requiresRelay {
            guard let prepareSourceNetwork else { throw NodeBundleRuntimeError.endpointUnavailable("源网络转发尚未准备好") }
            let endpoint = try await prepareSourceNetwork(context)
            try Task.checkCancellation()
            let module = try Self.validatedNodePatchResourceURL(named: "source-network",
                expectedSHA256: "1deb669cc988112e144dc2be474d182109e293172fa37c59551cdac4361ac6a9")
            let contextURL = bundle.runtimeDirectory.appendingPathComponent("source-network.json")
            let data = try JSONEncoder().encode(["endpoint": endpoint.absoluteString])
            try data.write(to: contextURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: contextURL.path)
            activeContractCleanupURLs.append(contextURL)
            playbackEnvironment["OKVIDEO_SOURCE_NETWORK_MODULE"] = module.path
            playbackEnvironment["OKVIDEO_SOURCE_NETWORK_CONTEXT"] = contextURL.path
        }
        if contract == .hostIntegrated {
            let moduleURL = try Self.validatedNodePatchResourceURL(named: "bilibili-streaming",
                expectedSHA256: DASHRuntimeCompatibility.moduleSHA256)
            playbackEnvironment["OKVIDEO_DASH_TRANSPORT_MODULE"] = moduleURL.path
        }
        let launchPlan = try NodeRuntimeContractFactory.makePlan(
            contract: contract,
            runtimeDirectory: bundle.runtimeDirectory,
            profileURL: profileURL,
            configurationData: bundle.configurationData,
            transferEnvironment: playbackEnvironment
        )
        activeContractCleanupURLs += launchPlan.cleanupURLs
        writer.write(
            NodeDiagnosticEvent(
                timestamp: now(),
                category: .runtime,
                severity: .info,
                code: .runtimeContractDetected,
                message: "Node runtime contract selected: \(contract.rawValue)",
                sourceID: bundle.sourceID,
                cacheKey: bundle.cacheKey,
                trustState: bundle.trustState.diagnosticState
            )
        )
        if contract == .hostIntegrated {
            writer.write(
                NodeDiagnosticEvent(
                    timestamp: now(),
                    category: .runtime,
                    severity: .info,
                    code: .runtimeConfigurationValidated,
                message: bundle.configurationData == nil
                    ? "Contract B fallback host configuration validated"
                    : "Contract B publisher companion configuration validated",
                    sourceID: bundle.sourceID,
                    cacheKey: bundle.cacheKey
                )
            )
            writer.write(
                NodeDiagnosticEvent(
                    timestamp: now(),
                    category: .runtime,
                    severity: .info,
                    code: .runtimeHostAdapterReady,
                    message: "Contract B bounded host adapter prepared",
                    sourceID: bundle.sourceID,
                    cacheKey: bundle.cacheKey,
                    localPort: launchPlan.environmentAdditions["DEV_HTTP_PORT"].flatMap(Int.init)
                )
            )
        }
        try Data(launchPlan.launcherScript.utf8).write(
            to: launcherURL,
            options: .atomic
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: launcherURL.path
        )

        writer.write(
            NodeDiagnosticEvent(
                timestamp: now(),
                category: .runtime,
                severity: .info,
                code: .runtimeLaunchStarted,
                message: "Launching bundled Node runtime",
                sourceID: bundle.sourceID,
                cacheKey: bundle.cacheKey,
                trustState: bundle.trustState.diagnosticState
            )
        )
        let pipe = Pipe()
        let portCapture = NodePortCapture()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            portCapture.append(data)
            writer.writeNodeOutput(data)
        }

        // Network preparation may have suspended this actor. Recheck both
        // identities after that suspension, immediately before spawning Node.
        try validateBundleForExecution(bundle)
        if let digest = bundle.secondarySHA256 {
            _ = try Self.checkedSecondaryURL(
                entry: validatedBundleData, directory: bundle.scriptURL.deletingLastPathComponent(),
                digest: digest, requiresPin: bundle.expectedSHA256 != nil || bundle.signingFingerprint != nil
            )
        }
        try Task.checkCancellation()
        let process = Process()
        let generation = UUID()
        processGeneration = generation
        process.executableURL = nodeExecutable
        process.arguments = [launcherURL.path]
        process.currentDirectoryURL = bundle.runtimeDirectory
        process.environment = try Self.sanitizedNodeEnvironment(
            bundlePath: executableBundleURL,
            runtimeDirectory: bundle.runtimeDirectory,
            temporaryDirectory: temporaryDirectory,
            contractAdditions: launchPlan.environmentAdditions
        )
        process.standardOutput = pipe
        process.standardError = pipe
        process.terminationHandler = { [weak self] terminatedProcess in
            let detail = "退出码 \(terminatedProcess.terminationStatus)"
            Task {
                await self?.handleUnexpectedTermination(
                    generation: generation,
                    detail: detail
                )
            }
        }
        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            writer.flushNodeOutput()
            writer.write(
                NodeDiagnosticEvent(
                    timestamp: now(),
                    category: .runtime,
                    severity: .error,
                    code: .runtimeLaunchFailed,
                    message: error.localizedDescription,
                    sourceID: bundle.sourceID,
                    cacheKey: bundle.cacheKey,
                    trustState: bundle.trustState.diagnosticState
                )
            )
            throw NodeBundleRuntimeError.nodeLaunchFailed(
                error.localizedDescription
            )
        }

        self.process = process
        outputPipe = pipe
        if contract == .hostIntegrated, let stateURL = launchPlan.stateFileURL,
           let token = launchPlan.environmentAdditions["OKVIDEO_CONTRACT_B_HOST_TOKEN"] {
            nativeHostTask = Task { [weak self] in
                await self?.serveNativeHost(
                    stateURL: URL(fileURLWithPath: stateURL.path + ".host"),
                    token: token, profileKey: profileNamespace.storageKey,
                    generation: generation, pid: process.processIdentifier
                )
            }
        }
        writer.write(
            NodeDiagnosticEvent(
                timestamp: now(),
                category: .runtime,
                severity: .info,
                code: .runtimeLaunchStarted,
                message: "Bundled Node process launched",
                sourceID: bundle.sourceID,
                cacheKey: bundle.cacheKey,
                trustState: bundle.trustState.diagnosticState,
                nodePID: process.processIdentifier
            )
        )

        let readinessDeadline = Date().addingTimeInterval(readinessTimeout)
        while Date() < readinessDeadline {
            try Task.checkCancellation()
            guard process.isRunning else {
                process.terminationHandler = nil
                stopProcess(publishing: nil)
                writer.write(
                    NodeDiagnosticEvent(
                        timestamp: now(),
                        category: .runtime,
                        severity: .error,
                        code: .runtimeExited,
                        message: "Node process exited before becoming ready",
                        sourceID: bundle.sourceID,
                        cacheKey: bundle.cacheKey,
                        nodePID: process.processIdentifier
                    )
                )
                throw NodeBundleRuntimeError.nodeLaunchFailed(
                    "进程在服务就绪前提前退出"
                )
            }
            let port: Int?
            switch launchPlan.contract {
            case .service:
                port = portCapture.port
            case .hostIntegrated:
                port = launchPlan.stateFileURL
                    .flatMap(ContractBListenerState.readValidated(from:))?
                    .port
            }
            if let port,
               let baseURL = URL(string: "http://127.0.0.1:\(port)/"),
               await isReady(baseURL, policy: launchPlan.readinessPolicy) {
                serviceBaseURL = baseURL
                publish(.running(baseURL))
                if launchPlan.contract == .hostIntegrated {
                    writer.write(
                        NodeDiagnosticEvent(
                            timestamp: now(),
                            category: .runtime,
                            severity: .info,
                            code: .runtimeListenerObserved,
                            message: "Contract B managed configuration listener observed",
                            sourceID: bundle.sourceID,
                            cacheKey: bundle.cacheKey,
                            nodePID: process.processIdentifier,
                            localPort: port
                        )
                    )
                    writer.write(
                        NodeDiagnosticEvent(
                            timestamp: now(),
                            category: .runtime,
                            severity: .info,
                            code: .runtimeCapabilityValidated,
                            message: "Contract B configuration capability validated",
                            sourceID: bundle.sourceID,
                            cacheKey: bundle.cacheKey,
                            nodePID: process.processIdentifier,
                            localPort: port
                        )
                    )
                }
                writer.write(
                    NodeDiagnosticEvent(
                        timestamp: now(),
                        category: .runtime,
                        severity: .info,
                        code: .runtimeReady,
                        message: launchPlan.contract == .service
                            ? "Node runtime health check succeeded"
                            : "Node runtime host capability check succeeded",
                        sourceID: bundle.sourceID,
                        cacheKey: bundle.cacheKey,
                        trustState: bundle.trustState.diagnosticState,
                        nodePID: process.processIdentifier,
                        localPort: port
                    )
                )
                startHealthMonitor(
                    generation: generation,
                    baseURL: baseURL,
                    readinessPolicy: launchPlan.readinessPolicy
                )
                return baseURL
            }
            try await Task.sleep(
                nanoseconds: UInt64(readinessPollInterval * 1_000_000_000)
            )
        }

        process.terminationHandler = nil
        stopProcess(publishing: nil)
        writer.write(
            NodeDiagnosticEvent(
                timestamp: now(),
                category: .runtime,
                severity: .error,
                code: .runtimeLaunchFailed,
                message: "Node runtime did not become ready before timeout",
                sourceID: bundle.sourceID,
                cacheKey: bundle.cacheKey
            )
        )
        if launchPlan.contract == .hostIntegrated {
            throw NodeBundleRuntimeError.contractBReadinessFailed
        }
        throw NodeBundleRuntimeError.nodeLaunchFailed("资源服务启动超时")
    }

    private func isReady(
        _ baseURL: URL,
        policy: NodeRuntimeReadinessPolicy
    ) async -> Bool {
        do {
            let path: String
            let maximumResponseBytes: Int
            switch policy {
            case .serviceHealthIdentity:
                path = "health"
                maximumResponseBytes = 1_024
            case .hostIntegratedConfiguration:
                path = "config"
                maximumResponseBytes = Self.maximumConfigurationSize
            }
            let response = try await localHTTPClient.send(
                HTTPRequest(
                    url: baseURL.appendingPathComponent(path),
                    timeout: 2,
                    maximumResponseBytes: maximumResponseBytes,
                    maximumRedirects: 0,
                    retryPolicy: .none
                )
            )
            switch policy {
            case .serviceHealthIdentity:
                guard let object = try JSONSerialization.jsonObject(with: response.body)
                    as? [String: Any] else {
                    return false
                }
                return object["ok"] as? Bool == true
                    && object["name"] as? String == "CatVodSpiderios"
            case .hostIntegratedConfiguration:
                let normalized = try Self.normalizeConfiguration(response.body)
                _ = try ConfigurationParser().parse(normalized)
                return true
            }
        } catch {
            return false
        }
    }

    func setNativePlaybackHandler(_ handler: @escaping NodePlaybackHost.Handler) {
        nativePlaybackHandler = handler
    }

    /// Runs before configuration readiness: publishers may await a native
    /// Cookie/UA call inside start(). Waiting until /config succeeds deadlocks.
    private func serveNativeHost(stateURL: URL, token: String, profileKey: String,
                                 generation: UUID, pid: Int32) async {
        struct State: Decodable { let pid: Int32; let port: Int; let token: String }
        struct Message: Decodable { let id: String; let action: String; let opt: JSONValue }
        while !Task.isCancelled, processGeneration == generation, process?.isRunning == true {
            do {
                guard let bytes = try? Data(contentsOf: stateURL), bytes.count <= 4096,
                      let state = try? JSONDecoder().decode(State.self, from: bytes),
                      state.pid == pid, state.token == token, (1...65535).contains(state.port),
                      let endpoint = URL(string: "http://127.0.0.1:\(state.port)/native-host") else {
                    try await Task.sleep(nanoseconds: 100_000_000)
                    continue
                }
                let headers: HTTPHeaders = ["X-OKVideo-Host-Capability": token]
                let response = try await localHTTPClient.send(HTTPRequest(url: endpoint,
                    headers: headers, timeout: 4, maximumResponseBytes: 16384,
                    maximumRedirects: 0, retryPolicy: .none))
                try Task.checkCancellation()
                guard processGeneration == generation else { return }
                if response.statusCode == 200,
                   let message = try? JSONDecoder().decode(Message.self, from: response.body),
                   UUID(uuidString: message.id) != nil,
                   ["getCookie", "setCookie", "getUserAgent", "getPlayInfo", "clearDanmu", "danmuPush"].contains(message.action) {
                    let result: JSONValue
                    if ["getPlayInfo", "clearDanmu", "danmuPush"].contains(message.action) {
                        var options = message.opt.objectValue ?? [:]
                        // This URL comes from the attested runtime generation,
                        // never from the provider's /msg payload.
                        options["runtimeBaseURL"] = serviceBaseURL.map { .string($0.absoluteString) } ?? .null
                        result = await nativePlaybackHandler?(message.action, .object(options), profileKey)
                            ?? NodePlaybackHost.failure
                    } else {
                        let profile = try await NodeWebProfile.profile(key: profileKey)
                        result = await profile.respond(action: message.action, options: message.opt)
                    }
                    try Task.checkCancellation()
                    guard processGeneration == generation else { return }
                    let encoded = try JSONEncoder().encode(result)
                    let reply = encoded.count <= 65_536 ? encoded : try JSONEncoder().encode(NodePlaybackHost.failure)
                    _ = try await localHTTPClient.send(HTTPRequest(
                        url: endpoint.appendingPathComponent(message.id), method: .post,
                        headers: headers, body: reply, timeout: 2,
                        maximumResponseBytes: 4096, maximumRedirects: 0, retryPolicy: .none))
                } else {
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
            } catch {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private func stopProcess(publishing newStatus: NodeRuntimeStatus?) {
        nativeHostTask?.cancel()
        nativeHostTask = nil
        healthMonitorTask?.cancel()
        healthMonitorTask = nil
        profileMonitorTask?.cancel()
        profileMonitorTask = nil
        process?.terminationHandler = nil
        playbackLeases.removeAll()
        stopRequestedAfterPlayback = false
        if let process, process.isRunning {
            process.terminate()
        }
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        activeDiagnosticWriter?.flushNodeOutput()
        outputPipe = nil
        process = nil
        activeBundleCacheKey = nil
        activeProfileStorageKey = nil
        activeProfileURL = nil
        activeRuntimeContract = nil
        removeActiveContractArtifacts()
        serviceBaseURL = nil
        if let newStatus {
            publish(newStatus)
        }
    }

    private func handleUnexpectedTermination(
        generation: UUID,
        detail: String
    ) {
        guard generation == processGeneration else { return }
        guard case .running = status else { return }
        nativeHostTask?.cancel()
        nativeHostTask = nil
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        activeDiagnosticWriter?.flushNodeOutput()
        activeDiagnosticWriter?.write(
            NodeDiagnosticEvent(
                timestamp: now(),
                category: .runtime,
                severity: .error,
                code: .runtimeExited,
                message: detail,
                nodePID: process?.processIdentifier
            )
        )
        outputPipe = nil
        process = nil
        playbackLeases.removeAll()
        stopRequestedAfterPlayback = false
        activeBundleCacheKey = nil
        activeProfileStorageKey = nil
        activeProfileURL = nil
        activeRuntimeContract = nil
        removeActiveContractArtifacts()
        serviceBaseURL = nil
        healthMonitorTask?.cancel()
        healthMonitorTask = nil
        activeDiagnosticWriter?.write(
            NodeDiagnosticEvent(
                timestamp: now(),
                category: .runtime,
                severity: .warning,
                code: .runtimeEndpointInvalidated,
                message: "Node runtime endpoint invalidated after process exit"
            )
        )
        scheduleRestart(reason: detail)
    }

    private func removeActiveContractArtifacts() {
        for url in activeContractCleanupURLs {
            try? FileManager.default.removeItem(at: url)
        }
        activeContractCleanupURLs = []
    }

    private func startHealthMonitor(
        generation: UUID,
        baseURL: URL,
        readinessPolicy: NodeRuntimeReadinessPolicy
    ) {
        healthMonitorTask?.cancel()
        healthMonitorTask = Task { [weak self] in
            var consecutiveFailures = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, let self else { return }
                let healthy = await self.isHealthy(
                    baseURL,
                    policy: readinessPolicy
                )
                if healthy {
                    consecutiveFailures = 0
                } else {
                    consecutiveFailures += 1
                    if consecutiveFailures >= 2 {
                        await self.handleHealthFailure(generation: generation)
                        return
                    }
                }
            }
        }
    }

    /// Startup validates the complete `/config` catalogue once. Runtime
    /// liveness must use CatPawOpen's lightweight `/check`; reparsing a full
    /// catalogue every five seconds is both wasteful and can trigger profile
    /// work in third-party bundles. A precise 404 keeps compatibility with
    /// legacy host-integrated bundles that predate `/check`.
    private func isHealthy(
        _ baseURL: URL,
        policy: NodeRuntimeReadinessPolicy
    ) async -> Bool {
        guard policy == .hostIntegratedConfiguration else {
            return await isReady(baseURL, policy: policy)
        }
        do {
            let response = try await localHTTPClient.send(
                HTTPRequest(
                    url: baseURL.appendingPathComponent("check"),
                    timeout: 2,
                    maximumResponseBytes: 1_024,
                    maximumRedirects: 0,
                    retryPolicy: .none,
                    allowsNonSuccessfulStatus: true
                )
            )
            if response.statusCode == 404 {
                return await isReady(
                    baseURL,
                    policy: .hostIntegratedConfiguration
                )
            }
            guard (200...299).contains(response.statusCode),
                  let object = try JSONSerialization.jsonObject(
                    with: response.body
                  ) as? [String: Any] else {
                return false
            }
            if let running = object["run"] as? Bool { return running }
            if let okay = object["ok"] as? Bool { return okay }
            return false
        } catch {
            return false
        }
    }

    private func startProfileMonitor(
        generation: UUID,
        profileURL: URL?,
        storageKey: String
    ) {
        profileMonitorTask?.cancel()
        guard let profileURL else { return }
        let initial = NodeProfileRevisionSnapshot(
            storageKey: storageKey,
            revision: Self.profileRevision(at: profileURL)
        )
        publishProfileRevision(initial)
        profileMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                await self.pollProfileRevision(
                    generation: generation,
                    profileURL: profileURL,
                    storageKey: storageKey
                )
            }
        }
    }

    private func pollProfileRevision(
        generation: UUID,
        profileURL: URL,
        storageKey: String
    ) {
        guard generation == processGeneration,
              activeProfileStorageKey == storageKey else { return }
        publishProfileRevision(
            NodeProfileRevisionSnapshot(
                storageKey: storageKey,
                revision: Self.profileRevision(at: profileURL)
            )
        )
    }

    private func handleHealthFailure(generation: UUID) {
        guard generation == processGeneration else { return }
        guard case .running = status else { return }
        activeDiagnosticWriter?.write(
            NodeDiagnosticEvent(
                timestamp: now(),
                category: .runtime,
                severity: .warning,
                code: .runtimeHealthFailed,
                message: "Node runtime failed consecutive health checks"
            )
        )
        stopProcess(publishing: nil)
        scheduleRestart(reason: "连续健康检查失败")
    }

    private func scheduleRestart(reason: String) {
        guard restartTask == nil, desiredBundle != nil else { return }
        guard restartAttempt < Self.restartDelays.count else {
            activeDiagnosticWriter?.write(
                NodeDiagnosticEvent(
                    timestamp: now(),
                    category: .runtime,
                    severity: .error,
                    code: .runtimeRestartExhausted,
                    message: reason
                )
            )
            publish(.failed(
                NodeBundleRuntimeError.nodeExitedUnexpectedly(
                    "已完成 \(Self.restartDelays.count) 次恢复尝试：\(reason)"
                ).localizedDescription
            ))
            return
        }
        let attempt = restartAttempt + 1
        restartAttempt = attempt
        let delay = Self.restartDelays[attempt - 1]
        activeDiagnosticWriter?.write(
            NodeDiagnosticEvent(
                timestamp: now(),
                category: .runtime,
                severity: .warning,
                code: .runtimeRestartScheduled,
                message: "Node runtime restart scheduled after failure"
            )
        )
        publish(.restarting(attempt: attempt, reason: reason))
        restartTask = Task { [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(delay * 1_000_000_000)
            )
            guard !Task.isCancelled else { return }
            await self?.performRestart(attempt: attempt)
        }
    }

    private func performRestart(attempt: Int) async {
        restartTask = nil
        guard case .restarting(let currentAttempt, _) = status,
              currentAttempt == attempt,
              let bundle = desiredBundle,
              let profileNamespace = desiredProfileNamespace else { return }
        do {
            _ = try await ensureReady(
                source: .cached(bundle, profileNamespace),
                automaticRestart: true
            )
        } catch {
            stopProcess(publishing: nil)
            scheduleRestart(reason: error.localizedDescription)
        }
    }

    private func publish(_ newStatus: NodeRuntimeStatus) {
        status = newStatus
        for continuation in statusContinuations.values {
            continuation.yield(newStatus)
        }
    }

    private func publishProfileRevision(_ snapshot: NodeProfileRevisionSnapshot) {
        guard snapshot != lastProfileRevisionSnapshot else { return }
        lastProfileRevisionSnapshot = snapshot
        for continuation in profileRevisionContinuations.values {
            continuation.yield(snapshot)
        }
    }

    private func removeStatusContinuation(_ id: UUID) {
        statusContinuations[id] = nil
    }

    private func removeProfileRevisionContinuation(_ id: UUID) {
        profileRevisionContinuations[id] = nil
    }

    private func validateBundleForExecution(_ bundle: CachedBundle) throws {
        let data = try Data(contentsOf: bundle.scriptURL, options: .mappedIfSafe)
        try Self.validateBundleDataForExecution(
            data,
            expectedMD5: bundle.md5,
            expectedInternalSHA256: bundle.sha256,
            trustedSHA256: bundle.expectedSHA256,
            finalChecksumURL: bundle.finalChecksumURL,
            finalScriptURL: bundle.finalScriptURL
        )
    }

    private func nodeExecutableURL() throws -> URL {
        #if DEBUG || OKVIDEO_PERFORMANCE_TEST
        if let nodeExecutableOverride {
            guard FileManager.default.isExecutableFile(
                atPath: nodeExecutableOverride.path
            ) else {
                throw NodeBundleRuntimeError.invalidNodeEnvironment(
                    "测试/Debug 指定的 Node 不可执行"
                )
            }
            return nodeExecutableOverride
        }
        #endif

        guard let resources = Bundle.main.resourceURL else {
            throw NodeBundleRuntimeError.bundledNodeMissing
        }
        let resourceRoot = resources.resolvingSymlinksInPath()
        let executable = resources
            .appendingPathComponent("NodeRuntime", isDirectory: true)
            .appendingPathComponent("node")
            .resolvingSymlinksInPath()
        let allowedPrefix = resourceRoot.path.hasSuffix("/")
            ? resourceRoot.path
            : resourceRoot.path + "/"
        guard executable.path.hasPrefix(allowedPrefix) else {
            throw NodeBundleRuntimeError.invalidNodeEnvironment(
                "NodeRuntime/node 解析到 App Bundle 之外"
            )
        }
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw NodeBundleRuntimeError.bundledNodeMissing
        }
        return executable
    }

    private static func port(fromLogAt url: URL) -> Int? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return nil
        }
        let suffix = data.suffix(256 * 1_024)
        guard let text = String(data: suffix, encoding: .utf8) else {
            return nil
        }
        let pattern = #"http://127\.0\.0\.1:(\d+)"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.matches(
                in: text,
                range: NSRange(text.startIndex..., in: text)
              ).last,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Int(text[range])
    }

}
