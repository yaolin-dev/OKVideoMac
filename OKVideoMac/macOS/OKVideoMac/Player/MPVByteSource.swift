import Foundation
import OKVideoCore

/// A memory-only data source for finite bridge files. The native demuxer still
/// selects byte offsets; two bounded readers avoid reopening the Android
/// bridge for every alternating audio/video packet. No credentials are stored
/// outside the owning playback request, and redirects are never followed here.
final class MPVByteSource: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let chunk: Int64 = 64 * 1024
    static let ahead: Int64 = 4 * 1024 * 1024
    static let limit = 32 * 1024 * 1024
    private final class Block {
        var bytes = Data()
        var access: UInt64 = 0
    }
    private final class Lane {
        let session: URLSession
        let task: URLSessionDataTask
        let start: Int64
        var cursor: Int64
        var wanted: Int64
        var end: Int64?
        var headers = false
        var suspended = false
        var interruption: String?
        var terminal = false
        var generation: UInt64?
        var retries = 0
        var retryNotBefore: TimeInterval = 0
        var lastUsed = ProcessInfo.processInfo.systemUptime
        init(_ task: URLSessionDataTask, session: URLSession, start: Int64) {
            self.session = session; self.task = task; self.start = start; cursor = start
            wanted = start + min(MPVByteSource.ahead, Int64.max - start)
        }
    }
    private let condition = NSCondition()
    private let url: URL
    private let headers: [String: String]
    private let requiresRange: Bool
    private let configuration: URLSessionConfiguration
    private var lanes: [ObjectIdentifier: Lane] = [:]
    private var blocks: [Int64: Block] = [:]
    private var bytes = 0
    private var tick: UInt64 = 0
    private var position: Int64 = 0
    private var cursorRevision: UInt64 = 0
    private var seekGeneration: UInt64?
    private var seekActivated = false
    private var receivedForSeek: UInt64 = 0
    private var seekDemand: (lane: ObjectIdentifier, start: Int64, end: Int64)?
    private var length: Int64?
    private var cancelled = false
    private var failure: String?
    private var unsupported = false
    private var pendingRangeProof = false
    private var sequential = false
    private var sequentialEOF: Int64?
    private var validated = false
    private var validator: String?

    init(url: URL, headers: [String: String], requiresRange: Bool = false,
         configuration: URLSessionConfiguration = .ephemeral) {
        self.url = url; self.headers = headers; self.requiresRange = requiresRange; self.configuration = configuration
        super.init()
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.connectionProxyDictionary = [:]
        configuration.httpMaximumConnectionsPerHost = 2
        // Match the existing native media connection budget. A suspended
        // prefetch is not evidence of a failed media read; owned open/read
        // deadlines and idle-lane eviction remain bounded independently.
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 24 * 60 * 60
    }

    var canVerifyRange: Bool { condition.lock(); defer { condition.unlock() }; return pendingRangeProof }
    var allowsNativeSeek: Bool { condition.lock(); defer { condition.unlock() }; return length != nil && !sequential }
    var mayFallBack: Bool { condition.lock(); defer { condition.unlock() }; return unsupported && !cancelled }
    var diagnostic: String? { condition.lock(); defer { condition.unlock() }; return failure }
    var retainedBytes: Int { condition.lock(); defer { condition.unlock() }; return bytes }
    var openReaders: Int { condition.lock(); defer { condition.unlock() }; return lanes.count }

    func beginSeek(generation: UInt64) {
        condition.lock()
        seekGeneration = generation
        seekActivated = false
        seekDemand = nil
        receivedForSeek = 0
        // A pending old response has no verified representation. Retire it
        // before it can populate shared validators or blocks for a new seek.
        let retired = lanes.filter { !$0.value.headers || $0.value.interruption != nil }
        for id in retired.keys { lanes.removeValue(forKey: id) }
        condition.unlock()
        for lane in retired.values {
            lane.task.cancel()
            lane.session.invalidateAndCancel()
        }
    }

    func seekProgress(generation: UInt64) -> UInt64 {
        condition.lock(); defer { condition.unlock() }
        return !cancelled && seekGeneration == generation ? receivedForSeek : 0
    }

    func open() -> Bool {
        condition.lock(); defer { condition.unlock() }
        ensure(0, demand: true)
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        while !validated && !cancelled && failure == nil && !unsupported {
            ensure(0, demand: true)
            if ProcessInfo.processInfo.systemUptime >= deadline { failure = "open_timeout"; break }
            condition.wait(until: Date(timeIntervalSinceNow: 0.1))
        }
        return validated && !cancelled && failure == nil
    }

    func read(_ destination: UnsafeMutableRawPointer, count: Int) -> Int64 {
        guard count > 0 else { return 0 }
        condition.lock()
        let revision = cursorRevision, generation = seekGeneration
        defer {
            if revision == cursorRevision { seekDemand = nil }
            condition.unlock()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 27
        while !cancelled && revision == cursorRevision {
            if failure != nil { return -1 }
            if let end = length ?? sequentialEOF, position >= end { return 0 }
            let key = position / Self.chunk * Self.chunk
            if let block = blocks[key], position - key < block.bytes.count {
                let at = Int(position - key), n = min(count, block.bytes.count - at)
                block.bytes.withUnsafeBytes { raw in
                    destination.copyMemory(from: raw.baseAddress!.advanced(by: at), byteCount: n)
                }
                tick &+= 1; block.access = tick; position += Int64(n)
                for lane in lanes.values where key >= lane.start && key < lane.cursor {
                    lane.lastUsed = ProcessInfo.processInfo.systemUptime
                }
                // Resume an existing stream early; cached bytes remain readable
                // while the network fills the following bounded window.
                var end = position
                while end - position <= 1024 * 1024 {
                    let base = end / Self.chunk * Self.chunk
                    guard let next = blocks[base], end - base < next.bytes.count else { break }
                    end = base + Int64(next.bytes.count)
                }
                if end - position <= 1024 * 1024 { ensure(end, demand: false) }
                return Int64(n)
            }
            guard !unsupported, generation == seekGeneration else { return -1 }
            if let lane = ensure(position, demand: true), seekActivated {
                // A cache hit, another track's prefetch and an earlier blocked
                // read are not evidence that this seek is making progress.
                let end = position + min(Int64(count), Int64.max - position)
                seekDemand = (ObjectIdentifier(lane.task), position, end)
            }
            if failure != nil { return -1 }
            if ProcessInfo.processInfo.systemUptime >= deadline { failure = "read_timeout"; return -1 }
            condition.wait(until: Date(timeIntervalSinceNow: 0.1))
        }
        return -1
    }

    func seek(_ value: Int64) -> Int64 {
        condition.lock(); defer { condition.unlock() }
        guard !cancelled, failure == nil, value >= 0, length.map({ value <= $0 }) ?? false else { return -1 }
        cursorRevision &+= 1
        seekDemand = nil
        seekActivated = seekGeneration != nil
        position = value
        return value
    }
    func size() -> Int64 { condition.lock(); defer { condition.unlock() }; return length ?? -1 }

    func cancel() {
        condition.lock()
        guard !cancelled else { condition.unlock(); return }
        cancelled = true
        let retired = Array(lanes.values); lanes.removeAll()
        blocks.removeAll(); bytes = 0
        condition.broadcast(); condition.unlock()
        retired.forEach { $0.task.cancel(); $0.session.invalidateAndCancel() }
    }

    // condition owns all lane/cache state. URLSession callbacks are asynchronous.
    @discardableResult
    private func ensure(_ offset: Int64, demand: Bool) -> Lane? {
        guard !cancelled, failure == nil, !unsupported,
              length.map({ offset < $0 }) ?? true else { return nil }
        let offset = offset / Self.chunk * Self.chunk
        let existing = sequential ? lanes.values.first : lanes.values.first(where: {
            // Reuse healthy streams across seeks, but do not let an old
            // pending response decide the outcome of a nearby new request.
            ($0.generation == seekGeneration || ($0.headers && $0.interruption == nil))
                && offset >= $0.start && offset <= max($0.wanted, $0.cursor)
                && (offset >= $0.cursor || blocks[offset] != nil)
                && $0.cursor - offset <= Self.ahead
        })
        var retries = 0
        if let lane = existing, let interruption = lane.interruption {
            // Like Media3's progressive load retry, resume only the demanded
            // missing bytes. An abandoned track's failed prefetch must not
            // poison another seek. No retry is added to healthy startup.
            guard demand, ProcessInfo.processInfo.systemUptime >= lane.retryNotBefore else { return nil }
            guard !lane.terminal, lane.retries < 2 else {
                failure = interruption; condition.broadcast(); return nil
            }
            retries = lane.retries + 1
            lanes.removeValue(forKey: ObjectIdentifier(lane.task))
            lane.task.cancel(); lane.session.invalidateAndCancel()
        } else if let lane = existing {
            if demand { lane.generation = seekGeneration }
            lane.lastUsed = ProcessInfo.processInfo.systemUptime
            lane.wanted = max(lane.wanted, offset + min(Self.ahead, Int64.max - offset))
            if lane.suspended && lane.cursor < lane.wanted {
                lane.suspended = false; lane.task.resume()
            }
            condition.broadcast()
            return lane
        }
        // A linear response can only deliver its next bytes. Reopening the
        // producer at this offset would repeat the plugin's playback action.
        guard !sequential else { return nil }
        if lanes.count == 2 {
            // An optional prefetch must not interrupt a demanded/in-flight read.
            guard let oldest = lanes.values.filter({ demand || $0.suspended }).min(by: { $0.lastUsed < $1.lastUsed }) else { return nil }
            lanes.removeValue(forKey: ObjectIdentifier(oldest.task)); oldest.task.cancel(); oldest.session.invalidateAndCancel()
            condition.broadcast()
        }
        var request = URLRequest(url: url)
        for (key, value) in headers where !["range", "if-range", "accept-encoding", "host", "connection"].contains(key.lowercased()) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("continuous-v1", forHTTPHeaderField: "X-OKVideoMac-Byte-Source")
        // A saved position is already a seek request. Keep the bridge's
        // existing range verification on that first GET; opting into linear
        // startup would make libmpv silently ignore the saved position.
        // Fresh playback still defers this work until the user actually seeks.
        if !requiresRange {
            request.setValue("on-demand-v1", forHTTPHeaderField: "X-OKVideoMac-Range-Proof")
        }
        // Each response owns a serial delegate queue. Backpressure on one
        // track must not prevent the other track's response from arriving.
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
        queue.name = "com.okvideomac.player.byte-source"
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        let task = session.dataTask(with: request)
        let lane = Lane(task, session: session, start: offset)
        lane.retries = retries
        lane.generation = seekGeneration
        lanes[ObjectIdentifier(task)] = lane
        task.resume()
        return lane
    }

    private final class NoProofRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func verifySeekRange(_ media: ResolvedMedia, configuration config: URLSessionConfiguration = .ephemeral) async throws -> Bool {
        guard MPVTVBoxPlaybackPolicy.isBridgeSession(media.url) else { return false }
        var request = URLRequest(url: media.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 28)
        request.httpMethod = "HEAD"
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("verify-v1", forHTTPHeaderField: "X-OKVideoMac-Range-Proof")
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:]
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoProofRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return false }
        if http.statusCode == 503 { throw URLError(.resourceUnavailable) }
        guard http.statusCode == 206,
              let range = coordinates(http.value(forHTTPHeaderField: "Content-Range")) else { return false }
        return range.0 == 0 && range.1 == 0 && http.value(forHTTPHeaderField: "Content-Length") == "1"
    }

    // Only bootstrap and sequential reads have a single indispensable
    // response. A rejected parallel response matters when its bytes are needed.
    private func reject(_ lane: Lane, reason: String) {
        if !validated || sequential { failure = reason }
        else {
            lane.terminal = true
            lane.interruption = reason
        }
    }

    static func coordinates(_ value: String?) -> (Int64, Int64, Int64)? {
        guard let value, value.hasPrefix("bytes ") else { return nil }
        let parts = value.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let length = Int64(parts[1]), length > 0 else { return nil }
        let range = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard range.count == 2, let start = Int64(range[0]), let end = Int64(range[1]), start >= 0, end >= start, end < length else { return nil }
        return (start, end, length)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        condition.lock(); defer { condition.unlock() }
        guard let lane = lanes[ObjectIdentifier(dataTask)], !cancelled, let http = response as? HTTPURLResponse else {
            completionHandler(.cancel); return
        }
        let mime = (http.value(forHTTPHeaderField: "Content-Type") ?? http.mimeType ?? "")
            .lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let text = ["text/plain", "text/html", "application/json", "application/problem+json"].contains(mime)
        // This adapter only serves admitted loopback bridge sessions. Keep a
        // rejected media response distinct from a temporary gateway failure,
        // as the upstream proxy's original status/type/stream would be.
        if http.statusCode == 502, let reason = http.value(forHTTPHeaderField: "X-OKVideoMac-Media-Failure"),
           ["non_media_response", "empty_playback_address", "invalid_range_response",
            "plugin", "unsupported", "dns", "tls"].contains(reason) {
            reject(lane, reason: reason)
            condition.broadcast(); completionHandler(.cancel); return
        }
        if [500, 502, 503, 504].contains(http.statusCode) {
            lane.interruption = "http_\(http.statusCode)"
            lane.retryNotBefore = ProcessInfo.processInfo.systemUptime + Double(lane.retries)
            condition.broadcast(); completionHandler(.cancel); return
        }
        if http.statusCode >= 400 || text {
            reject(lane, reason: http.statusCode >= 400 ? "http_\(http.statusCode)" : "non_media_response")
        } else if let range = Self.coordinates(http.value(forHTTPHeaderField: "Content-Range")), http.statusCode == 206 {
            let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
            let declaredLength = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init)
            if range.0 != lane.start || range.2 != (length ?? range.2)
                || (declaredLength != nil && declaredLength != range.1 - range.0 + 1)
                || (encoding != nil && encoding != "identity") {
                reject(lane, reason: "range_representation_changed")
            } else {
                let etag = http.value(forHTTPHeaderField: "ETag")
                if let validator, let etag, validator != etag {
                    reject(lane, reason: "range_representation_changed")
                } else {
                    if validator == nil { validator = etag }
                    length = range.2; lane.end = range.1 + 1; lane.headers = true
                }
            }
        } else if !validated && lane.start == 0 && http.statusCode == 206
                    && http.value(forHTTPHeaderField: "Content-Range") == nil
                    && http.value(forHTTPHeaderField: "X-OKVideoMac-Range-Proof") == "sequential-v1"
                    && ["", "identity"].contains(http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "") {
            sequential = true
            pendingRangeProof = true
            lane.headers = true
        } else if !validated && lane.start == 0 {
            unsupported = true
            pendingRangeProof = http.statusCode == 206
                && http.value(forHTTPHeaderField: "X-OKVideoMac-Range-Proof") == "pending-v1"
        }
        else { reject(lane, reason: "invalid_range_response") }
        condition.broadcast()
        completionHandler(failure == nil && !lane.terminal && !unsupported ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        condition.lock(); defer { condition.unlock() }
        guard let lane = lanes[ObjectIdentifier(dataTask)], lane.headers, !lane.terminal, !cancelled, failure == nil else { return }
        guard let end = lane.end ?? (sequential ? Int64.max : nil), Int64(data.count) <= end - lane.cursor else {
            reject(lane, reason: "range_overflow"); dataTask.cancel(); condition.broadcast(); return
        }
        let length = self.length ?? end
        var at = 0
        while at < data.count {
            // suspend() alone does not stop already queued data callbacks.
            // Grant bytes only as the native demuxer consumes this response,
            // like a synchronous DataSource.read, instead of evicting the
            // other track's unread bytes with a late network batch.
            while lane.cursor >= min(length, lane.wanted) && lane.cursor < length {
                if !lane.suspended {
                    lane.suspended = true; dataTask.suspend(); expireIdle(ObjectIdentifier(dataTask))
                }
                condition.broadcast()
                condition.wait(until: Date(timeIntervalSinceNow: 0.1))
                guard lanes[ObjectIdentifier(dataTask)] === lane, !cancelled, failure == nil else { return }
            }
            let key = lane.cursor / Self.chunk * Self.chunk, inside = Int(lane.cursor - key)
            let n = min(data.count - at, Int(Self.chunk) - inside, Int(lane.wanted - lane.cursor))
            let block = blocks[key] ?? Block()
            if block.bytes.count < inside { reject(lane, reason: "noncontiguous_range"); break }
            let overlap = min(n, block.bytes.count - inside)
            if overlap > 0 && block.bytes[inside..<inside+overlap] != data[at..<at+overlap] {
                reject(lane, reason: "range_representation_changed"); break
            }
            if n > overlap {
                block.bytes.append(data[(at+overlap)..<(at+n)])
                bytes += n-overlap
                if let demand = seekDemand, demand.lane == ObjectIdentifier(dataTask) {
                    let first = max(demand.start, lane.cursor + Int64(overlap))
                    let last = min(demand.end, lane.cursor + Int64(n))
                    if last > first { receivedForSeek &+= UInt64(last - first) }
                }
            }
            tick &+= 1; block.access = tick; blocks[key] = block
            lane.cursor += Int64(n); at += n
            while bytes > Self.limit, let victim = blocks.filter({ item in
                !lanes.values.contains { $0.cursor % Self.chunk != 0 && $0.cursor / Self.chunk * Self.chunk == item.key }
            }).min(by: { $0.value.access < $1.value.access }) {
                bytes -= victim.value.bytes.count; blocks.removeValue(forKey: victim.key)
            }
            if !validated, let head = blocks[0]?.bytes, head.count >= 12 {
                // Only ordinary finite media enters this adapter. Playlists and
                // unrecognized containers keep the original native HTTP path.
                let mp4 = head[4..<8] == Data("ftyp".utf8)
                let mkv = head.prefix(4) == Data([0x1a, 0x45, 0xdf, 0xa3])
                validated = mp4 || (!sequential && mkv)
                if !validated {
                    if sequential { failure = "non_media_response" } else { unsupported = true }
                    dataTask.cancel()
                }
            }
            if unsupported || failure != nil { break }
        }
        if failure != nil || lane.terminal { dataTask.cancel() }
        else if !unsupported && lane.cursor >= min(length, lane.wanted) && lane.cursor < length && !lane.suspended {
            lane.suspended = true; dataTask.suspend(); expireIdle(ObjectIdentifier(lane.task))
        }
        condition.broadcast()
    }

    private func expireIdle(_ id: ObjectIdentifier) {
        // A paused sequential stream cannot be reacquired at an offset.
        guard !sequential else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self else { return }
            self.condition.lock(); defer { self.condition.unlock() }
            guard let lane = self.lanes[id], lane.suspended else { return }
            if ProcessInfo.processInfo.systemUptime - lane.lastUsed < 12 { self.expireIdle(id); return }
            self.lanes.removeValue(forKey: id); lane.task.cancel(); lane.session.invalidateAndCancel()
            self.condition.broadcast()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        condition.lock(); defer { condition.unlock() }
        let id = ObjectIdentifier(task)
        guard let lane = lanes[id], !cancelled else { return }
        lanes.removeValue(forKey: id)
        session.finishTasksAndInvalidate()
        if lane.interruption != nil {
            lanes[id] = lane
        } else if sequential, error == nil {
            sequentialEOF = lane.cursor
            if !validated { failure = "truncated_range" }
        } else if !unsupported && failure == nil && lane.cursor < (lane.end ?? Int64.max) && (!lane.suspended || sequential) {
            let reason = (error as NSError?)?.code == NSURLErrorTimedOut ? "read_timeout"
                : error == nil ? "truncated_range" : "range_transport_failed"
            if validated, length != nil, !sequential {
                lane.interruption = reason
                lane.retryNotBefore = ProcessInfo.processInfo.systemUptime + Double(lane.retries)
                lanes[id] = lane
            } else { failure = reason }
        }
        condition.broadcast()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        condition.lock()
        guard let lane = lanes[ObjectIdentifier(task)], !cancelled else {
            condition.unlock(); completionHandler(nil); return
        }
        if !validated { unsupported = true } else { reject(lane, reason: "range_redirect_changed") }
        condition.broadcast(); condition.unlock(); completionHandler(nil)
    }
}

final class MPVByteSourceRegistry: @unchecked Sendable {
    private final class Entry {
        let source: MPVByteSource
        var fallback = false
        var reason: String?
        init(_ source: MPVByteSource) { self.source = source }
    }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var initializeInfo: MPVLibrary.StreamInfoInit?
    private var available = false

    static func accepts(_ media: ResolvedMedia) -> Bool {
        guard media.transportProfile == .tvBox, media.compatibilityPolicy == .existing,
              MPVTVBoxPlaybackPolicy.isBridgeSession(media.url), MPVTVBoxPlaybackPolicy.formatHint(for: media) == nil else { return false }
        let format = media.format?.lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        return ["mp4", "video/mp4", "video/quicktime", "mkv", "matroska", "video/x-matroska", "application/octet-stream", "application/oct-stream"].contains(format)
    }

    func install(library: MPVLibrary, client: OpaquePointer) throws {
        guard let add = library.streamAdd, let initialize = library.streamInfoInit else { return }
        initializeInfo = initialize
        try "okvideo-bytes".withCString {
            try library.checked(add(client, $0, Unmanaged.passUnretained(self).toOpaque(), Self.open), operation: "Register media byte source")
        }
        available = true
    }
    func prepare(_ media: ResolvedMedia, headers: [String: String], startPosition: TimeInterval? = nil) -> String? {
        guard available, Self.accepts(media) else { return nil }
        let token = "okvideo-bytes://" + UUID().uuidString.lowercased()
        let requiresRange = startPosition.map { $0.isFinite && $0 > 0 } ?? false
        lock.lock(); entries[token] = Entry(MPVByteSource(url: media.url, headers: headers, requiresRange: requiresRange)); lock.unlock()
        return token
    }
    func accept(_ token: String?) {
        lock.lock(); let retired = entries.filter { $0.key != token }.map(\.value)
        entries = entries.filter { $0.key == token }; lock.unlock()
        retired.forEach { $0.source.cancel() }
    }
    func abort(_ token: String?) {
        guard let token else { return }
        lock.lock(); let removed = entries.removeValue(forKey: token); lock.unlock()
        removed?.source.cancel()
    }
    func cancelAll() { accept(nil) }
    func beginSeek(_ token: String?, generation: UInt64) {
        guard let token else { return }
        lock.lock(); let source = entries[token]?.source; lock.unlock()
        source?.beginSeek(generation: generation)
    }
    func seekProgress(_ token: String?, generation: UInt64) -> UInt64 {
        guard let token else { return 0 }
        lock.lock(); let source = entries[token]?.source; lock.unlock()
        return source?.seekProgress(generation: generation) ?? 0
    }
    func canVerifyRange(_ token: String?) -> Bool {
        guard let token else { return false }
        lock.lock(); let entry = entries[token]; lock.unlock()
        return entry?.source.canVerifyRange == true
    }
    func needsFallback(_ token: String?) -> Bool {
        guard let token else { return false }
        lock.lock(); defer { lock.unlock() }; return entries[token]?.fallback == true
    }
    func failureReason(_ token: String?) -> String? {
        guard let token else { return nil }
        lock.lock(); let entry = entries[token]; let reason = entry?.reason; lock.unlock()
        return reason ?? entry?.source.diagnostic
    }
    private static let open: MPVLibrary.StreamOpen = { context, uri, info in
        guard let context, let uri, let info else { return -13 }
        let registry = Unmanaged<MPVByteSourceRegistry>.fromOpaque(context).takeUnretainedValue()
        registry.lock.lock(); let entry = registry.entries[String(cString: uri)]; let initialize = registry.initializeInfo; registry.lock.unlock()
        guard let entry, let initialize else { return -13 }
        guard entry.source.open() else {
            registry.lock.lock(); entry.fallback = entry.source.mayFallBack; entry.reason = entry.source.diagnostic; registry.lock.unlock()
            entry.source.cancel(); return -13
        }
        let seekable = entry.source.allowsNativeSeek
        initialize(info, Unmanaged.passRetained(entry).toOpaque(), MPVByteSourceRegistry.read,
                   seekable ? MPVByteSourceRegistry.seek : nil, seekable ? MPVByteSourceRegistry.size : nil,
                   MPVByteSourceRegistry.close, MPVByteSourceRegistry.cancel)
        return 0
    }
    private static let read: MPVLibrary.StreamRead = { cookie, buffer, count in
        guard let cookie, let buffer, count <= UInt64(Int.max) else { return -1 }
        return Unmanaged<Entry>.fromOpaque(cookie).takeUnretainedValue().source.read(buffer, count: Int(count))
    }
    private static let seek: MPVLibrary.StreamSeek = { cookie, offset in
        guard let cookie else { return -1 }
        return Unmanaged<Entry>.fromOpaque(cookie).takeUnretainedValue().source.seek(offset)
    }
    private static let size: MPVLibrary.StreamSize = { cookie in
        guard let cookie else { return -1 }
        return Unmanaged<Entry>.fromOpaque(cookie).takeUnretainedValue().source.size()
    }
    private static let close: MPVLibrary.StreamClose = { cookie in
        guard let cookie else { return }
        Unmanaged<Entry>.fromOpaque(cookie).takeRetainedValue().source.cancel()
    }
    private static let cancel: MPVLibrary.StreamClose = { cookie in
        guard let cookie else { return }
        Unmanaged<Entry>.fromOpaque(cookie).takeUnretainedValue().source.cancel()
    }
}
