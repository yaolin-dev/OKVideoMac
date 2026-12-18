@testable import OKVideoMac
import Foundation
import OKVideoCore

/// One explicitly owned session in the upstream Spider API. This transport
/// does not interpret provider logs, recreate failed actions, or claim that an
/// empty action response means a native dialog has finished.
actor FongMiSpiderSession {
    struct Descriptor: Equatable, Sendable {
        let api: String
        let ext: String
        let jar: String
        var configurationID: String? = nil
    }

    enum Failure: Error, LocalizedError, Equatable {
        case invalidEndpoint, invalidResponse, busy, closed, expired, timedOut
        case server(Int)
        case provider(String)
        var errorDescription: String? {
            switch self {
            case .invalidEndpoint: return "FongMi 兼容引擎地址无效"
            case .invalidResponse: return "FongMi 兼容引擎返回了无效响应"
            case .busy: return "此兼容会话正在处理上一项操作"
            case .closed: return "兼容会话已结束，请重新打开站点"
            case .expired: return "兼容会话已过期，请重新打开站点"
            case .timedOut: return "兼容引擎请求超时"
            case .server(let code): return "兼容引擎请求失败（HTTP \(code)）"
            case .provider(let message): return "Spider 错误：" + LogRedactor.text(message)
            }
        }
    }

    private let endpoint: URL
    private let http: any HTTPClient
    private let pollNanoseconds: UInt64
    private let deadlineSeconds: TimeInterval
    private var sessionID: String?
    private var descriptor: Descriptor?
    private var inFlight = false
    private var ended = false

    init(endpoint: URL, http: any HTTPClient = URLSessionHTTPClient(),
         pollNanoseconds: UInt64 = 150_000_000, deadlineSeconds: TimeInterval = 65) throws {
        guard let parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
              parts.scheme == "http", parts.host == "127.0.0.1",
              let port = parts.port, (1...65535).contains(port),
              parts.user == nil, parts.password == nil, parts.query == nil,
              parts.fragment == nil, parts.path.isEmpty || parts.path == "/" else {
            throw Failure.invalidEndpoint
        }
        self.endpoint = endpoint.appendingPathComponent("spider-api")
        self.http = http
        self.pollNanoseconds = pollNanoseconds
        self.deadlineSeconds = max(0.05, min(300, deadlineSeconds))
    }

    func load(_ next: Descriptor) async throws {
        guard !ended else { throw Failure.closed }
        guard !inFlight else { throw Failure.busy }
        guard !next.api.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty else {
            throw Failure.invalidResponse
        }
        if descriptor == next { return }
        inFlight = true
        defer { inFlight = false }
        do {
            try Task.checkCancellation()
            if sessionID == nil {
                let response = try await request(body: .object([:]))
                guard let key = response["session"]?.stringValue,
                      UUID(uuidString: key) != nil else { throw Failure.invalidResponse }
                // close() can race the allocation request. Always dispose the
                // returned server session before reporting cancellation.
                if ended || Task.isCancelled {
                    await dispose(key)
                    throw CancellationError()
                }
                sessionID = key
            }
            let value = try await perform(path: "load", body: .object([
                "api": .string(next.api), "ext": .string(next.ext), "jar": .string(next.jar),
                "timeout": .integer(Int64(ceil(deadlineSeconds)))
            ]))
            guard value["state"]?.stringValue == "loaded" else { throw Failure.invalidResponse }
            descriptor = next
        } catch {
            await invalidate()
            throw error
        }
    }

    func call(method: String, arguments: [JSONValue]) async throws -> JSONValue {
        guard !ended, descriptor != nil, sessionID != nil else { throw Failure.closed }
        guard !inFlight else { throw Failure.busy }
        inFlight = true
        defer { inFlight = false }
        do {
            let response = try await perform(path: "run", body: .object([
                "method": .string(method), "args": .array(arguments),
                "timeout": .integer(Int64(ceil(deadlineSeconds)))
            ]))
            guard response["state"]?.stringValue == "done",
                  let result = response["result"] else { throw Failure.invalidResponse }
            guard case .string(let text) = result else { return result }
            if text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty { return .string(text) }
            // JSON values (including null and scalars) keep their meaning.
            // Legacy plain-text action results remain plain text.
            return (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? result
        } catch {
            if Task.isCancelled || error is CancellationError || error as? Failure == .timedOut
                || error as? Failure == .expired {
                await invalidate()
            }
            throw error
        }
    }

    /// Upstream expires idle sessions. Keep leased proxy providers alive using
    /// the read-only snapshot endpoint; never replay a provider operation.
    func keepAlive() async throws {
        guard !ended, let key = sessionID else { throw Failure.closed }
        _ = try await request(key: key)
        try validateCurrent(key)
    }

    func close() async {
        ended = true
        await invalidate()
    }

    private func perform(path: String, body: JSONValue) async throws -> [String: JSONValue] {
        guard let key = sessionID, !ended else { throw Failure.closed }
        let started = ProcessInfo.processInfo.systemUptime
        return try await withTaskCancellationHandler {
            var snapshot = try await request(path: path, body: body, key: key)
            while ["loading", "running"].contains(snapshot["state"]?.stringValue ?? "") {
                try validateCurrent(key)
                guard ProcessInfo.processInfo.systemUptime - started < deadlineSeconds else {
                    throw Failure.timedOut
                }
                try await Task.sleep(nanoseconds: pollNanoseconds)
                snapshot = try await request(key: key)
            }
            try validateCurrent(key)
            switch snapshot["state"]?.stringValue {
            case "loaded", "done": return snapshot
            case "cancelled": throw CancellationError()
            case "error":
                let message = [snapshot["error"]?.stringValue, snapshot["result"]?.stringValue]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
                throw Failure.provider(String((message ?? "站点调用失败，兼容引擎未提供错误详情").prefix(4096)))
            default: throw Failure.invalidResponse
            }
        } onCancel: { [weak self] in
            // Send cancellation even if the caller is currently waiting on
            // HTTP. Never let cancellation migrate to a replacement session.
            Task { await self?.cancel(key) }
        }
    }

    private func validateCurrent(_ key: String) throws {
        try Task.checkCancellation()
        guard !ended, sessionID == key else { throw CancellationError() }
    }

    private func cancel(_ key: String) async {
        guard sessionID == key else { return }
        _ = try? await request(path: "cancel", body: .object([:]), key: key, timeout: 3)
    }

    private func invalidate() async {
        guard let old = sessionID else { descriptor = nil; return }
        sessionID = nil
        descriptor = nil
        await dispose(old)
    }

    private func dispose(_ key: String) async {
        // Cleanup must survive cancellation of the operation that owns it.
        let endpoint = endpoint, http = http
        await Task.detached {
            _ = try? await http.send(HTTPRequest(url: endpoint, method: .delete,
                headers: ["X-Spider-Session": key], timeout: 3,
                maximumResponseBytes: 64 * 1024, earlyResponseLimitBytes: 64 * 1024,
                maximumRedirects: 0, retryPolicy: .none))
        }.value
    }

    private func request(path: String = "", body: JSONValue? = nil, key: String? = nil,
                         timeout: TimeInterval = 8) async throws -> [String: JSONValue] {
        // NanoHTTPD defaults request text to ASCII unless a charset is supplied.
        // JSONEncoder emits UTF-8, including non-ASCII keywords and extensions.
        var headers = ["Content-Type": "application/json; charset=UTF-8"]
        if let key { headers["X-Spider-Session"] = key }
        let result = try await http.send(HTTPRequest(
            url: path.isEmpty ? endpoint : endpoint.appendingPathComponent(path),
            method: body == nil ? .get : .post, headers: HTTPHeaders(headers),
            body: try body.map { try JSONEncoder().encode($0) }, timeout: timeout,
            maximumResponseBytes: 8 * 1024 * 1024, earlyResponseLimitBytes: 8 * 1024 * 1024,
            maximumRedirects: 0, retryPolicy: .none, allowsNonSuccessfulStatus: true))
        if result.statusCode == 403 { throw Failure.expired }
        guard result.statusCode == 200 else { throw Failure.server(result.statusCode) }
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: result.body),
              case .object(let object) = value else { throw Failure.invalidResponse }
        return object
    }
}
