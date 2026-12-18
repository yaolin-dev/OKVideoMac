import Foundation
import OKVideoCore

@MainActor
final class LiveDanmakuPlaybackSession {
    typealias Subscribe = @MainActor (URL) async throws -> LiveDanmakuSubscription
    enum Update {
        case timeline(DanmakuTimeline)
        case status(LiveDanmakuEvent.State, String)
        case failed(String)
        case ended
    }
    let id = UUID()
    private let source: URL
    private let subscribe: Subscribe
    private let snapshot: @MainActor () -> PlayerSnapshot
    private let onUpdate: @MainActor (Update) -> Void
    private let flushDelay: UInt64
    private var task: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    private var subscription: LiveDanmakuSubscription?
    private var pending: [DanmakuComment] = []
    private var buffer = LiveDanmakuTimelineBuffer()
    private var closed = false

    init(source: URL, subscribe: @escaping Subscribe,
         snapshot: @escaping @MainActor () -> PlayerSnapshot,
         flushDelayNanoseconds: UInt64 = 100_000_000,
         onUpdate: @escaping @MainActor (Update) -> Void) {
        self.source = source; self.subscribe = subscribe; self.snapshot = snapshot
        self.flushDelay = flushDelayNanoseconds; self.onUpdate = onUpdate
    }
    deinit { task?.cancel(); flushTask?.cancel(); subscription?.close() }

    func start() {
        guard task == nil, !closed else { return }
        task = Task { [weak self, source, subscribe] in
            do {
                try Task.checkCancellation()
                let stream = try await subscribe(source)
                defer { stream.close() }
                try Task.checkCancellation()
                guard self?.closed == false else { return }
                self?.subscription = stream
                for try await event in stream.events {
                    try Task.checkCancellation()
                    guard let owner = self, !owner.closed else { return }
                    owner.receive(event)
                }
                guard let owner = self, !owner.closed, !Task.isCancelled else { return }
                owner.flush(); owner.onUpdate(.ended); owner.close()
            } catch is CancellationError { }
            catch {
                guard let owner = self, !owner.closed, !Task.isCancelled else { return }
                owner.onUpdate(.failed(String(LogRedactor.text(error.localizedDescription).prefix(512))))
                owner.close()
            }
        }
    }
    func close() {
        guard !closed else { return }
        closed = true
        task?.cancel(); task = nil; flushTask?.cancel(); flushTask = nil
        subscription?.close(); subscription = nil
        pending.removeAll(); buffer.reset()
    }
    private func receive(_ event: LiveDanmakuEvent) {
        switch event {
        case .state(let state, let message):
            if state == .error {
                onUpdate(.failed(message.isEmpty ? "实时弹幕来源已断开" : String(LogRedactor.text(message).prefix(512))))
                close()
            } else { onUpdate(.status(state, String(LogRedactor.text(message).prefix(512)))) }
        case .comment(let comment):
            let value = snapshot()
            // Do not replay a backlog of live messages after pause or seek.
            guard value.status == .playing, !value.isSeeking, !value.isPausedForCache else { return }
            if pending.count >= 128 { pending.removeFirst() }
            pending.append(comment)
            guard flushTask == nil else { return }
            flushTask = Task { [weak self, flushDelay] in
                do { try await Task.sleep(nanoseconds: flushDelay) } catch { return }
                guard let owner = self, !owner.closed else { return }
                owner.flushTask = nil; owner.flush()
            }
        }
    }
    private func flush() {
        guard !closed, !pending.isEmpty else { return }
        let value = snapshot(), now = ProcessInfo.processInfo.systemUptime
        guard value.status == .playing, !value.isSeeking, !value.isPausedForCache else {
            pending.removeAll(); return
        }
        // A fresh observation avoids extrapolating across pauses where the
        // source emitted no events. The renderer owns animation smoothing.
        var clock = DanmakuClock()
        clock.synchronize(mediaTime: value.position,
            sampleUptime: value.positionSampleUptime, monotonicTime: now,
            rate: value.speed, isPlaying: true, isBuffering: false, isSeeking: false, generation: 1)
        // A short lead lets the existing bounded Core Text worker prepare glyphs.
        let time = clock.currentTime(at: now) + 0.15 * clock.rate
        for comment in pending { buffer.append(comment, at: time) }
        pending.removeAll(keepingCapacity: true)
        onUpdate(.timeline(buffer.timeline))
    }
}

@MainActor
struct LiveDanmakuProviderScope {
    let configurationID: UUID
    let providers: [String: SiteProvider]
    func subscribe(_ url: URL) async throws -> LiveDanmakuSubscription {
        guard let reference = LiveDanmakuReference(url), let provider = providers[reference.siteKey],
              provider.site.key == reference.siteKey else { throw AppError.spider("当前播放配置中没有该实时弹幕站点") }
        return try await provider.liveDanmaku(reference.url)
    }
}
