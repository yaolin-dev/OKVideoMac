import CryptoKit
import Foundation
import Security

/// FongMi TV nodejs/NodeBundle.java sidecars. Never execute a checksum or
/// configuration file to interpret it.
enum FongMiNodeChecksum {
    static let maximumBytes = 1_024

    static func parse(_ data: Data) throws -> String {
        guard data.count <= maximumBytes,
              let text = String(data: data, encoding: .utf8),
              let match = text.range(of: #"(?i)(?:^|\s)[a-f0-9]{32}(?=\s|$)"#,
                                     options: .regularExpression) else {
            throw NodeBundleRuntimeError.integrityRejected("上游 .md5 响应无效或超过 1 KiB")
        }
        return text[match].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Retain the original signed bytes: the cached executable may have an exact
/// publisher-pinned compatibility patch, and the companion is normalized JSON.
/// Re-derive that JSON when opening the cache instead of trusting its metadata.
struct FongMiNodeSignature: Codable, Equatable, Sendable {
    let manifest: Data
    let configurationSource: Data

    func verify(originalIndexSHA256: String, configuration: Data?, trustedFingerprint: String?) throws -> String {
        guard configurationSource.count <= FongMiNodeManifest.maximumConfigurationBytes,
              let configuration,
              try ContractBCompanionConfigParser.normalizedConfiguration(from: configurationSource) == configuration else {
            throw NodeBundleRuntimeError.integrityRejected("Node 签名配置与缓存内容不一致")
        }
        return try FongMiNodeManifest.verify(manifest,
            indexSHA256: originalIndexSHA256,
            configurationSHA256: FongMiNodeManifest.sha256(configurationSource),
            trustedFingerprint: trustedFingerprint)
    }
}

enum FongMiNodeManifest {
    static let maximumBytes = 32 * 1_024
    static let maximumConfigurationBytes = 2 * 1_024 * 1_024

    private struct Document: Decodable {
        let version: Int
        let algorithm: String
        let indexSha256: String
        let configSha256: String
        let publicKey: String
        let signature: String
    }

    static func verify(_ data: Data, indexSHA256: String, configurationSHA256: String,
                       trustedFingerprint: String?) throws -> String {
        guard data.count <= maximumBytes,
              let document = try? JSONDecoder().decode(Document.self, from: data),
              document.version == 1,
              document.algorithm.lowercased() == "sha256withrsa",
              isDigest(document.indexSha256), isDigest(document.configSha256),
              document.indexSha256.lowercased() == indexSHA256,
              document.configSha256.lowercased() == configurationSHA256,
              let spki = Data(base64Encoded: document.publicKey), !spki.isEmpty,
              let signature = Data(base64Encoded: document.signature), !signature.isEmpty else {
            throw rejected("清单格式无效或文件 SHA-256 不匹配")
        }
        let fingerprint = sha256(spki)
        if let trustedFingerprint, trustedFingerprint != fingerprint {
            throw rejected("发布者签名密钥已改变")
        }
        let pkcs1 = try rsaPublicKey(in: spki)
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, nil),
              let attributes = SecKeyCopyAttributes(key) as? [CFString: Any],
              let bits = attributes[kSecAttrKeySizeInBits] as? Int,
              bits >= 2_048,
              SecKeyIsAlgorithmSupported(key, .verify, .rsaSignatureMessagePKCS1v15SHA256),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                payload(indexSHA256: indexSHA256, configurationSHA256: configurationSHA256) as CFData,
                signature as CFData, nil) else {
            throw rejected("RSA 密钥不足 2048 位或签名验证失败")
        }
        return fingerprint
    }

    static func payload(indexSHA256: String, configurationSHA256: String) -> Data {
        Data("catvod-node-bundle-v1\n\(indexSHA256.lowercased())\n\(configurationSHA256.lowercased())\n".utf8)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    private static func rejected(_ reason: String) -> NodeBundleRuntimeError {
        .integrityRejected("Node 签名清单：\(reason)")
    }

    /// Security imports RSA public keys in PKCS#1 representation; upstream
    /// publishes X.509 SubjectPublicKeyInfo. Parse lengths and the RSA OID,
    /// rejecting trailing data and indefinite/non-minimal lengths.
    private static func rsaPublicKey(in spki: Data) throws -> Data {
        var input = DER(spki)
        var sequence = DER(try input.read(tag: 0x30))
        guard input.isEmpty else { throw rejected("公钥包含额外数据") }
        var algorithm = DER(try sequence.read(tag: 0x30))
        let rsaOID = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01])
        guard try algorithm.read(tag: 0x06) == rsaOID else { throw rejected("公钥算法不是 RSA") }
        if !algorithm.isEmpty {
            guard try algorithm.read(tag: 0x05).isEmpty else { throw rejected("RSA 参数无效") }
        }
        guard algorithm.isEmpty else { throw rejected("RSA 算法参数包含额外数据") }
        let bitString = try sequence.read(tag: 0x03)
        guard sequence.isEmpty, bitString.count > 1, bitString.first == 0 else {
            throw rejected("公钥 BIT STRING 无效")
        }
        let pkcs1 = Data(bitString.dropFirst())
        var keyInput = DER(pkcs1)
        var key = DER(try keyInput.read(tag: 0x30))
        guard keyInput.isEmpty,
              !(try key.read(tag: 0x02)).isEmpty,
              !(try key.read(tag: 0x02)).isEmpty,
              key.isEmpty else { throw rejected("RSA 公钥结构无效") }
        return pkcs1
    }

    private struct DER {
        let bytes: [UInt8]
        var offset = 0
        init(_ data: Data) { bytes = Array(data) }
        var isEmpty: Bool { offset == bytes.count }
        mutating func read(tag: UInt8) throws -> Data {
            guard offset + 2 <= bytes.count, bytes[offset] == tag else { throw rejected("公钥 ASN.1 标签无效") }
            offset += 1
            let first = bytes[offset]
            offset += 1
            var length = Int(first)
            if first & 0x80 != 0 {
                let count = Int(first & 0x7f)
                guard (1...4).contains(count), offset + count <= bytes.count, bytes[offset] != 0 else {
                    throw rejected("公钥 ASN.1 长度无效")
                }
                length = 0
                for _ in 0..<count { length = (length << 8) | Int(bytes[offset]); offset += 1 }
                guard length >= 128 else { throw rejected("公钥 ASN.1 长度不是规范编码") }
            }
            guard length <= bytes.count - offset else { throw rejected("公钥 ASN.1 数据不完整") }
            defer { offset += length }
            return Data(bytes[offset..<(offset + length)])
        }
    }
}
