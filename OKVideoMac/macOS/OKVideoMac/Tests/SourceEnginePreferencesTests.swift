import Foundation
import XCTest
import OKVideoCore
@testable import OKVideoMac

final class SourceEnginePreferencesTests: XCTestCase {
    @MainActor
    func testJavaProviderUsesStandardOwnerAndSearchPolicyWithLegacyPreference() throws {
        let configuration = UUID()
        let key = "configuration.engine.v1." + configuration.uuidString.lowercased()
        UserDefaults.standard.set("fongMi", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let jar = URL(string: "https://fixture.invalid/test.jar")!
        let site = SiteConfiguration(key: "fixture", name: "Fixture", type: 3, api: "csp_Fixture")
        let provider = try AndroidDexSpiderSiteProvider(site: site, configurationID: configuration,
            configurationHosts: [], jarReference: jar.absoluteString, baseURL: nil,
            bridge: AndroidDexBridgeClient(runtimePrerequisite: { throw CancellationError() }))
        let expected = AndroidDexBridgeClient.providerOwnerID(configurationID: configuration.uuidString.lowercased(),
            siteKey: site.key, jarURL: jar, jarMD5: "")
        XCTAssertEqual(provider.cloudAccountScopeID, expected)
        XCTAssertEqual(AppState.aggregateSearchPolicies([provider])[site.key]?.concurrencyGroup, "android-runtime")
    }

    func testWindowIdentityUsesActualFocusedWindowNotLogText() {
        let dump = "Window #0 Window{old u0 unrelated/.Activity}\n mCurrentFocus=Window{token u10 com.fongmi.android.tv/.ui.activity.HomeActivity}\n"
        XCTAssertEqual(FongMiCompanionUI.focusedWindow(dump), "Window{token u10 com.fongmi.android.tv/.ui.activity.HomeActivity}")
        XCTAssertNil(FongMiCompanionUI.focusedWindow("Provider log: dialog saved\n mCurrentFocus=null"))
    }
    func testDialogCannotBecomeTheCompletionBaseline() {
        let activity = "com.fongmi.android.tv/.ui.activity.HomeActivity"
        let dump = "  Window #0 Window{dialog u0 " + activity + "}:\n mAttrs={ty=APPLICATION}\n" +
            "  Window #1 Window{root u0 " + activity + "}:\n mAttrs={ty=BASE_APPLICATION}\n" +
            " mCurrentFocus=Window{dialog u0 " + activity + "}\n"
        XCTAssertEqual(FongMiCompanionUI.baseWindow(dump), "Window{root u0 " + activity + "}")
        XCTAssertNotEqual(FongMiCompanionUI.baseWindow(dump), FongMiCompanionUI.focusedWindow(dump))
        XCTAssertNil(FongMiCompanionUI.baseWindow("  Window #0 Window{dialog u0 " + activity + "}:\n mAttrs={ty=APPLICATION}\n"))
    }
    func testCanonicalMethodMappingRejectsUnknownOperations() throws {
        XCTAssertEqual(try FongMiCompanionEngine.upstreamMethod("detail"), "detailContent")
        XCTAssertEqual(try FongMiCompanionEngine.upstreamMethod("category"), "categoryContent")
        XCTAssertThrowsError(try FongMiCompanionEngine.upstreamMethod("arbitraryMethod"))
    }
}
