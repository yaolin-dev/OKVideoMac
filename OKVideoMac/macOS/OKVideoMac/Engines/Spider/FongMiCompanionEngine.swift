@testable import OKVideoMac
import CryptoKit
import Foundation
import OKVideoCore

/// One bounded pool for the genuine upstream host. Each entry owns its adapter,
/// provider instance and proxy identity. No global "last loaded Spider" route.
actor FongMiCompanionEngine {
    struct Entry {
        let token: UUID
        let descriptor: FongMiSpiderSession.Descriptor
        let endpoint: FongMiRuntimeEndpoint
        let session: FongMiSpiderSession
        var busy = true
        var pinned = false
        var interaction = false
        var used = ProcessInfo.processInfo.systemUptime
    }
    struct Asset {
        let endpoint: FongMiRuntimeEndpoint
        let server: QuickJSProxyServer
        let url: URL
        let reversePort: Int
    }
    let runtime: FongMiCompanionRuntime
    private let adapterFile: URL?
    private let components = FongMiComponentStore()
    private var entries: [String: Entry] = [:]
    private var asset: Asset?
    private var assetTask: (id: UUID, task: Task<Asset, Error>)?
    private var heartbeat: Task<Void, Never>?
    private var epoch = UUID()
    private let capacity: Int

    init(runtime: FongMiCompanionRuntime, adapterFile: URL? = nil, capacity: Int = 6) {
        self.runtime = runtime; self.adapterFile = adapterFile
        self.capacity = min(6, max(1, capacity))
    }

    static func upstreamMethod(_ method: String) throws -> String {
        let names = ["home":"homeContent", "homeVod":"homeVideoContent",
            "category":"categoryContent", "detail":"detailContent", "search":"searchContent",
            "play":"playerContent", "action":"action", "live":"liveContent",
            "sniffer":"manualVideoCheck", "isVideo":"isVideoFormat"]
        guard let name = names[method] else { throw AppError.spider("此 FongMi 调用尚未接入：" + method) }
        return name
    }

    func prepare(owner: String, descriptor: FongMiSpiderSession.Descriptor) async throws {
        _ = try await execute(owner: owner, descriptor: descriptor, method: nil, arguments: [])
    }

    func call(owner: String, descriptor: FongMiSpiderSession.Descriptor,
              method: String, arguments: [JSONValue]) async throws -> JSONValue {
        try await execute(owner: owner, descriptor: descriptor, method: method, arguments: arguments)
    }

    private func execute(owner: String, descriptor: FongMiSpiderSession.Descriptor,
                         method: String?, arguments: [JSONValue]) async throws -> JSONValue {
        if method == "destroy" { await release(owner); return .null }
        let currentEpoch = epoch
        let name = try method.map(Self.upstreamMethod)
        let started = ProcessInfo.processInfo.systemUptime
        let ready = try await runtime.ensureReady()
        var entry: Entry
        var needsLoad = false
        // Recheck every condition after suspension. In particular, closing a
        // victim cannot grant a slot that another caller has already taken.
        while true {
            try Task.checkCancellation()
            guard epoch == currentEpoch else { throw CancellationError() }
            guard ProcessInfo.processInfo.systemUptime-started < 240 else { throw FongMiSpiderSession.Failure.busy }
            if var existing = entries[owner] {
                if existing.busy {
                    try await Task.sleep(nanoseconds: 100_000_000)
                    continue
                }
                if existing.descriptor != descriptor || existing.endpoint != ready {
                    await release(owner); continue
                }
                existing.busy = true; existing.used = ProcessInfo.processInfo.systemUptime
                entry = existing; entries[owner] = existing
                break
            }
            if entries.count >= capacity {
                if let victim = entries.filter({ !$0.value.busy && !$0.value.pinned && !$0.value.interaction })
                    .min(by: { $0.value.used < $1.value.used })?.key {
                    await release(victim); continue
                }
                if entries.values.contains(where: { $0.busy }) {
                    try await Task.sleep(nanoseconds: 100_000_000); continue
                }
                throw AppError.spider("兼容引擎会话已占满，请关闭当前播放或配置操作后重试")
            }
            entry = Entry(token: UUID(), descriptor: descriptor, endpoint: ready,
                session: try FongMiSpiderSession(endpoint: ready.url))
            entries[owner] = entry; needsLoad = true
            break
        }
        if needsLoad {
            do {
                let shared = try await adapter(for: ready)
                guard epoch == currentEpoch else { throw CancellationError() }
                let component = try await components.acquire(descriptor.jar)
                defer { Task { await components.release(component) } }
                try Task.checkCancellation()
                guard epoch == currentEpoch, entries[owner]?.token == entry.token else { throw CancellationError() }
                var source = URLComponents(url: shared.url, resolvingAgainstBaseURL: false)!
                source.queryItems = (source.queryItems ?? []) + [URLQueryItem(name: "component", value: component)]
                let componentScope = FongMiJavaScriptDescriptor.digest(Data(((descriptor.configurationID ?? owner) + "\0" + descriptor.jar).utf8))
                let storageKey = FongMiJavaScriptDescriptor.digest(Data((owner + "\0" + descriptor.api).utf8))
                let payload: [String: JSONValue] = ["api":.string(descriptor.api), "ext":.string(descriptor.ext),
                    "componentScope": .string(componentScope), "storageKey": .string(storageKey),
                    "jar":.string(source.url!.absoluteString), "serverPort":.integer(Int64(ready.guestPort))]
                let text = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
                // Upstream Download deduplicates by URL, not destination. Each
                // loader needs a distinct transfer URL for its private copy.
                var adapterURL = URLComponents(url: shared.url, resolvingAgainstBaseURL: false)!
                adapterURL.queryItems = (adapterURL.queryItems ?? []) + [URLQueryItem(name: "transfer", value: entry.token.uuidString)]
                try await entry.session.load(.init(api: "csp_OKVideoRuntime", ext: text, jar: adapterURL.url!.absoluteString))
            } catch {
                if entries[owner]?.token == entry.token { entries.removeValue(forKey: owner) }
                await entry.session.close(); throw error
            }
        }
        defer {
            if entries[owner]?.token == entry.token {
                entries[owner]?.busy = false
                entries[owner]?.used = ProcessInfo.processInfo.systemUptime
            }
        }
        do {
            guard epoch == currentEpoch else { throw CancellationError() }
            guard let method, let name else {
                entries[owner]?.interaction = true
                startHeartbeat(); return .null
            }
            var args = arguments
            if method == "action" {
                guard let argument = arguments.first?.stringValue else { throw FongMiSpiderSession.Failure.invalidResponse }
                let envelope: [String: JSONValue] = ["protocol": .integer(1), "operation": .string("action"), "argument": .string(argument)]
                args = [.string(String(decoding: try JSONEncoder().encode(envelope), as: UTF8.self))]
            }
            let value = try await entry.session.call(method: name, arguments: args)
            guard epoch == currentEpoch, entries[owner]?.token == entry.token else { throw CancellationError() }
            if method == "play" {
                // The application has one player; a new handoff replaces its
                // previous lease while preserving every in-flight request.
                unpinPlayback(); entries[owner]?.pinned = true
            }
            startHeartbeat()
            return value
        } catch {
            if Task.isCancelled || error is CancellationError || error as? FongMiSpiderSession.Failure == .expired
                || error as? FongMiSpiderSession.Failure == .timedOut {
                if entries[owner]?.token == entry.token { entries.removeValue(forKey: owner) }
                await entry.session.close()
            }
            throw error
        }
    }

    func paste(_ text: String, owner: String,
               validateFocus: @Sendable () async throws -> Void) async throws {
        guard !text.isEmpty, text.utf8.count <= 16_384,
              let entry = entries[owner], entry.interaction else {
            throw AppError.spider("配置输入已失效，或文字过长")
        }
        let shared = try await adapter(for: entry.endpoint)
        let session = try FongMiSpiderSession(endpoint: entry.endpoint.url, deadlineSeconds: 10)
        // The provider may be blocked waiting for this very dialog to finish.
        // An independent input session leaves its worker and playback lease intact.
        var adapterURL = URLComponents(url: shared.url, resolvingAgainstBaseURL: false)!
        adapterURL.queryItems = (adapterURL.queryItems ?? []) + [.init(name: "transfer", value: UUID().uuidString)]
        let input = await components.offerText(text)
        defer { Task { await components.discardText(input) } }
        do {
            try await session.load(.init(api: "csp_OKVideoText", ext: "", jar: adapterURL.url!.absoluteString))
            try await validateFocus()
            guard entries[owner]?.token == entry.token else { throw CancellationError() }
            var address = URLComponents(url: shared.url, resolvingAgainstBaseURL: false)!
            address.queryItems = (address.queryItems ?? []) + [.init(name: "text", value: input)]
            let reply = try await session.call(method: "action", arguments: [.string(address.url!.absoluteString)])
            guard reply == .bool(true) || reply.stringValue == "true" else { throw FongMiSpiderSession.Failure.invalidResponse }
            await session.close()
        } catch {
            await session.close()
            throw error
        }
    }

    func finishInteraction(_ owner: String) { entries[owner]?.interaction = false }

    func unpinPlayback() { for key in entries.keys { entries[key]?.pinned = false } }

    func release(_ owner: String) async {
        guard let old = entries.removeValue(forKey: owner) else { return }
        await old.session.close()
    }

    func close() async {
        epoch = UUID(); heartbeat?.cancel(); heartbeat = nil
        await components.close()
        let pending = assetTask; assetTask?.task.cancel(); assetTask = nil
        if let pending, case .success(let value) = await pending.task.result { await disposeAsset(value) }
        let old = entries.values; entries.removeAll()
        for entry in old { await entry.session.close() }
        if let asset {
            self.asset = nil; await disposeAsset(asset)
        }
        await runtime.invalidate()
    }

    private func startHeartbeat() {
        guard heartbeat == nil else { return }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
                await self?.touchSessions()
            }
        }
    }
    private func touchSessions() async {
        for (owner, entry) in entries where !entry.busy {
            do { try await entry.session.keepAlive() }
            catch { if entries[owner]?.token == entry.token, entries[owner]?.busy == false { await release(owner) } }
        }
    }

    private func adapter(for ready: FongMiRuntimeEndpoint) async throws -> Asset {
        if let asset, asset.endpoint == ready { return asset }
        let currentEpoch = epoch
        if let pending = assetTask {
            let value = try await pending.task.value
            guard value.endpoint == ready, epoch == currentEpoch else { throw CancellationError() }
            return value
        }
        let id = UUID(), task = Task { try await self.openAdapter(ready) }
        assetTask = (id, task)
        defer { if assetTask?.id == id { assetTask = nil } }
        let result = try await task.value
        guard !Task.isCancelled, epoch == currentEpoch else {
            await disposeAsset(result); throw CancellationError()
        }
        asset = result
        return result
    }
    private func disposeAsset(_ value: Asset) async {
        value.server.stop()
        let runtime = runtime
        await Task.detached {
            _ = try? await runtime.adb(value.endpoint, arguments: ["reverse", "--remove", "tcp:\(value.reversePort)"])
        }.value
    }
    private func openAdapter(_ ready: FongMiRuntimeEndpoint) async throws -> Asset {
        if let old = asset {
            asset = nil; await disposeAsset(old)
        }
        guard let file = adapterFile ?? Bundle.main.url(forResource: "FongMiCompanion", withExtension: "jar") else {
            throw AppError.spider("安装包缺少 FongMi 兼容组件，请重新安装")
        }
        let data = try Data(contentsOf: file)
        guard !data.isEmpty, data.count <= 1024 * 1024 else { throw AppError.spider("FongMi 兼容组件大小无效") }
        let expected = try String(contentsOf: file.deletingPathExtension().appendingPathExtension("sha256"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard expected == actual else { throw AppError.spider("FongMi 兼容组件完整性校验失败") }
        let components = components
        let server = try QuickJSProxyServer(artifactHandler: { parameters in
            if let token = parameters["text"] { return try await components.takeText(token) }
            if let token = parameters["component"] { return try await components.bytes(for: token) }
            return data
        })
        var reversePort: Int?
        do {
            let local = try await server.start()
            let answer = try await runtime.adb(ready, arguments: ["reverse", "tcp:0", "tcp:\(local.port!)"])
            guard let port = Int(answer.trimmingCharacters(in: .whitespacesAndNewlines)), (1...65535).contains(port) else {
                throw AppError.spider("无法建立兼容组件传输通道")
            }
            reversePort = port
            var remote = URLComponents(url: local, resolvingAgainstBaseURL: false)!
            remote.port = port
            try Task.checkCancellation()
            return Asset(endpoint: ready, server: server, url: remote.url!, reversePort: port)
        } catch {
            server.stop()
            if let reversePort {
                let runtime = runtime
                await Task.detached { _ = try? await runtime.adb(ready, arguments: ["reverse", "--remove", "tcp:\(reversePort)"]) }.value
            }
            throw error
        }
    }
}


/// Transfer URLs are session-owned. The upstream host shares verified JARs within a configuration. Reuses the host HTTP client and never persists
/// private source URLs or bytes into the application bundle.
actor FongMiComponentStore {
    private struct Cached { let bytes: Data; var used: UInt64 }
    private let http: any HTTPClient
    private let maximumCachedBytes: Int
    private var cache: [String: Cached] = [:]
    private var pending: [String: (id: UUID, task: Task<Data, Error>)] = [:]
    private var transfers: [String: Data] = [:]
    private var inputs: [String: Data] = [:]
    private var clock: UInt64 = 0
    private var epoch = UUID()
    init(http: any HTTPClient = URLSessionHTTPClient(), maximumCachedBytes: Int = 128 * 1024 * 1024) {
        self.http = http; self.maximumCachedBytes = max(0, maximumCachedBytes)
    }
    func acquire(_ reference: String) async throws -> String {
        let generation = epoch
        let data: Data
        clock += 1
        if var hit = cache[reference] {
            hit.used = clock; cache[reference] = hit; data = hit.bytes
        } else {
            let work: (id: UUID, task: Task<Data, Error>)
            if let existing = pending[reference] { work = existing }
            else {
                let http = http
                work = (UUID(), Task { try await Self.download(reference, http: http) })
                pending[reference] = work
            }
            do { data = try await work.task.value }
            catch {
                if pending[reference]?.id == work.id { pending.removeValue(forKey: reference) }
                throw error
            }
            guard epoch == generation else { throw CancellationError() }
            if pending[reference]?.id == work.id {
                pending.removeValue(forKey: reference)
                cache[reference] = Cached(bytes: data, used: clock)
                while cache.values.reduce(0, { $0 + $1.bytes.count }) > maximumCachedBytes,
                      let oldest = cache.min(by: { $0.value.used < $1.value.used })?.key { cache.removeValue(forKey: oldest) }
            }
        }
        try Task.checkCancellation()
        guard epoch == generation else { throw CancellationError() }
        let token = UUID().uuidString
        transfers[token] = data
        return token
    }
    func offerText(_ text: String) -> String {
        let token = UUID().uuidString
        inputs[token] = Data(text.utf8)
        return token
    }
    func takeText(_ token: String) throws -> Data {
        guard let bytes = inputs.removeValue(forKey: token) else { throw FongMiSpiderSession.Failure.expired }
        return bytes
    }
    func discardText(_ token: String) { inputs.removeValue(forKey: token) }

    func bytes(for token: String) throws -> Data {
        guard let bytes = transfers[token] else { throw FongMiSpiderSession.Failure.expired }
        return bytes
    }
    func release(_ token: String) { transfers.removeValue(forKey: token) }
    func close() {
        epoch = UUID()
        pending.values.forEach { $0.task.cancel() }; pending.removeAll()
        cache.removeAll(); transfers.removeAll(); inputs.removeAll()
    }
    private static func download(_ reference: String, http: any HTTPClient) async throws -> Data {
        let parts = reference.components(separatedBy: ";md5;")
        guard parts.count <= 2, let url = URL(string: parts[0]),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
              url.user == nil, url.password == nil else { throw AppError.spider("源组件地址无效") }
        var expected = parts.count == 2 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if let checksum = URL(string: expected), ["http", "https"].contains(checksum.scheme ?? "") {
            let reply = try await http.send(HTTPRequest(url: checksum, timeout: 15,
                maximumResponseBytes: 1024, earlyResponseLimitBytes: 1024, maximumRedirects: 5, retryPolicy: .none))
            expected = String(decoding: reply.body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        expected = expected.lowercased()
        guard expected.isEmpty || expected.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil else {
            throw AppError.spider("源组件校验值无效")
        }
        let reply = try await http.send(HTTPRequest(url: url, timeout: 30,
            maximumResponseBytes: 64 * 1024 * 1024, earlyResponseLimitBytes: 64 * 1024 * 1024,
            maximumRedirects: 5, retryPolicy: .none))
        let data = reply.body
        guard reply.statusCode == 200, data.count >= 4, data.count <= 64 * 1024 * 1024,
              data.prefix(4) == Data([0x50, 0x4b, 0x03, 0x04]) else { throw AppError.spider("源组件内容无效") }
        let digest = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard expected.isEmpty || expected == digest else { throw AppError.spider("源组件校验失败") }
        return data
    }
}
