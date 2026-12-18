import Foundation
import CommonCrypto

/// Decodes the transport wrappers accepted by FongMi's `Decoder.getJson`.
///
/// Some configuration providers return a valid JPEG whose metadata contains
/// `AAAAAAAA**<base64-json>`. Treating the response as JSON directly produces a
/// misleading decoding error, so unwrap that documented FongMi convention
/// before handing the bytes to `ConfigurationParser`.
public struct ConfigurationPayloadDecoder {
    public init() {}

    public func decode(_ data: Data) throws -> Data {
        guard !data.isEmpty else {
            throw AppError.configuration("配置内容为空")
        }
        guard data.count <= ConfigurationParser.maximumConfigurationSize else {
            throw AppError.configuration("配置超过 5 MiB 限制")
        }
        if Self.firstSignificantByte(in: data) == UInt8(ascii: "{") {
            return data
        }

        let bytes = [UInt8](data)
        if let payload = try decodeBase64Payload(in: bytes) {
            return try decodeCBC(payload) ?? payload
        }
        if let payload = try decodeCBC(data) { return payload }

        if Self.looksLikeImage(bytes) {
            throw AppError.configuration(
                "远程地址返回了图片，但没有找到有效的 FongMi Base64 配置"
            )
        }
        return data
    }

    private func decodeBase64Payload(in bytes: [UInt8]) throws -> Data? {
        guard bytes.count >= 10 else { return nil }
        for index in 0...(bytes.count - 10) {
            guard bytes[index..<(index + 8)].allSatisfy(Self.isASCIIAlphaNumeric),
                  bytes[index + 8] == UInt8(ascii: "*"),
                  bytes[index + 9] == UInt8(ascii: "*") else {
                continue
            }

            let encoded = String(
                decoding: bytes[(index + 10)...],
                as: UTF8.self
            )
            guard let decoded = Data(
                base64Encoded: encoded,
                options: [.ignoreUnknownCharacters]
            ), Self.firstSignificantByte(in: decoded) == UInt8(ascii: "{")
                || String(decoding: decoded.prefix(64), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("2423") else {
                continue
            }
            guard decoded.count <= ConfigurationParser.maximumConfigurationSize else {
                throw AppError.configuration(
                    "解包后的配置超过 \(ConfigurationParser.maximumConfigurationSize) 字节限制"
                )
            }
            return decoded
        }
        return nil
    }

    /// FongMi Decoder.cbc: hex($#key#$ + AES-CBC ciphertext + 13-byte IV).
    /// Only this named envelope is supported, never arbitrary recursive decryption.
    private func decodeCBC(_ data: Data) throws -> Data? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let compact = text.filter { !$0.isWhitespace }
        guard compact.hasPrefix("2423") else { return nil }
        let invalid = AppError.configuration("2423 加密配置无效：请检查密钥、IV、密文或填充")
        guard compact.utf8.count.isMultiple(of: 2) else { throw invalid }
        let hex = Array(compact.utf8)
        func nibble(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: return byte - 48
            case 65...70: return byte - 55
            case 97...102: return byte - 87
            default: return nil
            }
        }
        var bytes: [UInt8] = []; bytes.reserveCapacity(hex.count / 2)
        for index in stride(from: 0, to: hex.count, by: 2) {
            guard let high = nibble(hex[index]), let low = nibble(hex[index + 1]) else { throw invalid }
            bytes.append(high * 16 + low)
        }
        guard bytes.count >= 33,
              let delimiter = (2..<(bytes.count - 1)).first(where: { bytes[$0] == 35 && bytes[$0 + 1] == 36 }),
              delimiter <= 18, bytes.count - delimiter - 2 > 13 else { throw invalid }
        let rawKey = Array(bytes[2..<delimiter]), rawIV = Array(bytes.suffix(13))
        guard (rawKey + rawIV).allSatisfy({ (32...126).contains($0) }) else { throw invalid }
        func padded(_ value: [UInt8]) -> [UInt8] {
            let lower = value.map { (65...90).contains($0) ? $0 + 32 : $0 }
            return lower + Array(repeating: 48, count: 16 - lower.count)
        }
        let key = padded(rawKey), iv = padded(rawIV)
        let cipher = Array(bytes[(delimiter + 2)..<(bytes.count - 13)])
        guard !cipher.isEmpty, cipher.count.isMultiple(of: kCCBlockSizeAES128) else { throw invalid }
        var output = [UInt8](repeating: 0, count: cipher.count + kCCBlockSizeAES128)
        var count = 0
        let capacity = output.count
        let status = key.withUnsafeBytes { keyBytes in iv.withUnsafeBytes { ivBytes in
            cipher.withUnsafeBytes { cipherBytes in output.withUnsafeMutableBytes { outputBytes in
                CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                    keyBytes.baseAddress, key.count, ivBytes.baseAddress, cipherBytes.baseAddress, cipher.count,
                    outputBytes.baseAddress, capacity, &count)
            } }
        } }
        guard status == kCCSuccess, count <= ConfigurationParser.maximumConfigurationSize else { throw invalid }
        let result = Data(output.prefix(count))
        guard String(data: result, encoding: .utf8) != nil else { throw invalid }
        return result
    }

    private static func firstSignificantByte(in data: Data) -> UInt8? {
        var bytes = Array(data.prefix(4))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes.removeFirst(3)
        }
        if let byte = bytes.first(where: { !isJSONWhitespace($0) }) {
            return byte
        }
        return data.dropFirst(min(4, data.count)).first {
            !isJSONWhitespace($0)
        }
    }

    private static func isJSONWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private static func isASCIIAlphaNumeric(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
            || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
    }

    private static func looksLikeImage(_ bytes: [UInt8]) -> Bool {
        bytes.starts(with: [0xFF, 0xD8, 0xFF])
            || bytes.starts(with: [0x89, 0x50, 0x4E, 0x47])
            || bytes.starts(with: Array("GIF8".utf8))
            || bytes.starts(with: Array("BM".utf8))
    }
}
