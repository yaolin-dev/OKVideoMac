import Foundation
import OKVideoCore
import Security
import XCTest
@testable import OKVideoMac

final class FongMiNodeManifestTests: XCTestCase {
    func testMD5SidecarsAcceptFilenameAndBoundedWhitespaceTokens() throws {
        let hash = "0123456789abcdef0123456789abcdef"
        for text in [hash, "\n" + hash.uppercased() + "  index.js\r\n", "MD5 = " + hash + "\n", hash + " *index.config.js"] {
            XCTAssertEqual(try FongMiNodeChecksum.parse(Data(text.utf8)), hash)
        }
        for text in ["", "x" + hash, hash + "0", hash + ".js", String(repeating: " ", count: 1_024) + hash] {
            XCTAssertThrowsError(try FongMiNodeChecksum.parse(Data(text.utf8)))
        }
    }

    func testManifestURLRetainsQueryAndSourceIdentity() throws {
        let descriptor = try NodeBundleSourceDescriptor(url: URL(string: "https://fixture.invalid/path%20x/custom.js.md5?token=a%2Fb#version=2")!)
        XCTAssertEqual(descriptor.manifestURL?.absoluteString, "https://fixture.invalid/path%20x/custom.manifest.json?token=a%2Fb")
    }

    func testRSASignatureBindsOriginalSourcesAndCaseInsensitiveAlgorithm() throws {
        let fixture = try SignedNodeFixture()
        let proof = try fixture.proof(algorithm: "sha256WITHrsa", uppercaseHashes: true)
        let normalized = try ContractBCompanionConfigParser.normalizedConfiguration(from: fixture.config)
        XCTAssertEqual(try proof.verify(originalIndexSHA256: fixture.indexHash, configuration: normalized, trustedFingerprint: nil), fixture.fingerprint)
        XCTAssertThrowsError(try proof.verify(originalIndexSHA256: String(repeating: "0", count: 64), configuration: normalized, trustedFingerprint: nil))
        XCTAssertThrowsError(try proof.verify(originalIndexSHA256: fixture.indexHash, configuration: Data("{}".utf8), trustedFingerprint: nil))
        XCTAssertThrowsError(try proof.verify(originalIndexSHA256: fixture.indexHash, configuration: normalized, trustedFingerprint: String(repeating: "0", count: 64)))
        let altered = FongMiNodeSignature(manifest: proof.manifest, configurationSource: fixture.config + Data("\n".utf8))
        XCTAssertThrowsError(try altered.verify(originalIndexSHA256: fixture.indexHash, configuration: normalized, trustedFingerprint: nil))
    }

    func testMalformedWeakAndTamperedManifestIsRejected() throws {
        let fixture = try SignedNodeFixture()
        let valid = try fixture.manifest()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        for (field, value) in [ ("version", 2 as Any), ("algorithm", "SHA1withRSA"),
                                ("signature", Data(repeating: 0, count: 256).base64EncodedString()),
                                ("publicKey", (fixture.spki + Data([0])).base64EncodedString()),
                                ("indexSha256", String(repeating: "0", count: 64)),
                                ("configSha256", "invalid"), ("publicKey", "%%%") ] {
            var altered = object; altered[field] = value
            XCTAssertThrowsError(try verify(JSONSerialization.data(withJSONObject: altered), fixture: fixture), field)
        }
        for data in [Data(), Data("{}".utf8), Data(repeating: 32, count: FongMiNodeManifest.maximumBytes + 1)] {
            XCTAssertThrowsError(try verify(data, fixture: fixture))
        }
        let weak = try SignedNodeFixture(bits: 1_024)
        XCTAssertThrowsError(try verify(weak.manifest(), fixture: weak))
    }

    func testSignedDownloadSurvivesOfflineReopenAndKeepsCanonicalMD5() async throws {
        let fixture = try SignedNodeFixture()
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = SignedNodeHTTP(fixture: fixture, manifest: try fixture.manifest())
        let service = runtime(root, client)
        let snapshot = try await service.prepareBundleForTesting(from: fixture.source)
        XCTAssertEqual(snapshot.sha256, fixture.indexHash)
        let descriptor = try NodeBundleSourceDescriptor(url: fixture.source)
        let cache = cacheURL(root, descriptor)
        XCTAssertEqual(try String(contentsOf: cache.appendingPathComponent("index.js.md5"), encoding: .utf8), NodeBundleRuntimeService.md5Hex(fixture.script))
        let key = keyURL(root, descriptor)
        XCTAssertEqual(try String(contentsOf: key, encoding: .utf8), fixture.fingerprint)
        let attributes = try FileManager.default.attributesOfItem(atPath: key.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        await client.setOffline()
        let reopened = try await runtime(root, client).prepareBundleForTesting(from: fixture.source)
        XCTAssertEqual(reopened.sha256, snapshot.sha256)
        let metadata = try JSONDecoder().decode(NodeBundleRuntimeService.CacheMetadata.self,
            from: Data(contentsOf: cache.appendingPathComponent("metadata.json")))
        XCTAssertEqual(metadata.signature?.configurationSource, fixture.config)
    }

    func testChangedKeyAndUnsignedDowngradeDoNotReplaceVerifiedCache() async throws {
        let fixture = try SignedNodeFixture()
        let replacement = try SignedNodeFixture()
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = SignedNodeHTTP(fixture: fixture, manifest: try fixture.manifest())
        let service = runtime(root, client)
        _ = try await service.prepareBundleForTesting(from: fixture.source)
        let cache = cacheURL(root, try NodeBundleSourceDescriptor(url: fixture.source))
        let previous = try Data(contentsOf: cache.appendingPathComponent("metadata.json"))
        for manifest in [try replacement.manifest(), nil] as [Data?] {
            await client.setManifest(manifest)
            await assertIntegrityFailure { try await service.prepareBundleForTesting(from: fixture.source) }
            XCTAssertEqual(try Data(contentsOf: cache.appendingPathComponent("metadata.json")), previous)
        }
        await client.setOffline()
        _ = try await service.prepareBundleForTesting(from: fixture.source)
    }

    func testSamePublisherCanAtomicallyUpdateSignedSources() async throws {
        let fixture = try SignedNodeFixture()
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = SignedNodeHTTP(fixture: fixture, manifest: try fixture.manifest())
        let service = runtime(root, client)
        _ = try await service.prepareBundleForTesting(from: fixture.source)
        var updated = fixture
        updated.script += Data("\n// publisher update".utf8)
        updated.config = Data("module.exports = {sites: {list: []}, color: ['updated']};".utf8)
        await client.update(updated, manifest: try updated.manifest())
        let result = try await service.prepareBundleForTesting(from: fixture.source)
        XCTAssertEqual(result.sha256, updated.indexHash)
        let descriptor = try NodeBundleSourceDescriptor(url: fixture.source)
        XCTAssertEqual(try Data(contentsOf: cacheURL(root, descriptor).appendingPathComponent("index.js")), updated.script)
        XCTAssertEqual(try String(contentsOf: keyURL(root, descriptor), encoding: .utf8), fixture.fingerprint)
        await client.setOffline()
        let reopened = try await runtime(root, client).prepareBundleForTesting(from: fixture.source)
        XCTAssertEqual(reopened.sha256, updated.indexHash)
    }

    func testManifestHTTPFailureIsNotAnUnsignedBundle() async throws {
        let fixture = try SignedNodeFixture()
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = SignedNodeHTTP(fixture: fixture, manifest: try fixture.manifest())
        await client.setManifestStatus(403)
        do {
            _ = try await runtime(root, client).prepareBundleForTesting(from: fixture.source)
            XCTFail("403 must not mean unsigned")
        } catch {
            guard case NodeBundleRuntimeError.legacyCacheUnavailable = error else { return XCTFail("unexpected: \(error)") }
        }
        let descriptor = try NodeBundleSourceDescriptor(url: fixture.source)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheURL(root, descriptor).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: keyURL(root, descriptor).path))
        await client.setManifestStatus(nil)
        let valid = try await runtime(root, client).prepareBundleForTesting(from: fixture.source)
        await client.setManifestStatus(403)
        let fallback = try await runtime(root, client).prepareBundleForTesting(from: fixture.source)
        XCTAssertEqual(fallback.sha256, valid.sha256)
    }

    func testSignedCacheRecoversMissingKeyRecordBeforeRejectingDowngrade() async throws {
        let fixture = try SignedNodeFixture()
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = SignedNodeHTTP(fixture: fixture, manifest: try fixture.manifest())
        _ = try await runtime(root, client).prepareBundleForTesting(from: fixture.source)
        let descriptor = try NodeBundleSourceDescriptor(url: fixture.source)
        try FileManager.default.removeItem(at: keyURL(root, descriptor))
        await client.setManifest(nil)
        await assertIntegrityFailure { try await self.runtime(root, client).prepareBundleForTesting(from: fixture.source) }
        XCTAssertEqual(try String(contentsOf: keyURL(root, descriptor), encoding: .utf8), fixture.fingerprint)
    }

    func testMalformedManifestAndMissingCompanionNeverCommitCacheOrTrust() async throws {
        let fixture = try SignedNodeFixture()
        for missingCompanion in [false, true] {
            let root = temporaryRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let client = SignedNodeHTTP(fixture: fixture,
                manifest: missingCompanion ? try fixture.manifest() : Data("not a manifest".utf8), missingCompanion: missingCompanion)
            await assertIntegrityFailure { try await self.runtime(root, client).prepareBundleForTesting(from: fixture.source) }
            let descriptor = try NodeBundleSourceDescriptor(url: fixture.source)
            XCTAssertFalse(FileManager.default.fileExists(atPath: keyURL(root, descriptor).path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: cacheURL(root, descriptor).path))
        }
    }

    func testUnsignedLegacySourceStillWorksWhenManifestIs404() async throws {
        let fixture = try SignedNodeFixture()
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = SignedNodeHTTP(fixture: fixture, manifest: nil)
        let result = try await runtime(root, client).prepareBundleForTesting(from: fixture.source)
        XCTAssertEqual(result.sha256, fixture.indexHash)
        XCTAssertFalse(FileManager.default.fileExists(atPath: keyURL(root, try NodeBundleSourceDescriptor(url: fixture.source)).path))
    }

    func testCacheProofDetectsTamperingEvenWhenOrdinaryHashesAreRewritten() async throws {
        let fixture = try SignedNodeFixture()
        for tamperScript in [false, true] {
            let root = temporaryRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let client = SignedNodeHTTP(fixture: fixture, manifest: try fixture.manifest())
            _ = try await runtime(root, client).prepareBundleForTesting(from: fixture.source)
            let cache = cacheURL(root, try NodeBundleSourceDescriptor(url: fixture.source))
            let metadataURL = cache.appendingPathComponent("metadata.json")
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metadataURL)) as? [String: Any])
            if tamperScript {
                let changed = fixture.script + Data("\n// modified".utf8)
                let md5 = NodeBundleRuntimeService.md5Hex(changed)
                try changed.write(to: cache.appendingPathComponent("index.js"))
                try Data(md5.utf8).write(to: cache.appendingPathComponent("index.js.md5"))
                object["md5"] = md5; object["sha256"] = FongMiNodeManifest.sha256(changed)
            } else {
                let changed = Data(#"{"color":["changed"]}"#.utf8)
                try changed.write(to: cache.appendingPathComponent("index.config.json"))
                object["configurationSHA256"] = FongMiNodeManifest.sha256(changed)
            }
            try JSONSerialization.data(withJSONObject: object).write(to: metadataURL)
            await client.setOffline()
            await assertIntegrityFailure { try await self.runtime(root, client).prepareBundleForTesting(from: fixture.source) }
        }
    }

    func testConfigurationLimitMatchesTwoMiBWithoutExecutingCode() throws {
        let large = Data(("module.exports = {value: '" + String(repeating: "x", count: 1_100_000) + "'};").utf8)
        let normalized = try ContractBCompanionConfigParser.normalizedConfiguration(from: large)
        XCTAssertGreaterThan(normalized.count, 1_024 * 1_024)
        XCTAssertThrowsError(try ContractBCompanionConfigParser.normalizedConfiguration(from: Data(repeating: 32, count: 2 * 1_024 * 1_024 + 1)))
        XCTAssertThrowsError(try ContractBCompanionConfigParser.normalizedConfiguration(from: Data("module.exports = {value: process.exit(1)};".utf8)))
    }

    func testLargePublisherConfigurationDoesNotExpandProfileImportLimit() async throws {
        let publisher = Data(("{\"value\":\"" + String(repeating: "x", count: 1_100_000) + "\"}").utf8)
        try ContractBConfigBuilder.validate(publisher)
        XCTAssertThrowsError(try ContractBConfigBuilder.validateProfile(publisher))
        XCTAssertThrowsError(try ContractBConfigBuilder.mergeDefaults(Data("{}".utf8), userValues: publisher))
        let merged = try ContractBConfigBuilder.mergeDefaults(publisher, userValues: Data("{}".utf8))
        XCTAssertGreaterThan(merged.count, 1_024 * 1_024)
        let fixture = try SignedNodeFixture()
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = SignedNodeHTTP(fixture: fixture, manifest: nil)
        do {
            _ = try await runtime(root, client).importProfile(publisher, from: fixture.source, configurationID: UUID())
            XCTFail("oversized profile must fail before starting or writing anything")
        } catch {
            XCTAssertEqual(error as? NodeBundleRuntimeError, .configurationContractInvalid)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Cache/NodeBundles").path))
    }

    private func verify(_ manifest: Data, fixture: SignedNodeFixture) throws -> String {
        try FongMiNodeManifest.verify(manifest, indexSHA256: fixture.indexHash,
            configurationSHA256: FongMiNodeManifest.sha256(fixture.config), trustedFingerprint: nil)
    }
    private func runtime(_ root: URL, _ client: HTTPClient) -> NodeBundleRuntimeService {
        NodeBundleRuntimeService(applicationSupportDirectory: root.appendingPathComponent("Support"),
            cacheDirectory: root.appendingPathComponent("Cache"), remoteHTTPClient: client)
    }
    private func temporaryRoot() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("okvideo-node-signature-" + UUID().uuidString) }
    private func cacheURL(_ root: URL, _ descriptor: NodeBundleSourceDescriptor) -> URL {
        root.appendingPathComponent("Cache/NodeBundles/" + descriptor.cacheKey)
    }
    private func keyURL(_ root: URL, _ descriptor: NodeBundleSourceDescriptor) -> URL {
        root.appendingPathComponent("Support/NodeSigningKeys/" + descriptor.legacyCacheKey + ".sha256")
    }
    private func assertIntegrityFailure(_ work: () async throws -> NodeBundleCacheSnapshot,
                                        file: StaticString = #filePath, line: UInt = #line) async {
        do { _ = try await work(); XCTFail("must reject unverified bundle", file: file, line: line) }
        catch { guard case NodeBundleRuntimeError.integrityRejected = error else {
            return XCTFail("unexpected error: \(error)", file: file, line: line)
        } }
    }
}

private struct SignedNodeFixture {
    let privateKey: SecKey
    let spki: Data
    var script = Data("module.exports = { start() {}, stop() {} };".utf8)
    var config = Data("module.exports = {sites: {list: []}, color: ['fixture']};".utf8)
    let source = URL(string: "https://fixture.invalid/index.js.md5")!
    var indexHash: String { FongMiNodeManifest.sha256(script) }
    var fingerprint: String { FongMiNodeManifest.sha256(spki) }
    init(bits: Int = 2_048) throws {
        privateKey = try XCTUnwrap(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: bits] as CFDictionary, nil))
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(privateKey))
        let pkcs1 = try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data
        let algorithm = Data([0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00])
        spki = Self.der(0x30, algorithm + Self.der(0x03, Data([0]) + pkcs1))
    }
    func manifest(algorithm: String = "SHA256withRSA", uppercaseHashes: Bool = false) throws -> Data {
        let configHash = FongMiNodeManifest.sha256(config)
        let signature = try XCTUnwrap(SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256,
            FongMiNodeManifest.payload(indexSHA256: indexHash, configurationSHA256: configHash) as CFData, nil)) as Data
        return try JSONSerialization.data(withJSONObject: ["version": 1, "algorithm": algorithm,
            "indexSha256": uppercaseHashes ? indexHash.uppercased() : indexHash,
            "configSha256": uppercaseHashes ? configHash.uppercased() : configHash,
            "publicKey": spki.base64EncodedString(), "signature": signature.base64EncodedString()])
    }
    func proof(algorithm: String = "SHA256withRSA", uppercaseHashes: Bool = false) throws -> FongMiNodeSignature {
        FongMiNodeSignature(manifest: try manifest(algorithm: algorithm, uppercaseHashes: uppercaseHashes), configurationSource: config)
    }
    private static func der(_ tag: UInt8, _ data: Data) -> Data {
        var size = data.count
        if size < 128 { return Data([tag, UInt8(size)]) + data }
        var length: [UInt8] = []
        while size > 0 { length.insert(UInt8(size & 0xff), at: 0); size >>= 8 }
        return Data([tag, 0x80 | UInt8(length.count)] + length) + data
    }
}

private actor SignedNodeHTTP: HTTPClient {
    var fixture: SignedNodeFixture
    var manifest: Data?
    var manifestStatus: Int?
    let missingCompanion: Bool
    var offline = false
    init(fixture: SignedNodeFixture, manifest: Data?, missingCompanion: Bool = false) {
        self.fixture = fixture; self.manifest = manifest; self.missingCompanion = missingCompanion
    }
    func setManifest(_ data: Data?) { manifest = data }
    func setManifestStatus(_ status: Int?) { manifestStatus = status }
    func update(_ fixture: SignedNodeFixture, manifest: Data) { self.fixture = fixture; self.manifest = manifest }
    func setOffline() { offline = true }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if offline { throw URLError(.notConnectedToInternet) }
        var status = 200
        let data: Data
        switch request.url.lastPathComponent {
        case "index.js.md5": data = Data((NodeBundleRuntimeService.md5Hex(fixture.script).uppercased() + "  index.js\n").utf8)
        case "index.js": data = fixture.script
        case "index.config.js.md5":
            if missingCompanion { status = 404; data = Data() }
            else { data = Data((NodeBundleRuntimeService.md5Hex(fixture.config) + " *index.config.js\n").utf8) }
        case "index.config.js": data = fixture.config
        case "index.manifest.json":
            status = manifestStatus ?? (manifest == nil ? 404 : 200); data = manifest ?? Data()
        default: status = 404; data = Data()
        }
        return HTTPResponse(url: request.url, statusCode: status, headers: HTTPHeaders(), body: data)
    }
}
