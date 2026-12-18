import Foundation
import OKVideoCore
import XCTest
@testable import OKVideoMac

final class FongMiSpiderSessionTests: XCTestCase {
    private let endpoint = URL(string: "http://127.0.0.1:29784")!
    private let descriptor = FongMiSpiderSession.Descriptor(api: "csp_ContractFixture", ext: "", jar: "https://example.invalid/runtime.jar")

    func testRejectsCredentialsRemoteHostsAndEndpointPaths() {
        for value in ["http://example.com:8080", "http://localhost:8080", "http://user@127.0.0.1:8080", "http://127.0.0.1:8080/other", "http://127.0.0.1:8080?key=value"] {
            XCTAssertThrowsError(try FongMiSpiderSession(endpoint: URL(string: value)!))
        }
    }

    func testLoadRunsOnceAndDecodesStructuredAndEmptyActionResults() async throws {
        let http = FongMiTransportFixture()
        let session = try FongMiSpiderSession(endpoint: endpoint, http: http, pollNanoseconds: 1_000_000)
        try await session.load(descriptor)
        try await session.load(descriptor)
        let value = try await session.call(method: "homeContent", arguments: [.bool(true)])
        XCTAssertEqual(value, .object(["list": .array([])]))
        let action = try await session.call(method: "action", arguments: [.string("setting")])
        XCTAssertEqual(action, .string(""))
        await session.close()
        let paths = await http.paths
        XCTAssertEqual(paths.filter { $0 == "POST /spider-api/load" }.count, 1)
        XCTAssertEqual(paths.filter { $0 == "DELETE /spider-api" }.count, 1)
    }

    func testUTF8KeywordsAndExtensionsSurviveUpstreamTextDecoding() async throws {
        let http = FongMiTextDecodingFixture()
        let session = try FongMiSpiderSession(endpoint: endpoint, http: http)
        let ext = #"{"label":"中文配置 🌏","path":"目录/影片"}"#
        try await session.load(.init(api: "csp_ContractFixture", ext: ext, jar: descriptor.jar))
        for keyword in ["中文验证｜今天是太阳雨", "Café 日本語 🎬", "引号\"与换行\n测试"] {
            let value = try await session.call(method: "searchContent", arguments: [.string(keyword), .bool(false)])
            XCTAssertEqual(value.objectValue?["keyword"], .string(keyword))
            XCTAssertEqual(value.objectValue?["ext"], .string(ext))
        }
        await session.close()
    }

    func testExpiredSessionIsClosedWithoutReplayingTheOperation() async throws {
        let http = FongMiTransportFixture(mode: .expired)
        let session = try FongMiSpiderSession(endpoint: endpoint, http: http)
        try await session.load(descriptor)
        do {
            _ = try await session.call(method: "action", arguments: [.string("setting")])
            XCTFail("Expired action must not succeed")
        } catch { XCTAssertEqual(error as? FongMiSpiderSession.Failure, .expired) }
        let paths = await http.paths
        XCTAssertEqual(paths.filter { $0 == "POST /spider-api/run" }.count, 1)
        XCTAssertTrue(paths.contains("DELETE /spider-api"))
    }

    func testTimeoutDisposesWorkerAndDoesNotReturnStaleOutput() async throws {
        let http = FongMiTransportFixture(mode: .running)
        let session = try FongMiSpiderSession(endpoint: endpoint, http: http,
            pollNanoseconds: 1_000_000, deadlineSeconds: 0.05)
        try await session.load(descriptor)
        do {
            _ = try await session.call(method: "homeContent", arguments: [.bool(true)])
            XCTFail("Running worker must time out")
        } catch { XCTAssertEqual(error as? FongMiSpiderSession.Failure, .timedOut) }
        let paths = await http.paths
        XCTAssertTrue(paths.contains("DELETE /spider-api"))
    }

    func testCancellationCancelsServerWorkerAndDeletesItsSession() async throws {
        let http = FongMiTransportFixture(mode: .running)
        let session = try FongMiSpiderSession(endpoint: endpoint, http: http, pollNanoseconds: 1_000_000)
        try await session.load(descriptor)
        let task = Task { try await session.call(method: "action", arguments: [.string("setting")]) }
        for _ in 0..<200 {
            if await http.paths.contains("POST /spider-api/run") { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled operation must not finish") }
        catch { XCTAssertTrue(error is CancellationError) }
        let paths = await http.paths
        XCTAssertTrue(paths.contains("DELETE /spider-api"))
        // DELETE closes the worker in upstream too; /cancel may race cleanup.
        XCTAssertEqual(paths.filter { $0 == "POST /spider-api/run" }.count, 1)
    }

    func testErrorPrefersNonemptyDetailAndNeverDisplaysBlankFailure() async throws {
        for mode in [FongMiTransportFixture.Mode.errorDetail, .emptyError] {
            let http = FongMiTransportFixture(mode: mode)
            let session = try FongMiSpiderSession(endpoint: endpoint, http: http)
            try await session.load(descriptor)
            do { _ = try await session.call(method: "homeContent", arguments: [.bool(true)]); XCTFail("Expected failure") }
            catch {
                let text = error.localizedDescription
                XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("："))
                if mode == .errorDetail { XCTAssertTrue(text.contains("Download already in progress")) }
            }
            await session.close()
        }
    }

    func testSubmittedTextIsSingleUseAndDiscardedOnClose() async throws {
        let store = FongMiComponentStore()
        let sample = "a=1; value=中文 +/%s=="
        let submitted = await store.offerText(sample)
        let bytes = try await store.takeText(submitted)
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), sample)
        do { _ = try await store.takeText(submitted); XCTFail("Input token was reused") }
        catch { XCTAssertEqual(error as? FongMiSpiderSession.Failure, .expired) }
        let abandoned = await store.offerText(sample)
        await store.close()
        do { _ = try await store.takeText(abandoned); XCTFail("Input outlived its engine") }
        catch { XCTAssertEqual(error as? FongMiSpiderSession.Failure, .expired) }
    }

    func testComponentTransfersCoalesceButReleaseIndependentlyAndReuseAfterSwitch() async throws {
        let http = ComponentTransportFixture()
        let store = FongMiComponentStore(http: http)
        let reference = "https://example.invalid/component.jar"
        let tokens = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<12 { group.addTask { try await store.acquire(reference) } }
            var values: [String] = []; for try await value in group { values.append(value) }; return values
        }
        XCTAssertEqual(Set(tokens).count, 12)
        let requests = await http.count; XCTAssertEqual(requests, 1)
        await store.release(tokens[0])
        do { _ = try await store.bytes(for: tokens[0]); XCTFail("Released route must expire") } catch {}
        let remaining = try await store.bytes(for: tokens[1]); XCTAssertEqual(remaining, ComponentTransportFixture.data)
        for token in tokens { await store.release(token) }
        let returned = try await store.acquire(reference)
        let after = await http.count; XCTAssertEqual(after, 1)
        let reused = try await store.bytes(for: returned); XCTAssertEqual(reused, remaining)
        await store.close()
        do { _ = try await store.bytes(for: returned); XCTFail("Closed routes must expire") } catch {}
    }

    func testComponentCacheRejectsBadChecksumsAndEvictionKeepsLiveTransfers() async throws {
        let http = ComponentTransportFixture(), reference = "https://example.invalid/component.jar"
        let store = FongMiComponentStore(http: http, maximumCachedBytes: 1)
        do { _ = try await store.acquire(reference + ";md5;" + String(repeating: "0", count: 32)); XCTFail("Checksum mismatch") } catch {}
        let first = try await store.acquire(reference)
        let second = try await store.acquire(reference)
        let count = await http.count; XCTAssertEqual(count, 3)
        let firstBytes = try await store.bytes(for: first), secondBytes = try await store.bytes(for: second)
        XCTAssertEqual(firstBytes, secondBytes)
        await store.close()
    }

    func testCancelledComponentWaiterDoesNotCancelSharedDownload() async throws {
        let http = ComponentTransportFixture(), store = FongMiComponentStore(http: http)
        let cancelled = Task { try await store.acquire("https://example.invalid/component.jar") }
        while await http.count == 0 { await Task.yield() }
        let surviving = Task { try await store.acquire("https://example.invalid/component.jar") }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("Cancelled waiter must not receive a route") } catch { XCTAssertTrue(error is CancellationError) }
        let token = try await surviving.value
        let bytes = try await store.bytes(for: token); XCTAssertEqual(bytes, ComponentTransportFixture.data)
        let count = await http.count; XCTAssertEqual(count, 1)
        await store.close()
    }

    func testArtifactProxyServesLargeBinaryWithoutChangingScriptLimit() async throws {
        let data = Data(repeating: 42, count: 9 * 1024 * 1024)
        let server = try QuickJSProxyServer(artifactHandler: { _ in data })
        defer { server.stop() }
        let url = try await server.start()
        let (body, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(body, data)
        XCTAssertThrowsError(try SpiderProxyResponse(.array([.integer(200), .string("text/plain"), .string(String(repeating: "x", count: data.count))])))
    }

    func testClosedSessionCannotCreateNewRemoteWork() async throws {
        let http = FongMiTransportFixture()
        let session = try FongMiSpiderSession(endpoint: endpoint, http: http)
        await session.close()
        do { try await session.load(descriptor); XCTFail("Closed session must reject work") }
        catch { XCTAssertEqual(error as? FongMiSpiderSession.Failure, .closed) }
        let paths = await http.paths
        XCTAssertTrue(paths.isEmpty)
    }
}

private actor FongMiTransportFixture: HTTPClient {
    enum Mode { case normal, expired, running, errorDetail, emptyError }
    private let mode: Mode
    private(set) var paths: [String] = []
    private var running = false
    init(mode: Mode = .normal) { self.mode = mode }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        paths.append(request.method.rawValue + " " + request.url.path)
        var status = 200
        var response: JSONValue = .object([:])
        if request.url.path == "/spider-api", request.method == .post {
            response = .object(["session": .string(UUID().uuidString)])
        } else if request.url.path.hasSuffix("/load") {
            response = .object(["state": .string("loaded"), "loaded": .bool(true)])
        } else if request.url.path.hasSuffix("/run") {
            if mode == .errorDetail || mode == .emptyError {
                response = .object(["state": .string("error"), "result": .string(""),
                    "error": .string(mode == .errorDetail ? "Download already in progress" : "  ")])
            } else if mode == .expired { status = 403 }
            else if mode == .running {
                running = true
                response = .object(["state": .string("running")])
            } else {
                let input = try JSONDecoder().decode([String: JSONValue].self, from: request.body!)
                let result = input["method"] == .string("action") ? "" : #"{"list":[]}"#
                response = .object(["state": .string("done"), "result": .string(result)])
            }
        } else if running, request.method == .get {
            response = .object(["state": .string("running")])
        }
        if !(200...299).contains(status) && !request.allowsNonSuccessfulStatus {
            throw HTTPClientError.statusCode(status)
        }
        return HTTPResponse(url: request.url, statusCode: status, headers: HTTPHeaders(), body: try JSONEncoder().encode(response))
    }
}

private actor ComponentTransportFixture: HTTPClient {
    static let data = Data([0x50, 0x4b, 0x03, 0x04, 1, 2, 3, 4])
    private(set) var count = 0
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        count += 1
        try await Task.sleep(nanoseconds: 40_000_000)
        return HTTPResponse(url: request.url, statusCode: 200, headers: HTTPHeaders(), body: Self.data)
    }
}

/// Model the upstream server's text decoding before it parses JSON. A direct
/// JSONDecoder on the original bytes would hide a missing HTTP charset.
private actor FongMiTextDecodingFixture: HTTPClient {
    private var ext: JSONValue = .null
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var input: [String: JSONValue] = [:]
        if let body = request.body {
            let text: String
            if request.headers["Content-Type"]?.lowercased().contains("charset=utf-8") == true {
                text = String(decoding: body, as: UTF8.self)
            } else {
                text = body.map { $0 < 128 ? String(UnicodeScalar($0)) : "�" }.joined()
            }
            input = try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
        }
        let response: JSONValue
        if request.url.path.hasSuffix("/load") {
            ext = input["ext"] ?? .null
            response = .object(["state": .string("loaded")])
        } else if request.url.path.hasSuffix("/run") {
            guard case .array(let args) = input["args"] else { throw FongMiSpiderSession.Failure.invalidResponse }
            let result = try JSONEncoder().encode(JSONValue.object(["keyword": args[0], "ext": ext]))
            response = .object(["state": .string("done"), "result": .string(String(decoding: result, as: UTF8.self))])
        } else { response = .object(["session": .string("00000000-0000-4000-8000-000000000001")]) }
        return HTTPResponse(url: request.url, statusCode: 200, headers: HTTPHeaders(), body: try JSONEncoder().encode(response))
    }
}
