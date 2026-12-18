import Foundation
import OKVideoCore

enum BridgeLiveDanmaku {
    typealias Invoke = @Sendable (String, [JSONValue]) async throws -> JSONValue

    static func subscribe(url: URL, pollDelayNanoseconds: UInt64 = 350_000_000,
                          invoke: @escaping Invoke) -> LiveDanmakuSubscription {
        let token = UUID().uuidString
        var receiver: AsyncThrowingStream<LiveDanmakuEvent, Error>.Continuation!
        let events = AsyncThrowingStream<LiveDanmakuEvent, Error>(bufferingPolicy: .bufferingNewest(256)) { receiver = $0 }
        let sink = receiver!
        let task = Task {
            var attemptedOpen = false
            defer {
                // Cancellation must not cancel the cleanup request. Android
                // also expires an abandoned channel when the host disappears.
                if attemptedOpen { Task.detached { _ = try? await invoke("danmakuClose", [.string(token)]) } }
            }
            do {
                try Task.checkCancellation()
                attemptedOpen = true
                let opened = try await invoke("danmakuOpen", [.string(token), .string(url.absoluteString)])
                guard opened.objectValue?["subscription"]?.stringValue == token else { throw AppError.spider("实时弹幕订阅响应无效") }
                while true {
                    try Task.checkCancellation()
                    let response = try await invoke("danmakuPoll", [.string(token)])
                    try Task.checkCancellation()
                    guard case .array(let values)? = response.objectValue?["events"], values.count <= 128,
                          case .bool(let closed)? = response.objectValue?["closed"] else { throw AppError.spider("实时弹幕消息响应无效") }
                    for value in values { sink.yield(try LiveDanmakuEvent.parse(value)) }
                    if closed { sink.finish(); return }
                    try await Task.sleep(nanoseconds: pollDelayNanoseconds)
                }
            } catch is CancellationError { sink.finish() }
            catch { sink.finish(throwing: error) }
        }
        sink.onTermination = { _ in task.cancel() }
        return LiveDanmakuSubscription(events: events) { task.cancel(); sink.finish() }
    }
}
