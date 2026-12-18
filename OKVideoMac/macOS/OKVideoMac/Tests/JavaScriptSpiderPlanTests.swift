import Foundation
import OKVideoCore
import XCTest
@testable import OKVideoMac

@MainActor
final class JavaScriptSpiderPlanTests: XCTestCase {
    private let root = URL(string: "https://fixture.invalid/js/root.js")!

    func testNativeInspectorDoesNotExecuteProviderCodeOrImports() async throws {
        let inspector = try JavaScriptSyntaxInspector()
        let source = "import {Spider} from 'catvod'; while(true){}; req('https://fixture.invalid'); export default class extends Spider {}"
        let report = try await inspector.inspect(source)
        XCTAssertTrue(report.usesCatVod)
        XCTAssertEqual(report.defaultExportKind, "ClassDeclaration")
        let plain = try await inspector.inspect("// import 'catvod'\nvar spider={action:()=>42};")
        XCTAssertTrue(plain.imports.isEmpty)
    }

    func testSyntaxFailureIsSanitizedAndDoesNotPoisonNextParse() async throws {
        let inspector = try JavaScriptSyntaxInspector()
        do {
            _ = try await inspector.inspect("const credential_secret = ;")
            XCTFail("Invalid syntax must fail")
        } catch { XCTAssertFalse(error.localizedDescription.contains("credential_secret")) }
        let next = try await inspector.inspect("export default {};")
        XCTAssertEqual(next.defaultExportKind, "ObjectExpression")
    }

    func testTransitiveSDKAndCyclesAreInspectedOnceAndPinned() async throws {
        let http = ScriptPlanHTTP([
            "/js/helper.js": "export {Spider} from 'catvod'; import './root.js';",
        ])
        let planner = JavaScriptSpiderPlanner(inspector: try JavaScriptSyntaxInspector(), httpClient: http)
        let plan = try await planner.prepare(source: "import {Spider} from './helper.js'; export default class extends Spider {}", sourceURL: root)
        XCTAssertEqual(plan.runtime, .fongmi)
        XCTAssertEqual(plan.descriptor.modules.count, 2)
        XCTAssertEqual(plan.sources.count, 2)
        for module in plan.descriptor.modules {
            XCTAssertEqual(module.sha256, FongMiJavaScriptDescriptor.digest(Data(plan.sources[module.url]!.utf8)))
        }
        let requests = await http.paths
        XCTAssertEqual(requests, ["/js/helper.js"])
    }

    func testDormantDynamicImportsAreNotDownloadedOrReinterpreted() async throws {
        let http = ScriptPlanHTTP([:])
        let planner = JavaScriptSpiderPlanner(inspector: try JavaScriptSyntaxInspector(), httpClient: http)
        let plan = try await planner.prepare(source: "export default {unused:()=>import('catvod'),other:()=>import('./missing.js')};", sourceURL: root)
        XCTAssertEqual(plan.runtime, .legacy)
        let requests = await http.paths
        XCTAssertTrue(requests.isEmpty)
    }

    func testExplicitRuntimeHintCoversComputedModulesAndRejectsTypos() async throws {
        let http = ScriptPlanHTTP([:])
        let planner = JavaScriptSpiderPlanner(inspector: try JavaScriptSyntaxInspector(), httpClient: http)
        let source = "const name='cat'+'vod'; export default class {load(){return import(name)}}"
        let plan = try await planner.prepare(source: source, sourceURL: root, runtimeHint: "fongmi")
        XCTAssertEqual(plan.runtime, .fongmi)
        do {
            _ = try await planner.prepare(source: source, sourceURL: root, runtimeHint: "typo")
            XCTFail("A typo must not silently select another runtime")
        } catch { XCTAssertTrue(error.localizedDescription.contains("okScriptRuntime")) }
    }

    func testDependencyFailureIsTerminalAndIdentityIncludesRootAndEveryModule() async throws {
        let planner = JavaScriptSpiderPlanner(inspector: try JavaScriptSyntaxInspector(), httpClient: ScriptPlanHTTP([:]))
        do {
            _ = try await planner.prepare(source: "import './missing.js';", sourceURL: root)
            XCTFail("No runtime may execute a partial plan")
        } catch { XCTAssertTrue(error.localizedDescription.contains("fixture missing")) }
        let a = FongMiJavaScriptDescriptor(schema: 1, rootURL: root.absoluteString,
            modules: [.init(url: root.absoluteString, sha256: String(repeating: "a", count: 64))])
        let b = FongMiJavaScriptDescriptor(schema: 1, rootURL: root.absoluteString,
            modules: [.init(url: root.absoluteString, sha256: String(repeating: "b", count: 64))])
        XCTAssertNotEqual(a.identity, b.identity)
    }

    func testModuleCountAndCancellationAreBounded() async throws {
        let http = ScriptPlanHTTP([:])
        let planner = JavaScriptSpiderPlanner(inspector: try JavaScriptSyntaxInspector(), httpClient: http)
        do {
            _ = try await planner.prepare(source: (0..<65).map { "import './m\($0).js';" }.joined(), sourceURL: root)
            XCTFail("Must reject the unbounded graph before downloading")
        } catch { XCTAssertTrue(error.localizedDescription.contains("64")) }
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await planner.prepare(source: "", sourceURL: root); return false }
            catch is CancellationError { return true } catch { return false }
        }.value
        XCTAssertTrue(cancelled)
        let paths = await http.paths
        XCTAssertTrue(paths.isEmpty)
    }

    func testLegacyConcurrentCallsShareDownloadAndInitialization() async throws {
        let http = ScriptPlanHTTP(["/js/root.js": "var spider={};"])
        let runtime = PlanRecordingRuntime()
        let factory = PlanRecordingFactory(runtime: runtime)
        let provider = try JavaScriptSpiderSiteProvider(site: .init(key: "legacy", name: "legacy", type: 3, api: root.absoluteString),
            scriptURL: root, baseURL: nil, httpClient: http, runtimeFactory: factory)
        async let first = provider.action("first")
        async let second = provider.action("second")
        _ = try await (first, second)
        XCTAssertEqual(runtime.initializations, 1)
        XCTAssertEqual(factory.creations, 1)
        XCTAssertFalse(provider.usesAndroidBridge)
        let requests = await http.paths
        XCTAssertEqual(requests, ["/js/root.js"])
    }

    func testFailedInitializationIsNotReplayedByAnotherCaller() async throws {
        let http = ScriptPlanHTTP(["/js/root.js": "var spider={};"])
        let runtime = PlanRecordingRuntime(failsInitialization: true)
        let provider = try JavaScriptSpiderSiteProvider(site: .init(key: "legacy", name: "legacy", type: 3, api: root.absoluteString),
            scriptURL: root, baseURL: nil, httpClient: http, runtimeFactory: PlanRecordingFactory(runtime: runtime))
        for _ in 0..<2 {
            do { _ = try await provider.action("change"); XCTFail("Initialization must fail") }
            catch { XCTAssertTrue(error.localizedDescription.contains("fixture init failed")) }
        }
        XCTAssertEqual(runtime.initializations, 1)
        XCTAssertEqual(runtime.actions, 0)
    }

    func testModernSelectionUsesAndroidUIOwnerWithoutStartingLegacyOrFallingBack() async throws {
        let http = ScriptPlanHTTP(["/js/root.js": "import {Spider} from 'catvod'; export default class extends Spider {}"])
        let factory = PlanRecordingFactory(runtime: PlanRecordingRuntime())
        let bridge = AndroidDexBridgeClient(runtimePrerequisite: { throw AppError.spider("fixture Android unavailable") })
        let provider = try JavaScriptSpiderSiteProvider(site: .init(key: "modern", name: "modern", type: 3, api: root.absoluteString),
            scriptURL: root, baseURL: nil, httpClient: http, runtimeFactory: factory,
            android: .init(configurationID: UUID(), hosts: [], functionJar: nil, bridge: bridge))
        try await provider.prepareRuntime()
        XCTAssertTrue(provider.usesAndroidBridge)
        XCTAssertEqual(provider.capability, .javaScriptSpider)
        XCTAssertEqual(provider.androidBridgeProvider?.capability, .javaScriptSpider)
        XCTAssertEqual(factory.creations, 0)
        XCTAssertNil(AppState.persistentHistoryEpisodeReference("transient", providerCapability: .javaScriptSpider, usesAndroidBridge: true))
        do { _ = try await provider.action("login"); XCTFail("Android prerequisite must fail") }
        catch { XCTAssertTrue(error.localizedDescription.contains("fixture Android unavailable")) }
        XCTAssertEqual(factory.creations, 0)
    }

    func testRealLegacyRuntimePreservesLiveContentAndAliasWithoutAndroid() async throws {
        for method in ["liveContent", "live"] {
            let source = "var spider={init(){}, \(method)(url){return url}};"
            let http = ScriptPlanHTTP(["/js/root.js": source])
            let provider = try JavaScriptSpiderSiteProvider(site: .init(key: "legacy", name: "legacy", type: 3, api: root.absoluteString),
                scriptURL: root, baseURL: nil, httpClient: http, runtimeFactory: QuickJSSpiderRuntimeFactory())
            let document = "Group,#genre#\nOne,https://media.invalid/one\nTwo,https://media.invalid/two"
            let result = try await provider.liveContent(url: document)
            XCTAssertEqual(result, .string(document))
            XCTAssertFalse(provider.usesAndroidBridge)
            let requests = await http.paths; XCTAssertEqual(requests, ["/js/root.js"])
        }
    }

    func testRealNativeRuntimeUsesInspectedLegacyModulesWithoutRefetching() async throws {
        for source in ["var spider={init(){}, action(){return {value:42}}};",
                       "import {value} from './helper.js'; export default {init(){}, action(){return {value}}};"] {
            let http = ScriptPlanHTTP(["/js/root.js": source, "/js/helper.js": "export const value=42;"])
            let provider = try JavaScriptSpiderSiteProvider(site: .init(key: "legacy", name: "legacy", type: 3, api: root.absoluteString),
                scriptURL: root, baseURL: nil, httpClient: http, runtimeFactory: QuickJSSpiderRuntimeFactory())
            let value = try await provider.action("fixture")
            XCTAssertEqual(value.objectValue?["value"], .integer(42))
            XCTAssertFalse(provider.usesAndroidBridge)
            let requests = await http.paths
            XCTAssertEqual(requests.count, source.hasPrefix("import") ? 2 : 1)
        }
    }
}

private final class PlanRecordingFactory: SpiderRuntimeFactory {
    let runtime: PlanRecordingRuntime
    private let lock = NSLock()
    private var count = 0
    var creations: Int { lock.lock(); defer { lock.unlock() }; return count }
    init(runtime: PlanRecordingRuntime) { self.runtime = runtime }
    func makeRuntime(siteKey: String, limits: SpiderRuntimeLimits, host: SpiderHost) throws -> SpiderRuntime {
        lock.lock(); count += 1; lock.unlock()
        return runtime
    }
}

private final class PlanRecordingRuntime: SpiderRuntime {
    let siteKey = "fixture", limits = SpiderRuntimeLimits.standard
    let failsInitialization: Bool
    private let lock = NSLock()
    private var initCount = 0, actionCount = 0
    var initializations: Int { lock.lock(); defer { lock.unlock() }; return initCount }
    var actions: Int { lock.lock(); defer { lock.unlock() }; return actionCount }
    private func record(_ method: SpiderMethod) {
        lock.lock(); defer { lock.unlock() }
        if method == .initialize { initCount += 1 }
        if method == .action { actionCount += 1 }
    }
    init(failsInitialization: Bool = false) { self.failsInitialization = failsInitialization }
    func load(script: String, sourceURL: URL?) async throws { }
    func invoke(_ invocation: SpiderInvocation) async throws -> JSONValue {
        record(invocation.method)
        if invocation.method == .initialize {
            try await Task.sleep(nanoseconds: 30_000_000)
            if failsInitialization { throw AppError.spider("fixture init failed") }
        }
        return .object(["value": .integer(42)])
    }
    func destroy() async { }
}

private actor ScriptPlanHTTP: HTTPClient {
    let sources: [String: String]
    var paths: [String] = []
    init(_ sources: [String: String]) { self.sources = sources }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        paths.append(request.url.path)
        guard let source = sources[request.url.path] else { throw AppError.network("fixture missing") }
        return HTTPResponse(url: request.url, statusCode: 200, headers: [:], body: Data(source.utf8))
    }
}
