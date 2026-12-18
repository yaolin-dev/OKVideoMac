import Foundation
import XCTest
@testable import OKVideoCore

final class ConfigurationDepotTests: XCTestCase {
    private let root = URL(string: "https://fixture.invalid/root")!
    private let leaf = #"{"sites":[{"key":"chosen","name":"Chosen","type":1,"api":"./api"}]}"#

    func testListsWithoutLoadingChildrenAndLoadsOnlyTheExplicitChoice() async throws {
        let http = DepotHTTP([
            "/root": .init(body: #"{"urls":[{"name":"First","url":"./first"},{"name":"Second","url":"./second"}]}"#,
                final: URL(string: "https://cdn.invalid/depot/list.json")),
            "/depot/second": .init(body: leaf)])
        let loaded = try await ConfigurationLoader(httpClient: http).load(.remote(root)) { depot in
            let requests = await http.requests
            XCTAssertEqual(requests.map(\.url.path), ["/root"])
            XCTAssertEqual(depot.entries.map(\.name), ["First", "Second"])
            XCTAssertEqual(depot.entries[1].url?.absoluteString, "https://cdn.invalid/depot/second")
            return 1
        }
        let requests = await http.requests
        XCTAssertEqual(requests.map(\.url.path), ["/root", "/depot/second"])
        XCTAssertEqual(loaded.rawData, Data(leaf.utf8))
        XCTAssertEqual(loaded.source, .remote(URL(string: "https://cdn.invalid/depot/second")!))
        XCTAssertEqual(loaded.depotTrail.first?.parentURL, root)
        XCTAssertEqual(loaded.depotTrail.first?.childName, "Second")
        XCTAssertEqual(loaded.diagnostics.first?.path, "urls[1]")
    }
    func testFailedExplicitChildDoesNotFallThroughToAnotherChild() async throws {
        let http = DepotHTTP(["/root": .init(body: #"{"urls":[{"url":"/missing"},{"url":"/working"}]}"#),
            "/working": .init(body: leaf)])
        do { _ = try await ConfigurationLoader(httpClient: http).load(.remote(root)) { _ in 0 }; XCTFail("Missing child must fail") }
        catch { XCTAssertTrue(error.localizedDescription.contains("fixture missing")) }
        let requests = await http.requests
        XCTAssertEqual(requests.map(\.url.path), ["/root", "/missing"])
    }
    func testCancellationDuringChoiceRejectsLateSelectionBeforeChildFetch() async throws {
        let gate = DepotChoiceGate()
        let http = DepotHTTP(["/root": .init(body: #"{"urls":[{"url":"/working"}]}"#), "/working": .init(body: leaf)])
        let task = Task { try await ConfigurationLoader(httpClient: http).load(.remote(root)) { _ in await gate.choose() } }
        for _ in 0..<1000 { if await gate.waiting { break }; try await Task.sleep(nanoseconds: 1_000_000) }
        let waiting = await gate.waiting; XCTAssertTrue(waiting)
        task.cancel(); await gate.finish()
        do { _ = try await task.value; XCTFail("Cancelled selection accepted") } catch is CancellationError { }
        let requests = await http.requests; XCTAssertEqual(requests.map(\.url.path), ["/root"])
    }
    func testInvalidAndUnlistedChoicesCannotLoadLocalOrArbitraryResources() async throws {
        let entries = (0..<140).map { JSONValue.object(["url": .string("/child\($0)")]) }
        var values = entries; values[0] = .object(["url": .string("file:///private/secret")])
        let body = String(data: try JSONEncoder().encode(["urls": JSONValue.array(values)]), encoding: .utf8)!
        for chosen in [0, 128, -1] {
            let http = DepotHTTP(["/root": .init(body: body)])
            do {
                _ = try await ConfigurationLoader(httpClient: http).load(.remote(root)) { depot in
                    XCTAssertEqual(depot.entries.count, 128); XCTAssertEqual(depot.omittedEntryCount, 12)
                    XCTAssertNil(depot.entries[0].url); XCTAssertNotNil(depot.entries[0].issue)
                    return chosen
                }
                XCTFail("Invalid choice accepted")
            } catch { XCTAssertFalse(error.localizedDescription.contains("secret")) }
            let requests = await http.requests; XCTAssertEqual(requests.count, 1)
        }
    }
    func testNestedSelectionKeepsEachParentAndUnchangedLeafBytes() async throws {
        let http = DepotHTTP(["/root": .init(body: #"{"urls":[{"name":"Nested","url":"/nested"}]}"#),
            "/nested": .init(body: #"{"urls":[{"name":"Leaf","url":"/leaf"}]}"#), "/leaf": .init(body: leaf)])
        let loaded = try await ConfigurationLoader(httpClient: http).load(.remote(root)) { _ in 0 }
        XCTAssertEqual(loaded.depotTrail.map(\.childName), ["Nested", "Leaf"])
        XCTAssertEqual(loaded.depotTrail.map { $0.parentURL!.path }, ["/root", "/nested"])
        XCTAssertEqual(loaded.rawData, Data(leaf.utf8))
        XCTAssertEqual(try JSONDecoder().decode([ConfigurationDepotSelection].self,
            from: JSONEncoder().encode(loaded.depotTrail)), loaded.depotTrail)
    }
    func testExplicitSelectionStillBoundsCyclesAndDepth() async throws {
        let cycle = DepotHTTP(["/root": .init(body: #"{"urls":[{"url":"/root#again"}]}"#)])
        do { _ = try await ConfigurationLoader(httpClient: cycle).load(.remote(root)) { _ in 0 }; XCTFail("Cycle accepted") }
        catch { XCTAssertTrue(error.localizedDescription.contains("循环")) }
        let cycleRequests = await cycle.requests; XCTAssertEqual(cycleRequests.count, 1)
        var replies: [String: DepotHTTP.Reply] = [:]
        for i in 0..<8 { replies["/\(i)"] = .init(body: "{\"urls\":[{\"url\":\"/\(i+1)\"}]}") }
        let deep = DepotHTTP(replies)
        do { _ = try await ConfigurationLoader(httpClient: deep).load(.remote(URL(string: "https://fixture.invalid/0")!)) { _ in 0 }; XCTFail("Depth accepted") }
        catch { XCTAssertTrue(error.localizedDescription.contains("4 层")) }
        let deepRequests = await deep.requests; XCTAssertEqual(deepRequests.count, 5)
    }
    func testHumanChoiceDoesNotConsumeTheRemainingNetworkDeadline() async throws {
        let clock = DepotClock()
        let http = DepotHTTP(["/root": .init(body: #"{"urls":[{"url":"/leaf"}]}"#), "/leaf": .init(body: leaf)],
            onReply: { request in if request.url.path == "/root" { clock.set(4) } })
        let loaded = try await ConfigurationLoader(httpClient: http, uptime: { clock.value }).load(.remote(root)) { _ in
            clock.set(1004); return 0
        }
        XCTAssertEqual(loaded.configuration.sites.first?.key, "chosen")
        let requests = await http.requests; XCTAssertEqual(requests.last?.timeout, 20)
    }
}

private actor DepotHTTP: HTTPClient {
    struct Reply { let body: String; var final: URL? = nil }
    let replies: [String: Reply]
    let onReply: @Sendable (HTTPRequest) -> Void
    private(set) var requests: [HTTPRequest] = []
    init(_ replies: [String: Reply], onReply: @escaping @Sendable (HTTPRequest) -> Void = { _ in }) {
        self.replies = replies; self.onReply = onReply
    }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request); onReply(request)
        guard let reply = replies[request.url.path] else { throw AppError.network("fixture missing") }
        return .init(url: reply.final ?? request.url, statusCode: 200, headers: [:], body: Data(reply.body.utf8))
    }
}
private actor DepotChoiceGate {
    var waiting = false
    private var continuation: CheckedContinuation<Int, Never>?
    func choose() async -> Int { waiting = true; return await withCheckedContinuation { continuation = $0 } }
    func finish() { continuation?.resume(returning: 0); continuation = nil }
}
private final class DepotClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 0
    var value: TimeInterval { lock.lock(); defer { lock.unlock() }; return time }
    func set(_ value: TimeInterval) { lock.lock(); time = value; lock.unlock() }
}
