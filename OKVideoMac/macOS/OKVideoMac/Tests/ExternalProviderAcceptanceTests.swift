import Foundation
import OKVideoCore
import XCTest
@testable import OKVideoMac

/// Explicit opt-in inputs stay outside source archives. No real source is
/// required by, or silently contacted from, the normal regression suite.
final class ExternalProviderAcceptanceTests: XCTestCase {
    func testExternalFongMiEngineWhenConfigured() async throws {
        guard let path = ProcessInfo.processInfo.environment["OKVIDEO_FONGMI_ENGINE_ACCEPTANCE_INPUT"] else {
            throw XCTSkip("External owned engine input not supplied")
        }
        let input = try JSONDecoder().decode([String: JSONValue].self,
            from: Data(contentsOf: URL(fileURLWithPath: path)))
        let executable = try XCTUnwrap(input["adb"]?.stringValue)
        let serial = try XCTUnwrap(input["serial"]?.stringValue)
        let avd = try XCTUnwrap(input["avd"]?.stringValue)
        let user = Int(try XCTUnwrap(input["user"]?.stringValue))!
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("runtime-download")
        let runtime = FongMiCompanionRuntime(prepare: { .init(generation: "external-owned", directory: directory) },
            command: { generation, arguments, timeout in
                guard generation == "external-owned" else { throw CancellationError() }
                let observed = try Self.runADB(executable, arguments: ["-s", serial, "shell", "getprop", "ro.boot.qemu.avd_name"], timeout: 5)
                guard observed.trimmingCharacters(in: .whitespacesAndNewlines) == avd else { throw CancellationError() }
                return try Self.runADB(executable, arguments: ["-s", serial] + arguments, timeout: timeout)
            }, androidUser: user)
        let engine = FongMiCompanionEngine(runtime: runtime,
            adapterFile: URL(fileURLWithPath: try XCTUnwrap(input["adapter"]?.stringValue)))
        let descriptor = FongMiSpiderSession.Descriptor(api: try XCTUnwrap(input["api"]?.stringValue),
            ext: input["ext"]?.stringValue ?? "", jar: try XCTUnwrap(input["jar"]?.stringValue))
        do {
            let home = try await engine.call(owner: "external-config", descriptor: descriptor, method: "home", arguments: [.bool(true)])
            guard case .array(let categories) = home.objectValue?["class"] else { return XCTFail("Missing configuration categories") }
            XCTAssertFalse(categories.isEmpty)
            for category in categories {
                let id = try XCTUnwrap(category.objectValue?["type_id"]?.stringValue)
                let value = try await engine.call(owner: "external-config", descriptor: descriptor, method: "category",
                    arguments: [.string(id), .string("1"), .bool(true), .object([:])])
                guard case .array(let items) = value.objectValue?["list"] else { return XCTFail("Missing category items") }
                XCTAssertFalse(items.isEmpty)
            }
            if let toggle = input["toggle"]?.objectValue, let category = toggle["category"]?.stringValue,
               let action = toggle["action"]?.stringValue, let choices = toggle["choices"]?.acceptanceArray {
                let args: [JSONValue] = [.string(category), .string("1"), .bool(true), .object([:])]
                func remark() async throws -> String {
                    let value = try await engine.call(owner: "external-config", descriptor: descriptor, method: "category", arguments: args)
                    let matching = value.objectValue?["list"]?.acceptanceArray?.compactMap(\.objectValue).filter { $0["action"]?.stringValue == action } ?? []
                    XCTAssertEqual(matching.count, 1)
                    return try XCTUnwrap(matching.first?["vod_remarks"]?.stringValue)
                }
                let before = try await remark()
                let original = try XCTUnwrap(choices.first { $0.objectValue?["state"]?.stringValue == before })
                let changed = try XCTUnwrap(choices.first { $0.objectValue?["state"]?.stringValue != before })
                let endpoint = try await runtime.ensureReady(), ui = FongMiCompanionUI(runtime: runtime)
                func select(_ choice: JSONValue) async throws {
                    try await engine.prepare(owner: "external-config", descriptor: descriptor)
                    let request = try await ui.prepare(id: UUID(), owner: "external-config", configurationID: "test", siteKey: "test", kind: .configuration, endpoint: endpoint)
                    let worker = Task { try await engine.call(owner: "external-config", descriptor: descriptor, method: "action", arguments: [.string(action)]) }
                    try await ui.attach(request, worker: worker)
                    var visible = false
                    for _ in 0..<400 {
                        let state = try await ui.snapshot(request.id)
                        if state.isProviderUIPrompt { visible = true; break }
                        try await Task.sleep(nanoseconds: 150_000_000)
                    }
                    guard visible else { throw AppError.spider("Expected configuration choice window did not appear") }
                    do { _ = try await ui.confirm(request.id); XCTFail("An open choice window is not a saved configuration") } catch {}
                    guard let point = choice.objectValue?["tap"]?.acceptanceArray, point.count == 2,
                          case .integer(let x) = point[0], case .integer(let y) = point[1] else { throw FongMiSpiderSession.Failure.invalidResponse }
                    _ = try await runtime.adb(endpoint, arguments: ["shell", "input", "tap", String(x), String(y)])
                    try await Task.sleep(nanoseconds: 400_000_000)
                    let state = try await ui.confirm(request.id)
                    XCTAssertEqual(state.userConfirmed, true); XCTAssertEqual(state.terminal, true)
                    let terminal = try await ui.completion(request.id); XCTAssertEqual(terminal.outcome, .succeeded)
                    await engine.finishInteraction("external-config")
                    let actual = try await remark(); XCTAssertEqual(actual, choice.objectValue?["state"]?.stringValue)
                }
                do {
                    try await select(changed); try await select(original)
                    let restored = try await remark(); XCTAssertEqual(restored, before)
                    await ui.close()
                } catch {
                    await ui.close()
                    // Evidence remains in the explicit input directory; a
                    // failed configuration run must never silently pass.
                    throw error
                }
            }
            // Exceed the resident-session limit, then return to the original
            // configuration without re-downloading its immutable component.
            for index in 0..<8 {
                let value = try await engine.call(owner: "switch-\(index)", descriptor: descriptor, method: "home", arguments: [.bool(true)])
                XCTAssertFalse(value.objectValue?["class"]?.acceptanceArray?.isEmpty ?? true)
            }
            for category in categories {
                let id = try XCTUnwrap(category.objectValue?["type_id"]?.stringValue)
                let value = try await engine.call(owner: "external-config", descriptor: descriptor, method: "category",
                    arguments: [.string(id), .string("1"), .bool(true), .object([:])])
                XCTAssertFalse(value.objectValue?["list"]?.acceptanceArray?.isEmpty ?? true)
            }
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<5 {
                    group.addTask {
                        let value = try await engine.call(owner: "parallel-\(index)", descriptor: descriptor, method: "home", arguments: [.bool(true)])
                        XCTAssertFalse(value.objectValue?["class"]?.acceptanceArray?.isEmpty ?? true)
                    }
                }
                try await group.waitForAll()
            }
            if let sites = input["searchSites"]?.acceptanceArray, let keyword = input["keyword"]?.stringValue {
                var results: [JSONValue] = []
                for offset in stride(from: 0, to: sites.count, by: 5) {
                    let batch = sites[offset..<min(sites.count, offset + 5)]
                    let values = await withTaskGroup(of: JSONValue.self) { group in
                        for (index, site) in batch.enumerated() {
                            group.addTask {
                                let number = offset + index
                                do {
                                    let object = site.objectValue ?? [:]
                                    let descriptor = FongMiSpiderSession.Descriptor(api: object["api"]?.stringValue ?? "", ext: object["ext"]?.stringValue ?? "", jar: object["jar"]?.stringValue ?? "")
                                    let value = try await engine.call(owner: "search-\(number)", descriptor: descriptor, method: "search", arguments: [.string(keyword), .bool(false)])
                                    let items = value.objectValue?["list"]?.acceptanceArray ?? []
                                    let matching = items.filter { $0.objectValue?["vod_name"]?.stringValue?.localizedCaseInsensitiveContains(keyword) == true }.count
                                    return .object(["index": .integer(Int64(number)), "count": .integer(Int64(items.count)),
                                                    "matching": .integer(Int64(matching)), "state": .string("done")])
                                } catch { return .object(["index": .integer(Int64(number)), "count": .integer(0), "state": .string(error.localizedDescription)]) }
                            }
                        }
                        var values: [JSONValue] = []; for await value in group { values.append(value) }; return values
                    }
                    results += values
                }
                let output = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("engine-search-results.json")
                try JSONEncoder().encode(results).write(to: output)
                XCTAssertGreaterThan(results.filter { if case .integer(let count) = $0.objectValue?["matching"] { return count > 0 }; return false }.count, 1)
            }
            await engine.close()
        } catch { await engine.close(); throw error }
    }

    func testExternalFongMiRuntimeWhenConfigured() async throws {
        guard let path = ProcessInfo.processInfo.environment["OKVIDEO_FONGMI_RUNTIME_ACCEPTANCE_INPUT"] else {
            throw XCTSkip("External owned runtime input not supplied")
        }
        let input = try JSONDecoder().decode([String: JSONValue].self,
            from: Data(contentsOf: URL(fileURLWithPath: path)))
        let executable = try XCTUnwrap(input["adb"]?.stringValue)
        let serial = try XCTUnwrap(input["serial"]?.stringValue)
        let avd = try XCTUnwrap(input["avd"]?.stringValue)
        let user = Int(try XCTUnwrap(input["user"]?.stringValue))!
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("runtime-download")
        let runtime = FongMiCompanionRuntime(prepare: { .init(generation: "external-owned", directory: directory) },
            command: { generation, arguments, timeout in
                guard generation == "external-owned" else { throw CancellationError() }
                let observed = try Self.runADB(executable, arguments: ["-s", serial, "emu", "avd", "name"], timeout: 5)
                guard observed.components(separatedBy: .newlines).first == avd else { throw CancellationError() }
                return try Self.runADB(executable, arguments: ["-s", serial] + arguments, timeout: timeout)
            }, androidUser: user)
        do {
            let endpoint = try await runtime.ensureReady()
            XCTAssertTrue((9978..<9999).contains(endpoint.guestPort))
            let again = try await runtime.ensureReady()
            XCTAssertEqual(again, endpoint)
            let client = try FongMiSpiderSession(endpoint: endpoint.url)
            try await client.load(.init(api: try XCTUnwrap(input["api"]?.stringValue),
                ext: input["ext"]?.stringValue ?? "", jar: try XCTUnwrap(input["jar"]?.stringValue)))
            let home = try await client.call(method: "homeContent", arguments: [.bool(true)])
            if case .array(let categories) = home.objectValue?["class"] {
                XCTAssertFalse(categories.isEmpty)
            } else { XCTFail("Missing categories") }
            await client.close()
            await runtime.invalidate()
        } catch { await runtime.invalidate(); throw error }
    }

    func testExternalFongMiConfigurationSaveWhenConfigured() async throws {
        guard let path = ProcessInfo.processInfo.environment["OKVIDEO_FONGMI_UI_ACCEPTANCE_INPUT"] else {
            throw XCTSkip("External owned configuration input not supplied")
        }
        let input = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let executable = try XCTUnwrap(input["adb"]?.stringValue), serial = try XCTUnwrap(input["serial"]?.stringValue)
        let avd = try XCTUnwrap(input["avd"]?.stringValue), user = Int(try XCTUnwrap(input["user"]?.stringValue))!
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("runtime-download")
        let runtime = FongMiCompanionRuntime(prepare: { .init(generation: "external-owned", directory: directory) }, command: { generation, args, timeout in
            guard generation == "external-owned" else { throw CancellationError() }
            let actual = try Self.runADB(executable, arguments: ["-s", serial, "shell", "getprop", "ro.boot.qemu.avd_name"], timeout: 5)
            guard actual.trimmingCharacters(in: .whitespacesAndNewlines) == avd else { throw CancellationError() }
            return try Self.runADB(executable, arguments: ["-s", serial] + args, timeout: timeout)
        }, androidUser: user)
        let engine = FongMiCompanionEngine(runtime: runtime,
            adapterFile: URL(fileURLWithPath: try XCTUnwrap(input["adapter"]?.stringValue)))
        let ui = FongMiCompanionUI(runtime: runtime)
        let descriptor = FongMiSpiderSession.Descriptor(api: try XCTUnwrap(input["api"]?.stringValue),
            ext: input["ext"]?.stringValue ?? "", jar: try XCTUnwrap(input["jar"]?.stringValue))
        let reader = try XCTUnwrap(input["reader"]?.objectValue)
        let readDescriptor = FongMiSpiderSession.Descriptor(api: try XCTUnwrap(reader["api"]?.stringValue),
            ext: reader["ext"]?.stringValue ?? "", jar: try XCTUnwrap(reader["jar"]?.stringValue))
        func readCount() async throws -> Int {
            await engine.release("reader")
            let value = try await engine.call(owner: "reader", descriptor: readDescriptor, method: "home", arguments: [.bool(true)])
            guard case .array(let classes) = value.objectValue?["class"] else { throw FongMiSpiderSession.Failure.invalidResponse }
            return classes.count
        }
        do {
            let endpoint = try await runtime.ensureReady()
            _ = try await engine.call(owner: "settings", descriptor: descriptor, method: "home", arguments: [.bool(true)])
            let before = try await readCount()
            guard case .array(let arguments) = input["arguments"] else { throw FongMiSpiderSession.Failure.invalidResponse }
            let method = input["method"]?.stringValue ?? "action"
            guard case .array(let taps) = input["taps"] else { throw FongMiSpiderSession.Failure.invalidResponse }
            for pass in 0..<2 {
                let id = UUID()
                let request = try await ui.prepare(id: id, owner: "settings", configurationID: "synthetic-config",
                    siteKey: "synthetic-settings", kind: .configuration, endpoint: endpoint)
                let worker = Task { try await engine.call(owner: "settings", descriptor: descriptor, method: method, arguments: arguments) }
                try await ui.attach(request, worker: worker)
                var visible = false
                for _ in 0..<400 {
                    let state = try await ui.snapshot(id)
                    if state.isProviderUIPrompt { visible = true; break }
                    try await Task.sleep(nanoseconds: 150_000_000)
                }
                guard visible else { throw AppError.spider("Acceptance did not observe the actual provider window") }
                do { _ = try await ui.confirm(id); XCTFail("An open form must not count as saved") }
                catch {}
                for tap in taps {
                    guard case .array(let point) = tap, point.count == 2, case .integer(let x) = point[0], case .integer(let y) = point[1] else { throw FongMiSpiderSession.Failure.invalidResponse }
                    _ = try await runtime.adb(endpoint, arguments: ["shell", "input", "tap", String(x), String(y)])
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
                let confirmed = try await ui.confirm(id)
                XCTAssertEqual(confirmed.userConfirmed, true)
                XCTAssertEqual(confirmed.terminal, true)
                let terminal = try await ui.completion(id)
                XCTAssertEqual(terminal.outcome, .succeeded)
                let count = try await readCount()
                XCTAssertEqual(count, pass == 0 ? before-1 : before, "Persisted settings must read back, then be restored")
            }
            await ui.close(); await engine.close()
        } catch { await ui.close(); await engine.close(); throw error }
    }

    private static func runADB(_ executable: String, arguments: [String], timeout: TimeInterval) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe; process.standardError = pipe
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit(); timer.cancel()
        guard process.terminationStatus == 0 else { throw NSError(domain: "ExternalOwnedADB", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self)]) }
        return String(decoding: data, as: UTF8.self)
    }

    func testExternalFongMiSessionWhenConfigured() async throws {
        guard let path = ProcessInfo.processInfo.environment["OKVIDEO_FONGMI_SESSION_ACCEPTANCE_INPUT"] else {
            throw XCTSkip("External engine acceptance input not supplied")
        }
        let input = try JSONDecoder().decode([String: JSONValue].self,
            from: Data(contentsOf: URL(fileURLWithPath: path)))
        let endpoint = try XCTUnwrap(input["endpoint"]?.stringValue.flatMap(URL.init(string:)))
        let client = try FongMiSpiderSession(endpoint: endpoint)
        do {
            try await client.load(.init(api: try XCTUnwrap(input["api"]?.stringValue),
                ext: input["ext"]?.stringValue ?? "", jar: try XCTUnwrap(input["jar"]?.stringValue)))
            let home = try await client.call(method: "homeContent", arguments: [.bool(true)])
            guard case .object(let value) = home, case .array(let classes) = value["class"] else {
                return XCTFail("Reference engine did not return categories")
            }
            XCTAssertFalse(classes.isEmpty)
            for entry in classes {
                guard case .object(let object) = entry, let category = object["type_id"] else {
                    return XCTFail("Missing category identity")
                }
                let result = try await client.call(method: "categoryContent",
                    arguments: [category, .string("1"), .bool(true), .object([:])])
                guard case .object(let page) = result, case .array(let items) = page["list"] else {
                    return XCTFail("Reference category did not return items")
                }
                XCTAssertFalse(items.isEmpty, "Every supplied configuration category must load")
            }
            await client.close()
        } catch {
            await client.close()
            throw error
        }
    }

    func testExternalCategoryActionsWhenConfigured() throws {
        guard let path = ProcessInfo.processInfo.environment["OKVIDEO_CATEGORY_ACCEPTANCE_INPUT"] else {
            throw XCTSkip("External category acceptance input not supplied")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let values = try JSONDecoder().decode([JSONValue].self, from: data)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let site = try ConfigurationParser().parse(Data(#"{"sites":[{"key":"fixture","name":"Fixture","type":3,"api":"csp_ContractFixture"}]}"#.utf8)).sites[0]
        XCTAssertFalse(values.isEmpty)
        for (index, value) in values.enumerated() {
            let original = try XCTUnwrap(raw[index]["list"] as? [[String: Any]])
            let page = try SpiderResponseMapper.javaDexCategoryPage(value, site: site, baseURL: nil, page: 1)
            XCTAssertEqual(page.items.count, original.count, "Category items must not disappear during decoding")
            for (item, object) in zip(page.items, original) {
                if let action = object["action"] as? String, !action.isEmpty {
                    XCTAssertEqual(item.resolvedContentKind, .action)
                    XCTAssertEqual(item.action, action)
                }
            }
        }
    }
}

private extension JSONValue {
    var acceptanceArray: [JSONValue]? { if case .array(let values) = self { return values }; return nil }
}
