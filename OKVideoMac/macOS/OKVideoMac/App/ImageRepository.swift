import AppKit
import CryptoKit
import ImageIO
import OKVideoCore
import SwiftUI

struct InlineImageRequest: Equatable {
    let url: URL
    let headers: HTTPHeaders

    static func parse(_ value: URL) -> InlineImageRequest {
        let raw = value.absoluteString
        guard ["http", "https"].contains(value.scheme?.lowercased() ?? "") else {
            return InlineImageRequest(url: value, headers: [:])
        }
        let markers = ["@Headers=", "@Referer=", "@User-Agent=", "@Cookie=", "@Origin="]
        func firstMarker(in text: String) -> Range<String.Index>? {
            markers.compactMap { text.range(of: $0, options: .caseInsensitive) }
                .min { $0.lowerBound < $1.lowerBound }
        }
        guard let first = firstMarker(in: raw), let imageURL = URL(string: String(raw[..<first.lowerBound])) else {
            return InlineImageRequest(url: value, headers: [:])
        }
        let encoded = String(raw[first.lowerBound...])
        guard encoded.utf8.count <= 48 * 1024 else { return InlineImageRequest(url: imageURL, headers: [:]) }
        var suffix = encoded.removingPercentEncoding ?? encoded
        var structured = HTTPHeaders(), individual = HTTPHeaders()
        while let marker = markers.first(where: { suffix.lowercased().hasPrefix($0.lowercased()) }) {
            suffix.removeFirst(marker.count)
            if marker == "@Headers=" {
                // Find the JSON boundary structurally: @ characters and marker
                // text inside a quoted cookie/header are part of its value.
                guard let end = jsonObjectEnd(in: suffix) else { break }
                let json = String(suffix[..<end])
                if let data = json.data(using: .utf8),
                   let values = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
                    for name in values.keys.sorted() {
                        let name = name.caseInsensitiveCompare("ua") == .orderedSame ? "User-Agent" : name
                        let original = values[name] ?? values.first { $0.key.caseInsensitiveCompare("ua") == .orderedSame }?.value
                        if let original, validHeader(name, original) { structured[name] = original }
                    }
                }
                suffix = String(suffix[end...])
            } else {
                let end = firstMarker(in: suffix)?.lowerBound ?? suffix.endIndex
                let header = String(marker.dropFirst().dropLast()), text = String(suffix[..<end])
                if validHeader(header, text) { individual[header] = text }
                suffix = String(suffix[end...])
            }
        }
        return InlineImageRequest(url: imageURL, headers: structured.merging(individual))
    }

    private static func jsonObjectEnd(in text: String) -> String.Index? {
        var depth = 0, quoted = false, escaped = false, started = false
        for index in text.indices {
            let c = text[index]
            if !started {
                if c.isWhitespace { continue }
                guard c == "{" else { return nil }; started = true
            }
            if quoted {
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { quoted = false }
            } else if c == "\"" { quoted = true }
            else if c == "{" { depth += 1 }
            else if c == "}" {
                depth -= 1
                if depth == 0 { return text.index(after: index) }
            }
        }
        return nil
    }

    private static func validHeader(_ name: String, _ value: String) -> Bool {
        let token = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return !name.isEmpty && !value.isEmpty && name.utf8.count <= 256 && value.utf8.count <= 16 * 1024
            && name.unicodeScalars.allSatisfy(token.contains)
            && !value.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
    }

}

struct ImageCacheIdentity: Hashable, Sendable {
    let rawValue: String

    init(url: URL, posterPixels: Int? = nil) {
        let original = Self.nodeImageProxyIdentity(for: url) ?? url.absoluteString
        self.init(normalizedSource: original, posterPixels: posterPixels)
    }

    fileprivate init(normalizedSource: String, posterPixels: Int?) {
        rawValue = posterPixels.map { "poster-fit-v1:\($0):\(normalizedSource)" }
            ?? normalizedSource
    }

    private static func nodeImageProxyIdentity(for url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              ["127.0.0.1", "localhost", "::1"].contains(host),
              components.path == "/imageProxy",
              let queryItems = components.queryItems,
              let targetURL = queryItems.first(where: { $0.name == "url" })?.value,
              !targetURL.isEmpty else {
            return nil
        }

        let customHeaders = queryItems.first(where: { $0.name == "customHeaders" })?.value
        let stableHeaders = customHeaders.map(canonicalHeaders) ?? ""
        let additionalItems = queryItems
            .filter { item in
                item.name != "url" && item.name != "customHeaders" && item.name != "cache"
            }
            .map { "\($0.name)=\($0.value ?? "")" }
            .sorted()
            .joined(separator: "&")
        let stableValue = [targetURL, stableHeaders, additionalItems]
            .joined(separator: "\u{1F}")
        return "node-image-proxy-v1:" + digest(stableValue)
    }

    private static func canonicalHeaders(_ value: String) -> String {
        guard let data = value.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(object),
              let canonicalData = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.sortedKeys]
              ),
              let canonicalValue = String(data: canonicalData, encoding: .utf8) else {
            return value
        }
        return canonicalValue
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

@MainActor
enum DecodedImageCacheCost {
    static let unknownRepresentationCost = 1 * 1_024 * 1_024
    private static let maximumSafeCost = Int.max / 4

    static func cost(for image: NSImage) -> Int {
        var total = 0
        var foundBitmapRepresentation = false

        for case let representation as NSBitmapImageRep in image.representations {
            foundBitmapRepresentation = true
            let representationCost = cost(
                bytesPerRow: representation.bytesPerRow,
                pixelsWide: representation.pixelsWide,
                pixelsHigh: representation.pixelsHigh
            )
            total = addingSafely(total, representationCost)
        }

        return foundBitmapRepresentation && total > 0
            ? total
            : unknownRepresentationCost
    }

    static func cost(
        bytesPerRow: Int,
        pixelsWide: Int,
        pixelsHigh: Int
    ) -> Int {
        guard pixelsHigh > 0 else {
            return unknownRepresentationCost
        }
        if bytesPerRow > 0 {
            return multiplyingSafely(bytesPerRow, pixelsHigh)
        }
        guard pixelsWide > 0 else {
            return unknownRepresentationCost
        }
        return multiplyingSafely(
            multiplyingSafely(pixelsWide, pixelsHigh),
            4
        )
    }

    private static func multiplyingSafely(_ lhs: Int, _ rhs: Int) -> Int {
        guard lhs > 0, rhs > 0 else {
            return unknownRepresentationCost
        }
        let (result, overflow) = lhs.multipliedReportingOverflow(by: rhs)
        return overflow ? maximumSafeCost : min(result, maximumSafeCost)
    }

    private static func addingSafely(_ lhs: Int, _ rhs: Int) -> Int {
        let (result, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? maximumSafeCost : min(result, maximumSafeCost)
    }
}

@MainActor
private final class ImageMemoryCache {
    private let storage = NSCache<NSString, NSImage>()
    private let posterSourceIdentities = NSCache<NSString, NSString>()
    private var memoryPressure: DispatchSourceMemoryPressure?

    init() {
        storage.countLimit = 300
        storage.totalCostLimit = 128 * 1_024 * 1_024
        posterSourceIdentities.countLimit = 1_024
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in self?.removeAll() }
        }
        pressure.resume()
        memoryPressure = pressure
    }

    deinit { memoryPressure?.cancel() }

    @MainActor
    func image(for identity: ImageCacheIdentity) -> NSImage? {
        storage.object(forKey: identity.rawValue as NSString)
    }

    @MainActor
    func poster(for request: PosterImageRequest) -> NSImage? {
        image(for: posterIdentity(for: request))
    }

    @MainActor
    func insert(_ image: NSImage, for identity: ImageCacheIdentity, decodedCost: Int? = nil) {
        storage.setObject(
            image,
            forKey: identity.rawValue as NSString,
            cost: decodedCost ?? DecodedImageCacheCost.cost(for: image)
        )
    }

    @MainActor
    func insertPoster(_ image: NSImage, for request: PosterImageRequest,
                      decodedCost: Int) {
        insert(image, for: posterIdentity(for: request), decodedCost: decodedCost)
    }

    @MainActor
    private func posterIdentity(for request: PosterImageRequest) -> ImageCacheIdentity {
        let sourceURL = request.url.absoluteString as NSString
        let normalizedSource: String
        if let cached = posterSourceIdentities.object(forKey: sourceURL) {
            normalizedSource = cached as String
        } else {
            normalizedSource = ImageCacheIdentity(url: request.url).rawValue
            posterSourceIdentities.setObject(normalizedSource as NSString,
                forKey: sourceURL)
        }
        return ImageCacheIdentity(normalizedSource: normalizedSource,
            posterPixels: request.pixels)
    }

    @MainActor
    func removeAll() {
        storage.removeAllObjects()
        posterSourceIdentities.removeAllObjects()
    }
}

private enum ImageDataOrigin: Equatable, Sendable {
    case disk
    case network
}

private struct LoadedImageData: Sendable {
    let data: Data
    let origin: ImageDataOrigin
}

private struct InFlightImageDataLoad {
    let id: UUID
    let task: Task<Data, Error>
}

private struct InFlightImageLoad {
    let id: UUID
    let task: Task<Void, Error>
}

actor ImageDataRepository {
    private let cacheDirectory: URL
    private var diskCache: PosterDiskCache
    private let httpClient: HTTPClient
    private var inFlight: [URL: InFlightImageDataLoad] = [:]
    private var consumers: [URL: Set<UUID>] = [:]

    init(cacheDirectory: URL, httpClient: HTTPClient) throws {
        self.cacheDirectory = cacheDirectory
        self.diskCache = PosterDiskCache(directory: cacheDirectory)
        self.httpClient = httpClient
        try? FileManager.default.createDirectory(
            at: cacheDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: cacheDirectory.path
        )
    }

    fileprivate func data(for url: URL) async throws -> LoadedImageData {
        let identity = ImageCacheIdentity(url: url)
        let diskURL = cacheDirectory.appendingPathComponent(cacheKey(for: identity))
        if let data = try? Data(contentsOf: diskURL) {
            diskCache.touch(diskURL)
            return LoadedImageData(data: data, origin: .disk)
        }
        if identity.rawValue != url.absoluteString {
            let legacyDiskURL = cacheDirectory.appendingPathComponent(
                legacyCacheKey(for: url)
            )
            if let data = try? Data(contentsOf: legacyDiskURL) {
                diskCache.store(data, at: diskURL)
                return LoadedImageData(data: data, origin: .disk)
            }
        }
        return LoadedImageData(
            data: try await downloadedData(for: url),
            origin: .network
        )
    }

    func downloadedData(for url: URL) async throws -> Data {
        if let load = inFlight[url] {
            return try await consume(load, for: url)
        }

        let loadID = UUID()
        let task = Task<Data, Error> {
            let imageRequest = InlineImageRequest.parse(url)
            do {
                return try await sendImageRequest(
                    url: imageRequest.url,
                    headers: imageRequest.headers
                )
            } catch let error as HTTPClientError {
                guard case .statusCode(let statusCode) = error,
                      [401, 403, 418].contains(statusCode),
                      !Self.hasReferer(in: imageRequest.headers),
                      let referer = Self.sameOriginReferer(
                        for: imageRequest.url
                      ) else {
                    throw error
                }
                var fallbackHeaders = imageRequest.headers
                fallbackHeaders["Referer"] = referer
                // This is the only compatibility fallback. If it fails, the
                // HTTP client's original typed error (including status code)
                // is propagated unchanged.
                return try await sendImageRequest(
                    url: imageRequest.url,
                    headers: fallbackHeaders
                )
            }
        }
        inFlight[url] = InFlightImageDataLoad(id: loadID, task: task)
        defer {
            if inFlight[url]?.id == loadID {
                inFlight[url] = nil
                consumers[url] = nil
            }
        }
        return try await consume(InFlightImageDataLoad(id: loadID, task: task), for: url)
    }

    private func consume(_ load: InFlightImageDataLoad, for url: URL) async throws -> Data {
        let token = UUID()
        consumers[url, default: []].insert(token)
        defer { release(token, for: url, loadID: load.id) }
        return try await withTaskCancellationHandler(operation: {
            let data = try await load.task.value
            try Task.checkCancellation()
            return data
        }, onCancel: {
            Task { await self.release(token, for: url, loadID: load.id) }
        })
    }

    private func release(_ token: UUID, for url: URL, loadID: UUID) {
        guard inFlight[url]?.id == loadID else { return }
        consumers[url]?.remove(token)
        if consumers[url]?.isEmpty == true {
            inFlight[url]?.task.cancel()
            inFlight[url] = nil
            consumers[url] = nil
        }
    }

    private func sendImageRequest(
        url: URL,
        headers: HTTPHeaders
    ) async throws -> Data {
        let response = try await httpClient.send(
            HTTPRequest(
                url: url,
                headers: headers,
                timeout: 20,
                maximumResponseBytes: 10 * 1_024 * 1_024,
                retryPolicy: HTTPRetryPolicy(maximumRetries: 0)
            )
        )
        return response.body
    }

    private static func hasReferer(in headers: HTTPHeaders) -> Bool {
        guard let value = headers["Referer"] else {
            return false
        }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func sameOriginReferer(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(),
              !["127.0.0.1", "localhost", "::1"].contains(host) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = url.port
        components.path = "/"
        return components.url?.absoluteString
    }

    func cancelInFlightLoads() {
        for load in inFlight.values {
            load.task.cancel()
        }
        inFlight.removeAll()
        consumers.removeAll()
    }

    func persistValidatedData(_ data: Data, for url: URL) {
        let identity = ImageCacheIdentity(url: url)
        let diskURL = cacheDirectory.appendingPathComponent(cacheKey(for: identity))
        diskCache.store(data, at: diskURL)
    }

    func clear() throws {
        defer { diskCache.reset() }
        let files = try FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: nil
        )
        for file in files {
            try FileManager.default.removeItem(at: file)
        }
    }

    private func cacheKey(for identity: ImageCacheIdentity) -> String {
        let digest = SHA256.hash(data: Data(identity.rawValue.utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + ".image"
    }

    private func legacyCacheKey(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + ".image"
    }


}

struct PosterImageRequest: Hashable, Sendable {
    let url: URL
    let pixels: Int
    init(url: URL, pixels: Int) {
        self.url = url
        self.pixels = Self.bucket(CGFloat(pixels))
    }
    static func bucket(_ pixels: CGFloat) -> Int {
        guard pixels.isFinite else { return 512 }
        return max(128, Int(ceil(min(2048, max(0, pixels)) / 128)) * 128)
    }
}

enum PosterImagePriority: Int, Sendable {
    case hero = -2, selected = -1, visible = 0, forward, reverse, passive
    var isImmediate: Bool { rawValue <= 0 }
}

struct PosterImageDemand: Equatable, Sendable, Comparable {
    let priority: PosterImagePriority
    let distance: Int
    var readingOrder: Int = 0

    static func < (lhs: Self, rhs: Self) -> Bool {
        if (lhs.priority == .passive) != (rhs.priority == .passive) { return rhs.priority == .passive }
        if lhs.priority.isImmediate || rhs.priority.isImmediate {
            if lhs.priority != rhs.priority { return lhs.priority.rawValue < rhs.priority.rawValue }
        }
        if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
        if lhs.priority != rhs.priority { return lhs.priority.rawValue < rhs.priority.rawValue }
        return lhs.readingOrder < rhs.readingOrder
    }
}

private struct DecodedPoster: @unchecked Sendable {
    let image: CGImage
    let usedMainThread: Bool
}

struct PosterImageReservation: Sendable {
    let request: PosterImageRequest
    let consumer: UUID
    var demand: PosterImageDemand
}

enum PosterImageRetryPolicy {
    static func isTransient(_ error: Error) -> Bool {
        if let error = error as? HTTPClientError {
            switch error {
            case .timeout: return true
            case .statusCode(let code): return [500, 502, 503, 504].contains(code)
            default: return false
            }
        }
        if let error = error as? URLError { return [.timedOut, .networkConnectionLost].contains(error.code) }
        return false
    }
}

/// Two serial workers keep decode concurrency bounded without blocking a
/// thread on a semaphore or creating a task for every item in a library.
private actor PosterDecodeWorker {
    func decode(_ data: Data, pixels: Int) throws -> DecodedPoster {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels
              ] as CFDictionary) else {
            throw AppError.decoding(L10n.string("poster.invalid-image", fallback: "The poster is not a valid image."))
        }
        return DecodedPoster(image: image, usedMainThread: Thread.isMainThread)
    }
}

actor PosterImagePipeline {
    struct Stats: Sendable {
        let active: Int
        let queued: Int
        let maximumActive: Int
        let maximumQueued: Int
        let decoded: Int
        let decodedOnMain: Int
        let decodeWorkers: Int
    }
    private struct Entry {
        var id: UUID
        let order: UInt64
        var consumers: [UUID: Consumer]
        var task: Task<Void, Never>?
        var preempted = false

        var demand: PosterImageDemand { consumers.values.map(\.demand).min()! }
    }
    private struct Consumer {
        var demand: PosterImageDemand
        var revision: UInt64 = 0
        let continuation: CheckedContinuation<DecodedPoster, Error>
    }
    private struct Running {
        let request: PosterImageRequest
        var demand: PosterImageDemand
        var stopping = false
    }
    private let dataRepository: ImageDataRepository
    private let workers = [PosterDecodeWorker(), PosterDecodeWorker()]
    private var workerIndex = 0
    private var entries: [PosterImageRequest: Entry] = [:]
    private var running: [UUID: Running] = [:]
    private var pendingDemands: [UUID: (revision: UInt64, demand: PosterImageDemand)] = [:]
    private var retiredConsumers: Set<UUID> = []
    private var retiredOrder: [UUID] = []
    private var sequence: UInt64 = 0
    private var reservations: [UUID: PosterImageReservation] = [:]
    private var maximumActive = 0
    private var maximumQueued = 0
    private var decoded = 0
    private var decodedOnMain = 0
    private let queueLimit = 96

    init(dataRepository: ImageDataRepository) { self.dataRepository = dataRepository }

    func reserve(_ values: [PosterImageReservation]) {
        for value in values where !retiredConsumers.contains(value.consumer) {
            reservations[value.consumer] = value
        }
    }

    fileprivate func image(for request: PosterImageRequest, demand: PosterImageDemand, consumer: UUID) async throws -> DecodedPoster {
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                reservations[consumer] = nil
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let pending = pendingDemands.removeValue(forKey: consumer)
                let currentDemand = pending?.demand ?? demand
                let revision = pending?.revision ?? 0
                if var entry = entries[request] {
                    entry.consumers[consumer] = Consumer(demand: currentDemand, revision: revision, continuation: continuation)
                    entries[request] = entry
                    refreshRunning(for: entry)
                } else {
                    let queued = entries.filter { $0.value.task == nil }
                    if queued.count >= queueLimit {
                        // A visible request can displace speculative work, never another visible consumer.
                        if let victim = queued.filter({ $0.value.demand > currentDemand })
                            .max(by: { $0.value.demand < $1.value.demand })?.key {
                            if let removed = entries.removeValue(forKey: victim) {
                                removed.consumers.values.forEach { $0.continuation.resume(throwing: CancellationError()) }
                            }
                        } else {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                    }
                    sequence &+= 1
                    entries[request] = Entry(id: UUID(), order: sequence,
                        consumers: [consumer: Consumer(demand: currentDemand, revision: revision, continuation: continuation)], task: nil)
                }
                drain()
                maximumQueued = max(maximumQueued, entries.values.filter { $0.task == nil }.count)
            }
        }, onCancel: {
            Task { await self.cancel(consumer: consumer, request: request) }
        })
    }

    private func cancel(consumer: UUID, request: PosterImageRequest) {
        pendingDemands[consumer] = nil
        guard var entry = entries[request], let removed = entry.consumers.removeValue(forKey: consumer) else { return }
        removed.continuation.resume(throwing: CancellationError())
        if entry.consumers.isEmpty {
            entries[request] = nil
            entry.task?.cancel()
            if running[entry.id] != nil { running[entry.id]?.stopping = true }
        } else {
            entries[request] = entry
            refreshRunning(for: entry)
        }
        drain()
    }

    func update(consumer: UUID, request: PosterImageRequest, demand: PosterImageDemand, revision: UInt64) {
        guard !retiredConsumers.contains(consumer) else { return }
        if reservations[consumer] != nil { reservations[consumer]?.demand = demand }
        guard var entry = entries[request], var value = entry.consumers[consumer] else {
            // An update may overtake the initial actor hop from the preheater.
            if revision > (pendingDemands[consumer]?.revision ?? 0) {
                pendingDemands[consumer] = (revision, demand)
            }
            return
        }
        guard revision > value.revision else { return }
        value.demand = demand
        value.revision = revision
        entry.consumers[consumer] = value
        entries[request] = entry
        refreshRunning(for: entry)
        drain()
    }

    func forget(consumer: UUID) {
        reservations[consumer] = nil
        pendingDemands[consumer] = nil
        if retiredConsumers.insert(consumer).inserted { retiredOrder.append(consumer) }
        if retiredOrder.count > 256 {
            for old in retiredOrder.prefix(128) { retiredConsumers.remove(old) }
            retiredOrder.removeFirst(128)
        }
        drain()
    }

    private func refreshRunning(for entry: Entry) {
        if running[entry.id] != nil { running[entry.id]?.demand = entry.demand }
    }

    func cancelAll() {
        for entry in entries.values {
            entry.consumers.values.forEach { $0.continuation.resume(throwing: CancellationError()) }
            entry.task?.cancel()
            if running[entry.id] != nil { running[entry.id]?.stopping = true }
        }
        entries.removeAll()
        reservations.removeAll()
        pendingDemands.removeAll()
    }

    func stats() -> Stats {
        Stats(active: running.count, queued: entries.values.filter { $0.task == nil }.count,
              maximumActive: maximumActive, maximumQueued: maximumQueued, decoded: decoded, decodedOnMain: decodedOnMain, decodeWorkers: workers.count)
    }

    private func drain() {
        // A request that was visible may become speculative while its network
        // task is still active. Reclaim only the excess slots, preserving all
        // consumer continuations so the request can resume if it is needed.
        let speculative = running.filter { !$0.value.stopping && !$0.value.demand.priority.isImmediate }
        for (id, _) in speculative.sorted(by: { $0.value.demand > $1.value.demand }).prefix(max(0, speculative.count - 2)) {
            preempt(id)
        }
        let visibleWaiting = entries.values.filter { $0.task == nil && $0.demand.priority.isImmediate }.count
        let stopping = running.values.filter(\.stopping).count
        let freeWhenStopped = max(0, 6 - (running.count - stopping))
        for _ in 0..<max(0, visibleWaiting - freeWhenStopped) {
            guard let victim = running.filter({ !$0.value.stopping && !$0.value.demand.priority.isImmediate })
                .max(by: { $0.value.demand < $1.value.demand })?.key else { break }
            preempt(victim)
        }
        while running.count < 6 {
            let speculativeActive = running.values.filter { !$0.demand.priority.isImmediate }.count
            guard let pair = entries.filter({ $0.value.task == nil && $0.value.demand.priority != .passive && ($0.value.demand.priority.isImmediate || speculativeActive < 2) })
                .min(by: { lhs, rhs in
                    lhs.value.demand == rhs.value.demand ? lhs.value.order < rhs.value.order : lhs.value.demand < rhs.value.demand
                }) else { return }
            // Reserve the entire viewport plan before consumers hop onto this
            // actor. A late-arriving top-left consumer keeps its admission rank.
            if reservations.values.contains(where: {
                entries[$0.request]?.task == nil && $0.demand < pair.value.demand
            }) { return }
            let request = pair.key
            var entry = pair.value
            let id = UUID()
            entry.id = id
            let demand = entry.demand
            let worker = workers[workerIndex % workers.count]
            workerIndex += 1
            running[id] = Running(request: request, demand: demand)
            maximumActive = max(maximumActive, running.count)
            entry.task = Task {
                let result: Result<DecodedPoster, Error>
                do {
                    do { result = .success(try await load(request, worker: worker)) }
                    catch {
                        guard !Task.isCancelled, entries[request]?.id == id,
                              entries[request]?.demand.priority.isImmediate == true,
                              PosterImageRetryPolicy.isTransient(error) else { throw error }
                        try await Task.sleep(nanoseconds: 600_000_000)
                        try Task.checkCancellation()
                        guard entries[request]?.id == id,
                              entries[request]?.demand.priority.isImmediate == true else { throw CancellationError() }
                        result = .success(try await load(request, worker: worker))
                    }
                } catch { result = .failure(error) }
                finish(request: request, id: id, result: result)
            }
            entries[request] = entry
        }
    }

    private func preempt(_ id: UUID) {
        guard let run = running[id], !run.stopping,
              var entry = entries[run.request], entry.id == id else { return }
        running[id]?.stopping = true
        entry.preempted = true
        entry.task?.cancel()
        entries[run.request] = entry
    }

    private func load(_ request: PosterImageRequest, worker: PosterDecodeWorker) async throws -> DecodedPoster {
        var loaded = try await dataRepository.data(for: request.url)
        try Task.checkCancellation()
        let image: DecodedPoster
        do { image = try await worker.decode(loaded.data, pixels: request.pixels) }
        catch {
            guard loaded.origin == .disk, !Task.isCancelled else { throw error }
            loaded = LoadedImageData(data: try await dataRepository.downloadedData(for: request.url), origin: .network)
            image = try await worker.decode(loaded.data, pixels: request.pixels)
        }
        try Task.checkCancellation()
        if loaded.origin == .network { await dataRepository.persistValidatedData(loaded.data, for: request.url) }
        return image
    }

    private func finish(request: PosterImageRequest, id: UUID, result: Result<DecodedPoster, Error>) {
        running[id] = nil
        if case .success(let value) = result { decoded += 1; if value.usedMainThread { decodedOnMain += 1 } }
        if var entry = entries[request], entry.id == id {
            if entry.preempted, case .failure(let error) = result,
               AsyncCancellationPolicy.isCancellation(error) {
                entry.task = nil
                entry.preempted = false
                entries[request] = entry
            } else {
                entries[request] = nil
                for consumer in entry.consumers.values { consumer.continuation.resume(with: result) }
            }
        }
        drain()
    }
}

final class ImageRepository: Sendable {
    private let dataRepository: ImageDataRepository
    private let posterPipeline: PosterImagePipeline
    @MainActor private let memoryCache = ImageMemoryCache()
    @MainActor private var inFlightImages: [URL: InFlightImageLoad] = [:]

    init(dataRepository: ImageDataRepository) {
        self.dataRepository = dataRepository
        self.posterPipeline = PosterImagePipeline(dataRepository: dataRepository)
    }

    @MainActor
    func cachedPoster(for request: PosterImageRequest) -> NSImage? {
        memoryCache.poster(for: request)
    }

    @MainActor
    func posterImage(for request: PosterImageRequest, priority: PosterImagePriority = .visible,
                     distance: Int = 0, readingOrder: Int = 0, consumer: UUID? = nil) async throws -> NSImage {
        let token = consumer ?? UUID()
        defer { if let consumer { Task { await posterPipeline.forget(consumer: consumer) } } }
        if let cached = cachedPoster(for: request) { return cached }
        let decoded = try await posterPipeline.image(for: request,
            demand: PosterImageDemand(priority: priority, distance: distance, readingOrder: readingOrder), consumer: token)
        try Task.checkCancellation()
        if let cached = cachedPoster(for: request) { return cached }
        let image = NSImage(cgImage: decoded.image, size: NSSize(width: decoded.image.width, height: decoded.image.height))
        memoryCache.insertPoster(image, for: request,
            decodedCost: decoded.image.bytesPerRow * decoded.image.height)
        return image
    }

    func posterPipelineStats() async -> PosterImagePipeline.Stats { await posterPipeline.stats() }

    func reservePosterDemands(_ values: [PosterImageReservation]) async { await posterPipeline.reserve(values) }

    @MainActor
    func updatePosterPriority(for request: PosterImageRequest, consumer: UUID,
                              priority: PosterImagePriority, distance: Int, readingOrder: Int = 0, revision: UInt64) {
        Task { await posterPipeline.update(consumer: consumer, request: request,
            demand: PosterImageDemand(priority: priority, distance: distance, readingOrder: readingOrder), revision: revision) }
    }

    @MainActor
    func cachedImage(for url: URL) -> NSImage? {
        memoryCache.image(for: ImageCacheIdentity(url: url))
    }

    @MainActor
    func image(for url: URL) async throws -> NSImage {
        if let cached = cachedImage(for: url) {
            return cached
        }
        if let load = inFlightImages[url] {
            try await load.task.value
            return try cachedImageAfterLoad(for: url)
        }

        let loadID = UUID()
        let task = Task { @MainActor in
            try await loadAndCacheImage(for: url)
        }
        inFlightImages[url] = InFlightImageLoad(id: loadID, task: task)
        defer {
            if inFlightImages[url]?.id == loadID {
                inFlightImages[url] = nil
            }
        }
        try await task.value
        return try cachedImageAfterLoad(for: url)
    }

    @MainActor
    func trimDecodedMemoryCache() { memoryCache.removeAll() }

    @MainActor
    func clear() async throws {
        memoryCache.removeAll()
        try await dataRepository.clear()
    }

    @MainActor
    func cancelInFlightLoads() async {
        await posterPipeline.cancelAll()
        for load in inFlightImages.values {
            load.task.cancel()
        }
        inFlightImages.removeAll()
        await dataRepository.cancelInFlightLoads()
    }

    @MainActor
    private func loadAndCacheImage(for url: URL) async throws {
        if cachedImage(for: url) != nil {
            return
        }

        var loaded = try await dataRepository.data(for: url)
        try Task.checkCancellation()
        if cachedImage(for: url) != nil {
            return
        }

        var image = NSImage(data: loaded.data)
        if image == nil, loaded.origin == .disk {
            loaded = LoadedImageData(
                data: try await dataRepository.downloadedData(for: url),
                origin: .network
            )
            try Task.checkCancellation()
            if cachedImage(for: url) != nil {
                return
            }
            image = NSImage(data: loaded.data)
        }

        guard let image else {
            throw AppError.decoding(
                L10n.string("poster.invalid-image", fallback: "The poster is not a valid image.")
            )
        }
        if loaded.origin == .network {
            await dataRepository.persistValidatedData(loaded.data, for: url)
        }
        memoryCache.insert(image, for: ImageCacheIdentity(url: url))
    }

    @MainActor
    private func cachedImageAfterLoad(for url: URL) throws -> NSImage {
        guard let image = cachedImage(for: url) else {
            throw AppError.decoding(
                L10n.string("poster.invalid-image", fallback: "The poster is not a valid image.")
            )
        }
        return image
    }
}

enum RemoteImageLoadingPolicy {
    static func shouldClearCurrentImage(for nextURL: URL?) -> Bool {
        nextURL == nil
    }

    static func shouldShowFailure(hasCurrentImage: Bool) -> Bool {
        !hasCurrentImage
    }
}

/// Posters never display an image belonging to a prior URL or size rendition.
#if DEBUG
struct PosterRemoteImage: View {
    @Environment(\.imageRepository) private var repository
    @Environment(\.posterCardPriority) private var priority
    let request: PosterImageRequest
    @State private var loaded: (request: PosterImageRequest, image: NSImage)?
    @State private var failedRequest: PosterImageRequest?

    private var displayed: NSImage? {
        if loaded?.request == request { return loaded?.image }
        return repository?.cachedPoster(for: request)
    }
    var body: some View {
        let imageAtRender = displayed
        Group {
            if let image = imageAtRender {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Group {
                    if failedRequest == request {
                        Image(systemName: "photo").font(.title2)
                            .foregroundColor(.secondary)
                    } else {
                        Color.clear
                    }
                }
                // A hot memory-cache hit never mounts the loading task.
                .task(id: request) {
                    if failedRequest != nil { failedRequest = nil }
                    guard let repository else { return }
                    do {
                        let image = try await repository.posterImage(for: request,
                            priority: priority,
                            distance: priority == .reverse ? Int.max : 0)
                        guard !Task.isCancelled else { return }
                        loaded = (request, image)
                    } catch {
                        guard !Task.isCancelled,
                              !AsyncCancellationPolicy.isCancellation(error) else { return }
                        failedRequest = request
                    }
                }
            }
        }
        .onChange(of: request) { nextRequest in
            if loaded?.request != nextRequest { loaded = nil }
            if failedRequest != nil { failedRequest = nil }
        }
        .onDisappear {
            loaded = nil
            failedRequest = nil
        }
    }
}
#endif

#if DEBUG
private struct PosterLabNativeImageKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PosterLabLegacyImageKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var posterLabNativeImage: Bool {
        get { self[PosterLabNativeImageKey.self] }
        set { self[PosterLabNativeImageKey.self] = newValue }
    }

    var posterLabLegacyImage: Bool {
        get { self[PosterLabLegacyImageKey.self] }
        set { self[PosterLabLegacyImageKey.self] = newValue }
    }
}
#endif

/// Isolated image-carrier experiment. The real repository and request remain
/// unchanged; image completion updates AppKit instead of SwiftUI card state.
struct PosterNativeRemoteImage: NSViewRepresentable {
    @Environment(\.imageRepository) private var repository
    @Environment(\.posterCardPriority) private var priority
    @Environment(\.browserSurfaceVisible) private var surfaceVisible
    let request: PosterImageRequest

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignCenter
        view.isEditable = false
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        context.coordinator.update(view: view, request: request,
            repository: repository, priority: priority, isActive: surfaceVisible)
    }

    static func dismantleNSView(_ view: NSImageView, coordinator: Coordinator) {
        coordinator.cancel()
    }

    @MainActor
    final class Coordinator {
        enum Phase { case idle, loading, loaded, failed }
        private(set) var phase: Phase = .idle
        private var retryRevision: UInt64 = 0
        private weak var view: NSView?
        private weak var repository: ImageRepository?
        private var request: PosterImageRequest?
        private var hasDisplayedImage = false
        private var task: Task<Void, Never>?
        private var generation: UInt64 = 0

        func update(view: NSView, request: PosterImageRequest,
                    repository: ImageRepository?, priority: PosterImagePriority, retryRevision: UInt64 = 0, isActive: Bool = true) {
            guard isActive else { suspend(); return }
            let samePoster = self.view === view && self.repository === repository && self.request?.url == request.url
            let unchanged = samePoster && self.request == request
            if unchanged, phase == .loaded { return }
            if unchanged, let cached = repository?.cachedPoster(for: request) {
                show(cached); phase = .loaded
                return
            }
            guard !unchanged || phase == .idle || (phase == .failed && self.retryRevision != retryRevision) else { return }
            self.retryRevision = retryRevision
            task?.cancel()
            task = nil
            generation &+= 1
            let currentGeneration = generation
            self.view = view
            self.request = request
            self.repository = repository
            let cached = repository?.cachedPoster(for: request)
            // Keep the lower-resolution image during a size change, never across titles.
            if cached != nil || !samePoster || !hasDisplayedImage { show(cached) }
            phase = cached == nil ? .idle : .loaded
            guard cached == nil, let repository else { return }
            phase = .loading
            task = Task { [weak self] in
                do {
                    let image = try await repository.posterImage(for: request,
                        priority: priority,
                        distance: priority == .reverse ? Int.max : 0)
                    guard !Task.isCancelled, let self,
                          self.generation == currentGeneration,
                          self.request == request else { return }
                    self.show(image)
                    self.phase = .loaded
                    self.task = nil
                } catch {
                    guard let self,
                          self.generation == currentGeneration,
                          self.request == request else { return }
                    self.task = nil
                    if Task.isCancelled || AsyncCancellationPolicy.isCancellation(error) {
                        self.phase = .idle; return
                    }
                    self.phase = .failed
                    guard !self.hasDisplayedImage else { return }
                    if let layerView = self.view as? PosterLayerImageView {
                        layerView.showFailure()
                    } else {
                        (self.view as? NSImageView)?.image = NSImage(systemSymbolName: "photo",
                            accessibilityDescription: nil)
                    }
                    self.task = nil
                }
            }
        }

        private func show(_ image: NSImage?) {
            hasDisplayedImage = image != nil
            if let imageView = view as? NSImageView {
                imageView.image = image
            } else if let layerView = view as? PosterLayerImageView {
                layerView.show(image)
            }
        }

        func suspend() {
            guard task != nil else { return }
            generation &+= 1
            task?.cancel(); task = nil
            phase = .idle
            // Retain the displayed image and request; resume never flashes an
            // empty placeholder merely because the window was covered.
        }

        func cancel() {
            phase = .idle
            generation &+= 1
            task?.cancel()
            task = nil
            show(nil)
            view = nil
            request = nil
            repository = nil
        }
    }
}

/// This second carrier keeps image changes inside a stable layer-backed view.
/// It has no image-dependent intrinsic size and does not invalidate SwiftUI
/// card state when a decoded poster arrives.
struct PosterLayerRemoteImage: NSViewRepresentable {
    @Environment(\.imageRepository) private var repository
    @Environment(\.posterCardPriority) private var priority
    @Environment(\.browserSurfaceVisible) private var surfaceVisible
    let request: PosterImageRequest

    func makeCoordinator() -> PosterNativeRemoteImage.Coordinator {
        PosterNativeRemoteImage.Coordinator()
    }

    func makeNSView(context: Context) -> PosterLayerImageView {
        let view = PosterLayerImageView(frame: .zero)
        view.onDetach = { [weak coordinator = context.coordinator] in
            coordinator?.cancel()
        }
        return view
    }

    func updateNSView(_ view: PosterLayerImageView, context: Context) {
        context.coordinator.update(view: view, request: request,
            repository: repository, priority: priority, isActive: surfaceVisible)
    }

    static func dismantleNSView(_ view: PosterLayerImageView,
                                coordinator: PosterNativeRemoteImage.Coordinator) {
        coordinator.cancel()
        view.onDetach = nil
    }
}

final class PosterLayerImageView: NSView {
    var onDetach: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        setAccessibilityElement(false)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { onDetach?() }
    }

    func show(_ image: NSImage?) {
        layer?.contentsGravity = .resizeAspect
        layer?.contents = image?.cgImage(forProposedRect: nil,
            context: nil, hints: nil)
    }

    func showFailure() {
        layer?.contentsGravity = .center
        layer?.contents = NSImage(systemSymbolName: "photo",
            accessibilityDescription: nil)?.cgImage(forProposedRect: nil,
                context: nil, hints: nil)
    }
}

@MainActor
final class PosterPreheater {
    private struct Job {
        let consumer: UUID
        let task: Task<Void, Never>
        var demand: PosterImageDemand
        var revision: UInt64 = 0
        var finished = false
        var failed = false
    }
    private var jobs: [PosterImageRequest: Job] = [:]
    private var lastPlan: [PosterPrefetchRequest] = []
    func update(_ plan: [PosterPrefetchRequest], repository: ImageRepository?) {
        let plan = Self.coalesced(plan)
        let evicted = plan.filter { jobs[$0.request]?.finished == true && jobs[$0.request]?.failed == false && repository?.cachedPoster(for: $0.request) == nil }
        guard plan != lastPlan || !evicted.isEmpty else { return }
        for item in evicted { jobs[item.request] = nil }
        lastPlan = plan
        let demands = Dictionary(uniqueKeysWithValues: plan.map { ($0.request, $0.demand) })
        for key in Array(jobs.keys) where demands[key] == nil { jobs.removeValue(forKey: key)?.task.cancel() }
        guard let repository else { return }
        let reservations = plan.filter { jobs[$0.request] == nil && repository.cachedPoster(for: $0.request) == nil }
            .map { PosterImageReservation(request: $0.request, consumer: UUID(), demand: $0.demand) }
        let tokens = Dictionary(uniqueKeysWithValues: reservations.map { ($0.request, $0.consumer) })
        let admission = Task { await repository.reservePosterDemands(reservations) }
        for item in plan {
            let request = item.request
            if var job = jobs[request] {
                if job.demand != item.demand {
                    job.demand = item.demand
                    job.revision &+= 1
                    jobs[request] = job
                    if !job.finished {
                        repository.updatePosterPriority(for: request, consumer: job.consumer,
                            priority: item.demand.priority, distance: item.demand.distance, readingOrder: item.demand.readingOrder, revision: job.revision)
                    }
                }
            } else if repository.cachedPoster(for: request) == nil {
                guard let consumer = tokens[request] else { continue }
                let task = Task { [weak self] in
                    await admission.value
                    do {
                        _ = try await repository.posterImage(for: request, priority: item.demand.priority,
                            distance: item.demand.distance, readingOrder: item.demand.readingOrder, consumer: consumer)
                        self?.markFinished(request: request, consumer: consumer, failed: false)
                    } catch { self?.markFinished(request: request, consumer: consumer, failed: !AsyncCancellationPolicy.isCancellation(error)) }
                }
                jobs[request] = Job(consumer: consumer, task: task, demand: item.demand)
            }
        }
    }
    /// Several cards can share artwork. Preserve ordering and the strongest demand.
    static func coalesced(_ plan: [PosterPrefetchRequest]) -> [PosterPrefetchRequest] {
        var indices: [PosterImageRequest: Int] = [:]
        var result: [PosterPrefetchRequest] = []
        for item in plan {
            if let index = indices[item.request] {
                if item.demand < result[index].demand { result[index] = item }
            } else {
                indices[item.request] = result.count
                result.append(item)
            }
        }
        return result
    }

    private func markFinished(request: PosterImageRequest, consumer: UUID, failed: Bool) {
        guard jobs[request]?.consumer == consumer else { return }
        jobs[request]?.finished = true
        jobs[request]?.failed = failed
    }
    func retryFailed() {
        for key in Array(jobs.keys) where jobs[key]?.failed == true { jobs.removeValue(forKey: key)?.task.cancel() }
        lastPlan.removeAll()
    }
    func cancel() {
        jobs.values.forEach { $0.task.cancel() }
        jobs.removeAll()
        lastPlan.removeAll()
    }
    deinit { jobs.values.forEach { $0.task.cancel() } }
}

struct PosterPrefetchRequest: Equatable {
    let request: PosterImageRequest
    let demand: PosterImageDemand
}

private struct PosterCardPriorityKey: EnvironmentKey {
    static let defaultValue: PosterImagePriority = .visible
}

extension EnvironmentValues {
    var posterCardPriority: PosterImagePriority {
        get { self[PosterCardPriorityKey.self] }
        set { self[PosterCardPriorityKey.self] = newValue }
    }
}

private struct ImageRepositoryKey: EnvironmentKey {
    static let defaultValue: ImageRepository? = nil
}

extension EnvironmentValues {
    var imageRepository: ImageRepository? {
        get { self[ImageRepositoryKey.self] }
        set { self[ImageRepositoryKey.self] = newValue }
    }
}

struct RemoteImage<Content: View, Placeholder: View>: View {
    @Environment(\.imageRepository) private var repository
    let url: URL?
    let content: (Image) -> Content
    let placeholder: () -> Placeholder

    @State private var image: NSImage?
    @State private var loadFailed = false

    init(
        url: URL?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
    }

    var body: some View {
        Group {
            if let image = displayedImage {
                content(Image(nsImage: image))
            } else if loadFailed {
                Image(systemName: "photo")
                    .font(.title2)
                    .foregroundColor(.secondary)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            loadFailed = false
            if RemoteImageLoadingPolicy.shouldClearCurrentImage(for: url) {
                image = nil
            }
            guard let url, let repository else { return }
            if let cached = repository.cachedImage(for: url) {
                image = cached
                return
            }
            do {
                let loaded = try await repository.image(for: url)
                guard !Task.isCancelled, self.url == url else { return }
                image = loaded
            } catch {
                guard !Task.isCancelled, self.url == url else { return }
                loadFailed = RemoteImageLoadingPolicy.shouldShowFailure(
                    hasCurrentImage: image != nil || repository.cachedImage(for: url) != nil
                )
            }
        }
    }

    private var displayedImage: NSImage? {
        image ?? url.flatMap { repository?.cachedImage(for: $0) }
    }
}

struct RemoteImageCandidates<Content: View, Placeholder: View>: View {
    @Environment(\.imageRepository) private var repository
    let urls: [URL]
    let content: (Image) -> Content
    let placeholder: () -> Placeholder

    @State private var image: NSImage?

    init(
        urls: [URL],
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.urls = urls
        self.content = content
        self.placeholder = placeholder
    }

    var body: some View {
        Group {
            if let image = displayedImage {
                content(Image(nsImage: image))
            } else {
                placeholder()
            }
        }
        .task(id: urls) {
            image = nil
            guard let repository else { return }
            if let cached = urls.lazy.compactMap({
                repository.cachedImage(for: $0)
            }).first {
                image = cached
                return
            }
            for candidate in urls {
                guard !Task.isCancelled else { return }
                guard let loaded = try? await repository.image(for: candidate) else {
                    continue
                }
                guard !Task.isCancelled, urls.contains(candidate) else { return }
                image = loaded
                return
            }
        }
    }

    private var displayedImage: NSImage? {
        image ?? urls.lazy.compactMap { repository?.cachedImage(for: $0) }.first
    }
}
