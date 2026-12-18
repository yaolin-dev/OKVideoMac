import Foundation
import XCTest
@testable import OKVideoCore

final class ConfigurationNetworkPolicyTests: XCTestCase {
    private func configuration() -> FongMiConfiguration {
        .init(doh: [.init(name: "DNS", url: "./dns-query", ips: ["1.1.1.1", "2606:4700:4700::1111"])],
              proxy: [.init(name: "Source", urls: ["http://user:password@proxy.invalid:8080"], hosts: ["api.invalid"])],
              headers: [.init(host: "api.invalid", header: .object(["User-Agent": .string("Source")]))])
    }
    func testDefaultChoiceUsesSystemNetworkAndPreservesSourceHeaders() throws {
        let policy = try ConfigurationNetworkPolicy.resolve(configuration(), selection: .init())
        XCTAssertNil(policy.doh); XCTAssertTrue(policy.proxy.isEmpty)
        XCTAssertEqual(policy.headers.first?.headerDictionary["User-Agent"], "Source")
        let old = try JSONDecoder().decode(ConfigurationNetworkSelection.self, from: Data("{}".utf8))
        XCTAssertEqual(old, .init())
    }
    func testSelectedPolicyResolvesDNSAndCapturesImmutableRules() throws {
        var configuration = configuration()
        let before = configuration
        let policy = try ConfigurationNetworkPolicy.resolve(configuration,
            selection: .init(dohURL: "./dns-query", useConfiguredProxies: true), baseURL: URL(string: "https://source.invalid/config.json"))
        XCTAssertEqual(configuration, before)
        XCTAssertEqual(policy.doh?.url, "https://source.invalid/dns-query")
        XCTAssertEqual(policy.proxy.first?.urls, before.proxy.first?.urls)
        configuration.proxy.removeAll(); configuration.headers.removeAll()
        XCTAssertEqual(policy.proxy.count, 1); XCTAssertEqual(policy.headers.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(ConfigurationNetworkPolicy.self, from: JSONEncoder().encode(policy)), policy)
    }
    func testRemovedDNSChoiceFailsWithoutFallingBack() throws {
        XCTAssertThrowsError(try ConfigurationNetworkPolicy.resolve(configuration(), selection: .init(dohURL: "removed"))) {
            XCTAssertTrue($0.localizedDescription.contains("重新选择"))
        }
        XCTAssertThrowsError(try ConfigurationNetworkPolicy.resolve(.init(), selection: .init(useConfiguredProxies: true)))
    }
    func testDisplayNamesAndDNSListOrderDoNotChangePolicyIdentity() throws {
        var config = configuration()
        let choice = ConfigurationNetworkSelection(dohURL: "./dns-query", useConfiguredProxies: true)
        let base = URL(string: "https://source.invalid/config.json")!
        let original = try ConfigurationNetworkPolicy.resolve(config, selection: choice, baseURL: base)
        config.doh[0].name = "Renamed DNS"; config.proxy[0].name = "Renamed proxy"
        config.doh.insert(.init(name: "Other", url: "https://other.invalid/query"), at: 0)
        XCTAssertEqual(original, try ConfigurationNetworkPolicy.resolve(config, selection: choice, baseURL: base))
    }
    func testInvalidSelectedProxyAndBootstrapDoNotExposeCredentialsOrFallBack() throws {
        var config = configuration()
        config.proxy[0].urls = ["ftp://secret-user:secret-password@proxy.invalid:21"]
        XCTAssertThrowsError(try ConfigurationNetworkPolicy.resolve(config, selection: .init(useConfiguredProxies: true))) {
            XCTAssertFalse($0.localizedDescription.contains("secret"))
        }
        config.doh[0].ips = ["not-an-IP.invalid"]
        XCTAssertThrowsError(try ConfigurationNetworkPolicy.resolve(config, selection: .init(dohURL: "./dns-query"),
            baseURL: URL(string: "https://source.invalid/config.json")))
        // An unselected source option must not break the existing system route.
        XCTAssertNoThrow(try ConfigurationNetworkPolicy.resolve(config, selection: .init()))
    }
}
