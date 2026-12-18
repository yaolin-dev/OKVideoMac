import Darwin
import CryptoKit
import Foundation
import Network
import OKVideoCore

enum SpiderHTTPURL {
    static func parse(_ rawValue: String) -> URL? {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: value), isHTTP(url) {
            return url
        }
        guard let encoded = value.addingPercentEncoding(
            withAllowedCharacters: .urlFragmentAllowed
        ),
        let url = URL(string: encoded),
        isHTTP(url) else {
            return nil
        }
        return url
    }

    private static func isHTTP(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }
}

enum SpiderSourceURLCandidates {
    private static let rawGitHubPrefix = "https://raw.githubusercontent.com/"

    static func values(for url: URL) -> [URL] {
        let value = url.absoluteString
        var candidates = [url]
        if let range = value.range(of: rawGitHubPrefix),
           range.lowerBound != value.startIndex,
           let direct = SpiderHTTPURL.parse(String(value[range.lowerBound...])) {
            candidates.append(direct)
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.absoluteString).inserted }
    }
}

/// One loopback listener and unguessable route per runtime. No global "recent
/// Spider" routing; destruction closes both the listener and pending calls.
final class QuickJSProxyServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "OKVideoMac.QuickJSProxy")
    private let queueKey = DispatchSpecificKey<Bool>()
    private let route = "/" + UUID().uuidString + "/proxy"
    private struct Payload { let status: Int; let mime: String; let body: Data; let headers: [String: String] }
    private let handler: ([String: String]) async throws -> Payload
    private let reportFailure: (Error) -> Void
    private var connections: [UUID: NWConnection] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var stopped = false
    // Accessed only by the listener's serial queue.
    private var startCompleted = false

    convenience init(handler: @escaping ([String: String]) async throws -> JSONValue, reportFailure: @escaping (Error) -> Void) throws {
        try self.init(payloadHandler: { parameters in
            let value = try SpiderProxyResponse(await handler(parameters))
            return Payload(status: value.status, mime: value.mime, body: value.body, headers: value.headers)
        }, reportFailure: reportFailure)
    }

    /// Trusted host artifacts use bytes directly. Script proxy responses still
    /// pass through their original validator and 8 MiB limit above.
    convenience init(artifactHandler: @escaping ([String: String]) async throws -> Data) throws {
        try self.init(payloadHandler: { parameters in
            let data = try await artifactHandler(parameters)
            guard !data.isEmpty, data.count <= 64 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            return Payload(status: 200, mime: "application/java-archive", body: data, headers: [:])
        }, reportFailure: { _ in })
    }

    private init(payloadHandler: @escaping ([String: String]) async throws -> Payload, reportFailure: @escaping (Error) -> Void) throws {
        self.handler = payloadHandler
        self.reportFailure = reportFailure
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        queue.setSpecific(key: queueKey, value: true)
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.startCompleted else { return }
                switch state {
                case .ready:
                    guard let port = self.listener.port else { return }
                    self.startCompleted = true
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(port.rawValue)\(self.route)?do=js")!)
                case .failed(let error): self.startCompleted = true; continuation.resume(throwing: error)
                case .cancelled: self.startCompleted = true; continuation.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                if self?.startCompleted == false { self?.listener.cancel() }
            }
        }
    }

    func stop() {
        let close = {
            guard !self.stopped else { return }
            self.stopped = true; self.listener.cancel()
            self.tasks.values.forEach { $0.cancel() }; self.tasks.removeAll()
            self.connections.values.forEach { $0.cancel() }; self.connections.removeAll()
        }
        if DispatchQueue.getSpecific(key: queueKey) == true { close() } else { queue.sync(execute: close) }
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped, connections.count < 16 else { connection.cancel(); return }
        let id = UUID(); connections[id] = connection
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in self?.close(id) }
        read(connection, id: id, accumulated: Data())
    }

    private func close(_ id: UUID) {
        tasks.removeValue(forKey: id)?.cancel()
        connections.removeValue(forKey: id)?.cancel()
    }

    private func read(_ connection: NWConnection, id: UUID, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, done, error in
            guard let self else { connection.cancel(); return }
            var bytes = accumulated; if let data { bytes.append(data) }
            guard bytes.count <= 16 * 1024, error == nil else { self.close(id); return }
            guard let end = bytes.range(of: Data("\r\n\r\n".utf8)) else {
                if done { self.close(id) } else { self.read(connection, id: id, accumulated: bytes) }
                return
            }
            let lines = String(decoding: bytes[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let first = (lines.first ?? "").split(separator: " ")
            guard first.count == 3, ["GET", "HEAD"].contains(first[0]),
                  let url = URLComponents(string: "http://localhost" + first[1]), url.path == self.route else {
                self.send(connection, id: id, status: 404, headers: [:], body: Data()); return
            }
            var parameters: [String: String] = [:]
            for item in url.queryItems ?? [] { parameters[item.name] = item.value ?? "" }
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = String(line[..<colon])
                if ["range", "user-agent", "referer"].contains(name.lowercased()) {
                    headers[name] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                }
            }
            if let data = try? JSONEncoder().encode(headers) { parameters["headers"] = String(data: data, encoding: .utf8) }
            let head = first[0] == "HEAD"
            self.tasks[id] = Task { [weak self] in
                guard let self else { return }
                do {
                    let response = try await self.handler(parameters)
                    try Task.checkCancellation()
                    self.queue.async { [weak self] in
                        self?.send(connection, id: id, status: response.status,
                            headers: response.headers.merging(["Content-Type": response.mime, "Content-Length": String(response.body.count)]) { _, new in new },
                            body: head ? Data() : response.body)
                    }
                } catch {
                    self.reportFailure(error)
                    self.queue.async { [weak self] in self?.send(connection, id: id, status: 502, headers: [:], body: Data("Spider proxy failed".utf8)) }
                }
            }
        }
    }

    private func send(_ connection: NWConnection, id: UUID, status: Int, headers: [String: String], body: Data) {
        guard connections[id] != nil else { return }
        var headers = headers
        if headers["Content-Length"] == nil { headers["Content-Length"] = String(body.count) }
        headers["Connection"] = "close"
        var data = Data(("HTTP/1.1 \(status) Response\r\n" + headers.map { "\($0.key): \($0.value)\r\n" }.joined() + "\r\n").utf8)
        data.append(body)
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in self?.close(id) })
    }
}

private typealias NativeStringOut = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
private typealias NativeRequestCallback = @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafePointer<CChar>?,
    NativeStringOut
) -> UnsafeMutablePointer<CChar>?
private typealias NativeModuleCallback = @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafePointer<CChar>?,
    NativeStringOut
) -> UnsafeMutablePointer<CChar>?
private typealias NativeLogCallback = @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafePointer<CChar>?
) -> Void

private final class QuickJSLibrary {
    typealias Create = @convention(c) (
        Int,
        NativeRequestCallback?,
        NativeModuleCallback?,
        NativeLogCallback?,
        UnsafeMutableRawPointer?,
        NativeStringOut
    ) -> OpaquePointer?
    typealias Load = @convention(c) (
        OpaquePointer?,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?,
        UInt64,
        NativeStringOut
    ) -> Int32
    typealias Invoke = @convention(c) (
        OpaquePointer?,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?,
        UInt64,
        NativeStringOut
    ) -> UnsafeMutablePointer<CChar>?
    typealias Destroy = @convention(c) (OpaquePointer?) -> Void
    typealias FreeString = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void

    let create: Create
    let load: Load
    let invoke: Invoke
    let destroy: Destroy
    let freeString: FreeString

    private let handle: UnsafeMutableRawPointer

    init(url: URL) throws {
        guard let handle = dlopen(url.path, RTLD_NOW | RTLD_LOCAL) else {
            let message = dlerror().map { String(cString: $0) }
                ?? L10n.string("common.unknown-error", fallback: "Unknown error")
            throw AppError.spider(L10n.string("quickjs.load.failed", fallback: "Unable to load QuickJS: %@", message))
        }
        self.handle = handle
        do {
            create = try Self.symbol("okqjs_create", handle: handle)
            load = try Self.symbol("okqjs_load", handle: handle)
            invoke = try Self.symbol("okqjs_invoke", handle: handle)
            destroy = try Self.symbol("okqjs_destroy", handle: handle)
            freeString = try Self.symbol("okqjs_free_string", handle: handle)
        } catch {
            dlclose(handle)
            throw error
        }
    }

    deinit {
        dlclose(handle)
    }

    func takeString(_ pointer: UnsafeMutablePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        defer { freeString(pointer) }
        return String(cString: pointer)
    }

    private static func symbol<T>(
        _ name: String,
        handle: UnsafeMutableRawPointer
    ) throws -> T {
        guard let pointer = dlsym(handle, name) else {
            throw AppError.spider(L10n.string("quickjs.symbol.missing", fallback: "The QuickJS bridge is missing symbol %@.", name))
        }
        return unsafeBitCast(pointer, to: T.self)
    }
}

/// A separate realm parses provider source as a JSON string. Only the bundled
/// parser is evaluated; no provider code, imports or host callbacks run here.
actor JavaScriptSyntaxInspector {
    struct Report: Decodable, Sendable {
        let schema: Int
        let sourceType: String
        let imports: [String]
        let staticImports: [String]
        let dynamicImports: [String]
        let usesCatVod: Bool
        let computedImports: Bool
        let defaultExportKind: String?
    }

    private let library: QuickJSLibrary
    private let context: OpaquePointer

    init(libraryURL: URL, resourceDirectory: URL) throws {
        let library = try QuickJSLibrary(url: libraryURL)
        var error: UnsafeMutablePointer<CChar>?
        guard let context = library.create(192 * 1_024 * 1_024, nil, nil, nil, nil, &error) else {
            _ = library.takeString(error)
            throw AppError.spider("无法创建 JavaScript 语法检查器")
        }
        do {
            let parser = try String(contentsOf: resourceDirectory.appendingPathComponent("okvideo-acorn.js"), encoding: .utf8)
            let inspector = try String(contentsOf: resourceDirectory.appendingPathComponent("spider-syntax.js"), encoding: .utf8)
            let script = parser + "\n" + inspector
                + "\nglobalThis.spider={action:source=>OKVideoSyntax.inspect(source)};"
            let result = script.withCString { library.load(context, $0, "<bundled-syntax-inspector>", 5_000, &error) }
            guard result == 0 else {
                _ = library.takeString(error)
                throw AppError.spider("JavaScript 语法检查器加载失败")
            }
        } catch {
            library.destroy(context)
            throw error
        }
        self.library = library
        self.context = context
    }

    init(bundle: Bundle = .main) throws {
        let library = try QuickJSSpiderRuntimeFactory(bundle: bundle).libraryURL
        guard let parser = bundle.url(forResource: "okvideo-acorn", withExtension: "js")
            ?? bundle.url(forResource: "okvideo-acorn", withExtension: "js", subdirectory: "JavaScriptSyntax") else {
            throw AppError.spider("应用缺少 JavaScript 语法检查资源")
        }
        try self.init(libraryURL: library, resourceDirectory: parser.deletingLastPathComponent())
    }

    deinit { library.destroy(context) }

    func inspect(_ source: String) throws -> Report {
        try Task.checkCancellation()
        guard source.utf8.count <= 5 * 1_024 * 1_024 else {
            throw AppError.spider("JavaScript 脚本超过 5 MiB 限制")
        }
        let arguments = String(decoding: try JSONEncoder().encode([source]), as: UTF8.self)
        var error: UnsafeMutablePointer<CChar>?
        let result = arguments.withCString { library.invoke(context, "action", $0, 5_000, &error) }
        guard let json = library.takeString(result) else {
            // Do not include a source fragment, URL credentials or parser stack.
            _ = library.takeString(error)
            throw AppError.spider("JavaScript 语法检查失败或超过资源限制")
        }
        try Task.checkCancellation()
        let report = try JSONDecoder().decode(Report.self, from: Data(json.utf8))
        guard report.schema == 1 else { throw AppError.spider("JavaScript 语法检查版本不匹配") }
        return report
    }
}

private final class QuickJSHostBox {
    private static let upstreamCommit = "5fdff00a602dc56e8ba756174daef20edab024f2"

    private let siteKey: String
    private let host: SpiderHost
    private let lock = NSLock()
    private var sourceURL: URL?
    private var moduleCache: [String: String] = [:]
    private var proxyURL: URL?
    private static let storageLock = NSLock()

    func setProxyURL(_ url: URL?) { lock.lock(); proxyURL = url; lock.unlock() }

    init(siteKey: String, host: SpiderHost) {
        self.siteKey = siteKey
        self.host = host
        moduleCache = (host as? InspectedJavaScriptHost)?.sources ?? [:]
    }

    func log(_ message: String) {
        host.log(siteKey: siteKey, message: message)
    }

    func setSourceURL(_ sourceURL: URL?) {
        lock.lock()
        self.sourceURL = sourceURL
        lock.unlock()
    }

    func request(_ json: String) throws -> String {
        if let data = json.data(using: .utf8), let command = try? JSONDecoder().decode([String: JSONValue].self, from: data),
           let operation = command["__ok_op"]?.stringValue {
            let result: JSONValue
            if operation == "proxyURL" {
                lock.lock(); let proxyURL = proxyURL; lock.unlock()
                guard let proxyURL else { throw AppError.spider("JavaScript proxy 尚未启动") }
                result = .string(proxyURL.absoluteString)
            } else {
                lock.lock(); let source = sourceURL?.absoluteString ?? ""; lock.unlock()
                let scope = SHA256.hash(data: Data((siteKey + "|" + source).utf8)).map { String(format: "%02x", $0) }.joined()
                let key = (command["rule"]?.stringValue ?? "") + "\u{0}" + (command["key"]?.stringValue ?? "")
                guard key.utf8.count <= 1024 else { throw AppError.spider("Spider local key 过长") }
                Self.storageLock.lock(); defer { Self.storageLock.unlock() }
                let defaults = UserDefaults(suiteName: "com.okvideomac.spider-storage")!
                var values = defaults.dictionary(forKey: scope) as? [String: String] ?? [:]
                switch operation {
                case "local.get": result = .string(values[key] ?? "")
                case "local.set":
                    values[key] = command["value"]?.stringValue ?? ""
                    guard values.count <= 1024, try JSONEncoder().encode(values).count <= 1_024 * 1_024 else {
                        throw AppError.spider("Spider local 存储超过 1 MiB")
                    }
                    defaults.set(values, forKey: scope); result = .null
                case "local.delete": values.removeValue(forKey: key); defaults.set(values, forKey: scope); result = .null
                default: throw AppError.spider("未知 Spider 宿主操作")
                }
            }
            return String(data: try JSONEncoder().encode(result), encoding: .utf8)!
        }
        let request = try decodeRequest(json)
        lock.lock(); let ownedProxy = proxyURL; lock.unlock()
        if let ownedProxy, request.url.host == ownedProxy.host, request.url.port == ownedProxy.port {
            throw AppError.spider("Spider 不能在同步调用中请求自身代理，请返回 getProxy() 地址供播放器访问")
        }
        let response = try send(request)
        var object: [String: Any] = [
            "code": response.statusCode,
            "headers": response.headers.dictionary
        ]
        if let text = String(data: response.body, encoding: .utf8) {
            object["content"] = text
        } else {
            object["content"] = ""
            object["base64"] = response.body.base64EncodedString()
        }
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        guard let value = String(data: data, encoding: .utf8) else {
            throw AppError.spider(L10n.string("quickjs.response.encode.failed", fallback: "Unable to encode the Spider network response."))
        }
        return value
    }

    func module(named moduleName: String) throws -> String {
        lock.lock()
        if let cached = moduleCache[moduleName] {
            lock.unlock()
            return cached
        }
        let rootSourceURL = sourceURL
        lock.unlock()

        let candidates = try moduleCandidates(
            named: moduleName,
            rootSourceURL: rootSourceURL
        )
        var lastError: Error?
        for url in candidates {
            do {
                let response = try send(
                    SpiderNetworkRequest(url: url)
                )
                guard (200..<300).contains(response.statusCode) else {
                    throw AppError.spider(
                        L10n.string("quickjs.module.http-status", fallback: "Module %1$@ returned HTTP %2$lld.", moduleName, response.statusCode)
                    )
                }
                guard response.body.count <= 5 * 1_024 * 1_024 else {
                    throw AppError.spider(L10n.string("quickjs.module.too-large", fallback: "The Spider module exceeds 5 MiB."))
                }
                guard let source = String(data: response.body, encoding: .utf8) else {
                    throw AppError.spider(L10n.string("quickjs.module.not-utf8", fallback: "The Spider module is not UTF-8: %@", moduleName))
                }
                lock.lock()
                moduleCache[moduleName] = source
                lock.unlock()
                return source
            } catch {
                lastError = error
            }
        }
        throw lastError ?? AppError.spider(L10n.string("quickjs.module.load.failed", fallback: "Unable to load Spider module: %@", moduleName))
    }

    private func send(_ request: SpiderNetworkRequest) throws -> SpiderNetworkResponse {
        var lastError: Error?
        for url in SpiderSourceURLCandidates.values(for: request.url) {
            do {
                var candidate = request
                candidate.url = url
                return try sendOnce(candidate)
            } catch {
                lastError = error
            }
        }
        throw lastError ?? AppError.spider(L10n.string("quickjs.network.failed", fallback: "The Spider network request failed."))
    }

    private func sendOnce(
        _ request: SpiderNetworkRequest
    ) throws -> SpiderNetworkResponse {
        let semaphore = DispatchSemaphore(value: 0)
        let result = LockedSpiderResponse()
        Task.detached {
            do {
                result.set(.success(try await self.host.request(request)))
            } catch {
                result.set(.failure(error))
            }
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + 22) == .success else {
            throw AppError.spider(L10n.string("quickjs.network.timeout", fallback: "The Spider network bridge timed out."))
        }
        return try result.get().get()
    }

    private func moduleCandidates(
        named moduleName: String,
        rootSourceURL: URL?
    ) throws -> [URL] {
        if moduleName.hasPrefix("assets://") {
            let relativePath = String(moduleName.dropFirst("assets://".count))
            guard !relativePath.contains(".."),
                  relativePath.hasPrefix("js/lib/") else {
                throw AppError.spider(L10n.string("quickjs.resource.denied", fallback: "Access to Spider resource %@ is denied.", moduleName))
            }
            let upstream = "https://raw.githubusercontent.com/FongMi/TV/"
                + Self.upstreamCommit
                + "/quickjs/src/main/assets/"
                + relativePath
            var values: [URL] = []
            if let proxyPrefix = sourceProxyPrefix(rootSourceURL),
               let proxied = SpiderHTTPURL.parse(proxyPrefix + upstream) {
                values.append(proxied)
            }
            if let direct = SpiderHTTPURL.parse(upstream) {
                values.append(direct)
            }
            return values
        }
        guard let url = SpiderHTTPURL.parse(moduleName) else {
            throw AppError.spider(L10n.string("quickjs.module.scheme.invalid", fallback: "Spider modules must use HTTP/HTTPS: %@", moduleName))
        }
        return [url]
    }

    private func sourceProxyPrefix(_ sourceURL: URL?) -> String? {
        guard let value = sourceURL?.absoluteString,
              let range = value.range(of: "https://raw.githubusercontent.com/"),
              range.lowerBound != value.startIndex else {
            return nil
        }
        return String(value[..<range.lowerBound])
    }

    private func decodeRequest(_ json: String) throws -> SpiderNetworkRequest {
        guard let data = json.data(using: .utf8) else {
            throw AppError.spider(L10n.string("quickjs.request.not-utf8", fallback: "The Spider network request is not UTF-8."))
        }
        let value = try JSONSerialization.jsonObject(with: data)
        let rawURL: String
        var method: HTTPMethod = .get
        var headers: [String: String] = [:]
        var body: Data?

        if let string = value as? String {
            rawURL = string
        } else if let object = value as? [String: Any],
                  let url = object["url"] as? String {
            rawURL = url
            if let rawMethod = object["method"] as? String,
               let parsedMethod = HTTPMethod(rawValue: rawMethod.uppercased()) {
                method = parsedMethod
            }
            if let rawHeaders = object["headers"] as? [String: Any] {
                headers = rawHeaders.compactMapValues { $0 as? String }
            }
            if let rawBody = object["body"] as? String {
                body = Data(rawBody.utf8)
            } else if let rawBase64 = object["bodyBase64"] as? String {
                body = Data(base64Encoded: rawBase64)
            } else if let dataObject = object["data"],
                      JSONSerialization.isValidJSONObject(dataObject) {
                body = try JSONSerialization.data(
                    withJSONObject: dataObject,
                    options: [.sortedKeys, .withoutEscapingSlashes]
                )
            }
        } else {
            throw AppError.spider(L10n.string("quickjs.request.invalid", fallback: "Spider request parameters must be a URL string or object."))
        }

        guard let url = SpiderHTTPURL.parse(rawURL) else {
            throw AppError.spider(L10n.string("quickjs.request.scheme.invalid", fallback: "The Spider network bridge only allows HTTP/HTTPS."))
        }
        return SpiderNetworkRequest(
            url: url,
            method: method,
            headers: HTTPHeaders(headers),
            body: body
        )
    }
}

private final class LockedSpiderResponse {
    private let lock = NSLock()
    private var value: Result<SpiderNetworkResponse, Error>?

    func set(_ value: Result<SpiderNetworkResponse, Error>) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func get() throws -> Result<SpiderNetworkResponse, Error> {
        lock.lock()
        defer { lock.unlock() }
        guard let value else {
            throw AppError.spider(L10n.string("quickjs.network.no-result", fallback: "The Spider network bridge returned no result."))
        }
        return value
    }
}

private let quickJSRequestCallback: NativeRequestCallback = {
    opaque,
    rawJSON,
    errorOut in
    guard let opaque, let rawJSON else {
        errorOut?.pointee = mallocCString(L10n.string("quickjs.callback.request-missing", fallback: "Spider network callback parameters are missing."))
        return nil
    }
    let box = Unmanaged<QuickJSHostBox>.fromOpaque(opaque).takeUnretainedValue()
    do {
        return mallocCString(try box.request(String(cString: rawJSON)))
    } catch {
        errorOut?.pointee = mallocCString(error.localizedDescription)
        return nil
    }
}

private let quickJSModuleCallback: NativeModuleCallback = {
    opaque,
    rawModuleName,
    errorOut in
    guard let opaque, let rawModuleName else {
        errorOut?.pointee = mallocCString(L10n.string("quickjs.callback.module-missing", fallback: "Spider module callback parameters are missing."))
        return nil
    }
    let box = Unmanaged<QuickJSHostBox>.fromOpaque(opaque).takeUnretainedValue()
    do {
        return mallocCString(
            try box.module(named: String(cString: rawModuleName))
        )
    } catch {
        errorOut?.pointee = mallocCString(error.localizedDescription)
        return nil
    }
}

private let quickJSLogCallback: NativeLogCallback = { opaque, rawMessage in
    guard let opaque, let rawMessage else { return }
    let box = Unmanaged<QuickJSHostBox>.fromOpaque(opaque).takeUnretainedValue()
    box.log(String(cString: rawMessage))
}

private func mallocCString(_ value: String) -> UnsafeMutablePointer<CChar>? {
    let bytes = Array(value.utf8CString)
    guard let raw = malloc(bytes.count) else { return nil }
    let pointer = raw.assumingMemoryBound(to: CChar.self)
    bytes.withUnsafeBufferPointer { buffer in
        if let baseAddress = buffer.baseAddress {
            pointer.initialize(from: baseAddress, count: buffer.count)
        }
    }
    return pointer
}

final actor QuickJSSpiderRuntime: SpiderRuntime {
    nonisolated let siteKey: String
    nonisolated let limits: SpiderRuntimeLimits

    private let library: QuickJSLibrary
    private let hostBox: QuickJSHostBox
    private var runtime: OpaquePointer?
    private var proxyServer: QuickJSProxyServer?

    init(
        siteKey: String,
        limits: SpiderRuntimeLimits,
        host: SpiderHost,
        libraryURL: URL
    ) throws {
        self.siteKey = siteKey
        self.limits = limits
        library = try QuickJSLibrary(url: libraryURL)
        hostBox = QuickJSHostBox(siteKey: siteKey, host: host)
    }

    deinit {
        proxyServer?.stop()
        if let runtime {
            library.destroy(runtime)
        }
    }

    func load(script: String, sourceURL: URL?) async throws {
        await destroy()
        try Task.checkCancellation()
        var errorPointer: UnsafeMutablePointer<CChar>?
        hostBox.setSourceURL(sourceURL)
        let server = try QuickJSProxyServer(handler: { [weak self] parameters in
            guard let self else { throw AppError.cancelled }
            return try await self.invoke(.init(method: .proxy, arguments: [.object(parameters.mapValues(JSONValue.string))]))
        }, reportFailure: { [hostBox] error in hostBox.log("proxy: " + LogRedactor.text(error.localizedDescription)) })
        proxyServer = server
        var succeeded = false
        defer { if !succeeded { server.stop(); proxyServer = nil; hostBox.setProxyURL(nil) } }
        hostBox.setProxyURL(try await server.start())
        try Task.checkCancellation()
        let hostOpaque = Unmanaged.passUnretained(hostBox).toOpaque()
        guard let created = library.create(
            limits.maximumMemoryBytes,
            quickJSRequestCallback,
            quickJSModuleCallback,
            quickJSLogCallback,
            hostOpaque,
            &errorPointer
        ) else {
            throw AppError.spider(
                library.takeString(errorPointer)
                    ?? L10n.string("quickjs.runtime.create.failed", fallback: "Unable to create the QuickJS Runtime.")
            )
        }
        runtime = created

        let timeout = UInt64(limits.executionTimeout * 1_000)
        let result = script.withCString { scriptPointer in
            (sourceURL?.absoluteString ?? "<spider>").withCString { sourcePointer in
                library.load(
                    created,
                    scriptPointer,
                    sourcePointer,
                    timeout,
                    &errorPointer
                )
            }
        }
        guard result == 0 else {
            library.destroy(created)
            runtime = nil
            throw AppError.spider(
                library.takeString(errorPointer)
                    ?? L10n.string("quickjs.script.load.failed", fallback: "The QuickJS script failed to load.")
            )
        }
        succeeded = true
    }

    func invoke(_ invocation: SpiderInvocation) async throws -> JSONValue {
        try Task.checkCancellation()
        guard let runtime else {
            throw AppError.spider(L10n.string("quickjs.runtime.script-not-loaded", fallback: "The QuickJS Runtime has not loaded a script."))
        }
        let arguments = try JSONEncoder().encode(invocation.arguments)
        guard let argumentsJSON = String(data: arguments, encoding: .utf8) else {
            throw AppError.spider(L10n.string("quickjs.arguments.encode.failed", fallback: "Unable to encode Spider invocation arguments."))
        }

        var errorPointer: UnsafeMutablePointer<CChar>?
        let resultPointer = invocation.method.rawValue.withCString { methodPointer in
            argumentsJSON.withCString { argumentsPointer in
                library.invoke(
                    runtime,
                    methodPointer,
                    argumentsPointer,
                    UInt64(limits.executionTimeout * 1_000),
                    &errorPointer
                )
            }
        }
        guard let resultText = library.takeString(resultPointer) else {
            throw AppError.spider(
                library.takeString(errorPointer)
                    ?? L10n.string("quickjs.invoke.failed", fallback: "The QuickJS method call failed.")
            )
        }
        guard let data = resultText.data(using: .utf8) else {
            throw AppError.spider(L10n.string("quickjs.result.not-utf8", fallback: "The QuickJS result is not UTF-8."))
        }
        do {
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw AppError.spider(L10n.string("quickjs.result.not-json", fallback: "The QuickJS result is not JSON: %@", error.localizedDescription))
        }
    }

    func destroy() async {
        proxyServer?.stop(); proxyServer = nil; hostBox.setProxyURL(nil)
        if let runtime {
            library.destroy(runtime)
            self.runtime = nil
        }
    }
}

struct QuickJSSpiderRuntimeFactory: SpiderRuntimeFactory {
    let libraryURL: URL

    init(bundle: Bundle = .main) throws {
        guard let frameworks = bundle.privateFrameworksURL else {
            throw AppError.spider(L10n.string("quickjs.frameworks.missing", fallback: "The app bundle has no Frameworks folder."))
        }
        let candidate = frameworks.appendingPathComponent("libOKQuickJS.dylib")
        guard FileManager.default.fileExists(atPath: candidate.path) else {
            throw AppError.spider(L10n.string("quickjs.library.missing", fallback: "The app bundle is missing libOKQuickJS.dylib."))
        }
        libraryURL = candidate
    }

    func makeRuntime(
        siteKey: String,
        limits: SpiderRuntimeLimits,
        host: SpiderHost
    ) throws -> SpiderRuntime {
        try QuickJSSpiderRuntime(
            siteKey: siteKey,
            limits: limits,
            host: host,
            libraryURL: libraryURL
        )
    }
}

// Parse only. Provider input is delivered as a JSON argument to bundled Acorn
// in a fresh, callback-free QuickJS context. Never evaluate loaders or config.
enum NodeStaticSyntax {
    private static let inspector = #"""
    globalThis.spider = { action(source, mode) {
      const ast = acorn.parse(source, {ecmaVersion: 2022, sourceType: 'module'});
      const body = ast.body;
      const id = (e, n) => e?.type === 'Identifier' && e.name === n;
      const member = (e, o, k) => e?.type === 'MemberExpression' && !e.computed &&
        id(e.object, o) && id(e.property, k);
      const declarations = body.filter(n => n.type === 'VariableDeclaration').flatMap(n => n.declarations);
      const expressions = body.filter(n => n.type === 'ExpressionStatement').map(n => n.expression);
      const assignments = expressions.filter(n => n.type === 'AssignmentExpression' &&
        (member(n.left, 'module', 'exports') || member(n.left, 'exports', 'default')));
      function one(items) {
        if (items.length !== 1) throw Error('ambiguous');
        return items[0];
      }
      if (mode === 'configuration') {
        const defaults = body.filter(n => n.type === 'ExportDefaultDeclaration');
        const values = declarations.filter(n => id(n.id, 'index_config_default'));
        let value;
        if (assignments.length) {
          const assignment = one(assignments);
          if (assignment.operator !== '=' || defaults.length) throw Error('export');
          value = assignment.right;
          if (value.type === 'CallExpression' && id(value.callee,'__toCommonJS')) {
            // esbuild emits the getter and CommonJS facade before the data.
            const alias = one(value.arguments);
            if (!member(assignment.left,'module','exports') || alias.type !== 'Identifier') throw Error('alias');
            const table = one(declarations.filter(d => id(d.id,alias.name)));
            const getter = one(expressions.filter(e => e.type === 'CallExpression' &&
              id(e.callee,'__export') && id(e.arguments[0],alias.name)));
            if (table.init?.type !== 'ObjectExpression' || table.init.properties.length ||
                getter.arguments.length !== 2 || getter.arguments[1].type !== 'ObjectExpression')
              throw Error('table');
            const prop = one(getter.arguments[1].properties);
            if (prop.computed || !id(prop.key,'default') || prop.value.type !== 'ArrowFunctionExpression' ||
                prop.value.async || prop.value.params.length || !id(prop.value.body,'index_config_default'))
              throw Error('getter');
            value = one(values).init;
          }
        } else if (defaults.length) {
          value = one(defaults).declaration;
        } else {
          value = one(values).init;
        }
        if (value?.type !== 'ObjectExpression') throw Error('not a literal');
        return { literal: source.slice(value.start, value.end) };
      }

      // A lone mention of the host API does not identify an executable.
      // Recognize a forwarding lifecycle and a literal, checksummed target.
      const assignment = one(assignments);
      if (assignment.operator !== '=' || !member(assignment.left,'module','exports') ||
          assignment.right.type !== 'ObjectExpression') throw Error('exports');
      const props = assignment.right.properties;
      const fn = name => one(body.filter(n => n.type === 'FunctionDeclaration' && id(n.id,name)));
      function lifecycle(name) {
        const p = one(props.filter(p => !p.computed && id(p.key,name)));
        if (p.value?.type !== 'Identifier') throw Error('function');
        return fn(p.value.name);
      }
      const start = lifecycle('start');
      lifecycle('stop');
      const statements = start.body.body;
      const local = one(statements.filter(s => s.type === 'VariableDeclaration')
        .flatMap(s => s.declarations).filter(d => d.init?.type === 'AwaitExpression'));
      const call = one(statements.filter(s => s.type === 'ReturnStatement')).argument;
      if (start.params.length !== 1 || start.params[0].type !== 'Identifier' ||
          local.id.type !== 'Identifier' || call?.type !== 'CallExpression' ||
          !member(call.callee, local.id.name, 'start') || !id(one(call.arguments),start.params[0].name))
        throw Error('forwarder');
      const load = local.init.argument;
      if (load.type !== 'CallExpression' || load.callee.type !== 'Identifier') throw Error('loader');
      const loader = fn(load.callee.name);
      const pending = [loader.body];
      let requiresFile = false;
      const references = new Set();
      while (pending.length) {
        const n = pending.pop();
        if (n.type === 'CallExpression' && id(n.callee,'require') && n.arguments.length === 1 &&
            n.arguments[0].type === 'Identifier') requiresFile = true;
        if (n.type === 'Identifier') references.add(n.name);
        for (const child of Object.values(n)) {
          if (Array.isArray(child)) {
            for (const item of child) if (item?.type) pending.push(item);
          } else if (child?.type) pending.push(child);
        }
      }
      function hostGuard(e) {
        if (e?.type === 'LogicalExpression') return hostGuard(e.left) || hostGuard(e.right);
        return e?.type === 'BinaryExpression' && ['!==','!='].includes(e.operator) &&
          e.left.operator === 'typeof' && member(e.left.argument,'globalThis','catServerFactory') &&
          e.right.type === 'Literal' && e.right.value === 'function';
      }
      if (!requiresFile || !declarations.some(d => hostGuard(d.init))) throw Error('guard');
      const artifact = one(body.filter(n => n.type === 'VariableDeclaration' && n.kind === 'const')
        .flatMap(n => n.declarations).filter(d => references.has(d.id.name) &&
        d.init?.type === 'ObjectExpression' && d.init.properties.some(p => id(p.key,'md5'))));
      const result = Object.create(null);
      for (const p of artifact.init.properties) {
        if (p.type !== 'Property' || p.computed || p.kind !== 'init' || p.key.type !== 'Identifier' ||
            !['url','md5','size','sha256','threads'].includes(p.key.name) ||
            p.value.type !== 'Literal' || p.key.name in result) throw Error('descriptor');
        result[p.key.name] = p.value.value;
      }
      return result;
    }};
    """#

    static func parse<T: Decodable>(_ type: T.Type, source: String, mode: String) throws -> T {
        let invalid = NodeBundleRuntimeError.unsupportedHostContract
        let bundle = Bundle.main
        guard source.utf8.count <= 2 * 1024 * 1024,
              let resource = bundle.url(forResource: "okvideo-acorn", withExtension: "js")
                ?? bundle.url(forResource: "okvideo-acorn", withExtension: "js", subdirectory: "JavaScriptSyntax")
        else { throw invalid }
        let library = try QuickJSLibrary(url: QuickJSSpiderRuntimeFactory(bundle: bundle).libraryURL)
        let parser = try String(contentsOf: resource, encoding: .utf8)
        var error: UnsafeMutablePointer<CChar>?
        guard let context = library.create(128 * 1024 * 1024, nil, nil, nil, nil, &error) else {
            _ = library.takeString(error)
            throw invalid
        }
        defer { library.destroy(context) }
        let code = parser + "\n" + inspector
        guard code.withCString({ library.load(context, $0, "<static-node-parser>", 5000, &error) }) == 0 else {
            _ = library.takeString(error)
            throw invalid
        }
        let args = String(decoding: try JSONEncoder().encode([source, mode]), as: UTF8.self)
        let ptr = args.withCString { library.invoke(context, "action", $0, 5000, &error) }
        guard let json = library.takeString(ptr) else {
            _ = library.takeString(error)
            throw invalid
        }
        return try JSONDecoder().decode(type, from: Data(json.utf8))
    }
}
