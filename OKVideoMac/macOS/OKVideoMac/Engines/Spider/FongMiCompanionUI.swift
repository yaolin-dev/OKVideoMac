@testable import OKVideoMac
import Foundation
import OKVideoCore

/// Reuses the host's existing interaction handle and display/input lease. A
/// worker returning an empty string is never treated as a saved configuration.
actor FongMiCompanionUI {
    struct Request: Sendable {
        let id: UUID
        let owner: String
        let configurationID: String
        let siteKey: String
        let kind: ConfigurationInteraction.ActionKind
        let endpoint: FongMiRuntimeEndpoint
        let baselineWindow: String
        let waitsForWindow: Bool
    }
    private struct Record {
        let request: Request
        let worker: Task<JSONValue, Error>
        var result: Result<JSONValue, Error>?
        var returnedAt: TimeInterval?
        var window: String
        var generation = 1
        var presented = false
        var confirmed = false
        var cancelled = false
    }
    private let runtime: FongMiCompanionRuntime
    private let now: @Sendable () -> TimeInterval
    private var records: [UUID: Record] = [:]
    private var active: UUID?
    init(runtime: FongMiCompanionRuntime, now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.runtime = runtime; self.now = now
    }

    func has(_ id: UUID) -> Bool { records[id] != nil }
    func isBusy() -> Bool { active != nil }
    static func focusedWindow(_ dump: String) -> String? {
        guard let line = dump.components(separatedBy: .newlines).first(where: { $0.contains("mCurrentFocus=Window{") }),
              let start = line.range(of: "Window{"), let end = line[start.upperBound...].firstIndex(of: "}") else { return nil }
        return String(line[start.lowerBound...end])
    }
    static func baseWindow(_ dump: String) -> String? {
        let blocks = dump.components(separatedBy: "  Window #")
        for block in blocks.dropFirst() {
            guard let line = block.components(separatedBy: .newlines).first,
                  line.contains(FongMiCompanionRuntime.package + "/"),
                  block.contains("ty=BASE_APPLICATION") || block.range(of: #"ty=1[ }\n]"#, options: .regularExpression) != nil,
                  let start = line.range(of: "Window{"), let end = line[start.upperBound...].firstIndex(of: "}") else { continue }
            return String(line[start.lowerBound...end])
        }
        return nil
    }
    private func windows(_ endpoint: FongMiRuntimeEndpoint) async throws -> String {
        try await runtime.adb(endpoint, arguments: ["shell", "dumpsys", "window"])
    }
    func focus(_ endpoint: FongMiRuntimeEndpoint) async throws -> String {
        let dump = try await windows(endpoint)
        guard let window = Self.focusedWindow(dump) else { throw AppError.spider("兼容引擎尚未显示可交互窗口，请稍后重试") }
        return window
    }
    func prepare(id: UUID, owner: String, configurationID: String, siteKey: String,
                 kind: ConfigurationInteraction.ActionKind, endpoint: FongMiRuntimeEndpoint, waitsForWindow: Bool = true) async throws -> Request {
        guard active == nil else { throw AppError.spider("请先完成或关闭当前配置操作") }
        active = id
        do {
            try await runtime.foreground(endpoint)
            var baseline: String?
            var orphanBacks = 0
            for _ in 0..<20 {
                let dump = try await windows(endpoint)
                if let focused = Self.focusedWindow(dump), let base = Self.baseWindow(dump),
                   focused.contains(FongMiCompanionRuntime.package + "/") {
                    if focused == base { baseline = base; break }
                    // Only orphaned windows in the owned upstream package are
                    // retired. An active request was rejected before this loop.
                    guard orphanBacks < 8 else { break }
                    _ = try await runtime.adb(endpoint, arguments: ["shell", "input", "keyevent", "4"])
                    orphanBacks += 1
                }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            guard let baseline, active == id else {
                throw AppError.spider("兼容引擎未能显示主窗口，请检查并关闭系统提示后重试")
            }
            try await runtime.foreground(endpoint, resumeLifecycle: true)
            // Activity resume can briefly report mCurrentFocus=null. Wait
            // for our observed main window without treating another window as
            // the baseline or sending input during the transition.
            var resumed = false
            for _ in 0..<20 {
                try Task.checkCancellation()
                guard active == id else { throw CancellationError() }
                let dump = try await windows(endpoint)
                if Self.focusedWindow(dump) == baseline { resumed = true; break }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            guard resumed else { throw AppError.spider("兼容引擎主窗口尚未就绪，请稍后重试") }
            return Request(id: id, owner: owner, configurationID: configurationID, siteKey: siteKey,
                kind: kind, endpoint: endpoint, baselineWindow: baseline, waitsForWindow: waitsForWindow)
        } catch { if active == id { active = nil }; throw error }
    }
    func attach(_ request: Request, worker: Task<JSONValue, Error>) throws {
        guard active == request.id else { worker.cancel(); throw CancellationError() }
        if records.count > 32 { records = records.filter { !$0.value.confirmed && !$0.value.cancelled } }
        records[request.id] = Record(request: request, worker: worker, window: request.baselineWindow)
        Task {
            let result = await worker.result
            self.record(result, id: request.id)
        }
    }
    private func record(_ result: Result<JSONValue, Error>, id: UUID) {
        records[id]?.result = result
        records[id]?.returnedAt = now()
    }
    static func isEmptyResult(_ value: JSONValue) -> Bool {
        value == .null || value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
    }
    func awaitsDeferredWindow(_ id: UUID) -> Bool {
        guard let record = records[id], !record.presented, record.request.waitsForWindow,
              let result = record.result, case .success(let value) = result else { return false }
        return Self.isEmptyResult(value)
    }
    func snapshot(_ id: UUID) async throws -> AndroidBridgeUIState {
        guard let record = records[id] else { throw CancellationError() }
        if !record.confirmed && !record.cancelled {
            let dump = try await windows(record.request.endpoint)
            // Window transitions are not terminal failures. Clear the
            // active surface until focus returns; confirmation cannot use a
            // stale main-window observation while focus is absent.
            let window = Self.focusedWindow(dump) ?? ""
            guard records[id] != nil else { throw CancellationError() }
            if records[id]?.window != window {
                records[id]?.window = window; records[id]?.generation += 1
            }
            // System permission windows and a recreated main window do not
            // prove that the provider has presented its configuration form.
            if window.contains(FongMiCompanionRuntime.package + "/"),
               window != record.request.baselineWindow,
               (window != Self.baseWindow(dump)
                || window.split(separator: " ").last != record.request.baselineWindow.split(separator: " ").last) {
                records[id]?.presented = true
            }
        }
        if awaitsDeferredWindow(id), let returnedAt = records[id]?.returnedAt, now() - returnedAt >= 120 {
            throw AppError.spider("配置界面未在等待时间内打开，请关闭后重试")
        }
        return try state(id)
    }
    func resultIfUnpresented(_ id: UUID) throws -> JSONValue? {
        guard let record = records[id], !record.presented, let returnedAt = record.returnedAt,
              now() - returnedAt >= 0.75 else { return nil }
        if awaitsDeferredWindow(id) { return nil }
        // A completed, failed worker with no window has no UI left to cancel.
        // Retiring its record here also keeps the caller's cleanup from stopping
        // the shared host and discarding the other providers' in-memory state.
        if case .failure(let error) = record.result {
            finishUnpresented(id)
            throw error
        }
        return try record.result?.get()
    }
    func isPresented(_ id: UUID) -> Bool { records[id]?.presented == true }
    func finishUnpresented(_ id: UUID) {
        records.removeValue(forKey: id)
        if active == id { active = nil }
    }
    func confirm(_ id: UUID) async throws -> AndroidBridgeUIState {
        _ = try await snapshot(id)
        guard var record = records[id], active == id, !record.cancelled else { throw CancellationError() }
        guard record.presented, record.window == record.request.baselineWindow else {
            throw AppError.spider("请先在兼容界面中保存并关闭当前窗口，再点击完成读取配置")
        }
        guard let result = record.result else { throw AppError.spider("配置操作仍在处理中，请稍后完成") }
        _ = try result.get()
        record.confirmed = true; record.generation += 1
        records[id] = record; active = nil
        return try state(id)
    }
    func cancel(_ id: UUID) async throws {
        guard var record = records[id] else { if active == id { active = nil }; return }
        guard !record.cancelled, !record.confirmed else { return }
        record.cancelled = true; records[id] = record; record.worker.cancel()
        // Empty-returning providers can still have deferred work. Stop only
        // the exact owned process, without sending Back to a foreign window.
        defer { if active == id { active = nil } }
        try await runtime.stop(record.request.endpoint)
    }
    func close() async {
        if let active { try? await cancel(active) }
        records.values.forEach { $0.worker.cancel() }; records.removeAll(); active = nil
    }
    func completion(_ id: UUID) async throws -> ConfigurationInteractionTerminalResponse {
        let started = ProcessInfo.processInfo.systemUptime
        while true {
            try Task.checkCancellation()
            guard let record = records[id], !record.cancelled else { throw CancellationError() }
            if record.confirmed, let result = record.result {
                return ConfigurationInteractionTerminalResponse(requestID: id, outcome: .succeeded,
                    providerResult: try result.get(), error: nil, httpStatusCode: 200, refreshPerformed: false)
            }
            if ProcessInfo.processInfo.systemUptime-started > 600 {
                try? await cancel(id); throw AppError.spider("配置操作已超时，请重新打开")
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }
    private func state(_ id: UUID) throws -> AndroidBridgeUIState {
        guard let record = records[id] else { throw CancellationError() }
        let terminal = record.confirmed || record.cancelled
        var value: [String: JSONValue] = [
            "interactionID": .string(id.uuidString), "revision": .integer(Int64(record.generation)),
            "generation": .integer(Int64(record.generation)), "kind": .string(record.request.kind.rawValue),
            "phase": .string(record.confirmed ? "completed" : record.cancelled ? "cancelled" : record.presented ? "form" : "invoking"),
            "outcome": .string(record.confirmed ? "succeeded" : record.cancelled ? "cancelled" : "pending"),
            "terminal": .bool(terminal), "workerReturned": .bool(record.result != nil),
            "providerOwnerID": .string(record.request.owner), "configurationID": .string(record.request.configurationID),
            "siteKey": .string(record.request.siteKey), "surfaceActive": .bool(!terminal && record.presented && record.window.contains(FongMiCompanionRuntime.package + "/")),
            "surfaceRequestScoped": .bool(true), "surfaceInteractionID": .string(id.uuidString),
            "surfaceMode": .string("providerWindow"), "surfacePresentationMode": .string("fullDisplay"),
            "surfaceWindowID": .string(record.window), "surfaceWindowRevision": .integer(Int64(record.generation)),
            "surfaceFallbackReason": .string("upstreamCompanion"),
            "confirmationAccepted": .bool(record.confirmed), "userConfirmed": .bool(record.confirmed)
        ]
        if record.confirmed { value["completionSource"] = .string("userConfirmed") }
        return try JSONDecoder().decode(AndroidBridgeUIState.self, from: JSONEncoder().encode(value))
    }
}
