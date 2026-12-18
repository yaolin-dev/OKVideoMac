import Foundation

public struct SpiderProxyResponse: Equatable, Sendable {
    public let status: Int
    public let mime: String
    public let body: Data
    public let headers: [String: String]

    public init(_ value: JSONValue) throws {
        guard case .array(let fields) = value, fields.count >= 3,
              case .integer(let status) = fields[0], (100...599).contains(status),
              let mime = fields[1].stringValue, !mime.utf8.contains(13), !mime.utf8.contains(10) else {
            throw AppError.spider("Spider proxy 必须返回 [HTTP 状态、MIME、正文、可选响应头]")
        }
        self.status = Int(status); self.mime = mime
        switch fields[2] {
        case .string(let text): body = Data(text.utf8)
        case .array(let bytes):
            body = try Data(bytes.map {
                guard case .integer(let byte) = $0, (0...255).contains(byte) else {
                    throw AppError.spider("Spider proxy 字节必须在 0...255 范围内")
                }
                return UInt8(byte)
            })
        default: throw AppError.unsupported("Spider proxy 当前支持文本与字节数组，尚不支持 $tvStream 流句柄")
        }
        guard body.count <= 8 * 1_024 * 1_024 else { throw AppError.spider("Spider proxy 响应超过 8 MiB") }
        let raw = fields.count > 3 ? fields[3].objectValue ?? [:] : [:]
        var headers: [String: String] = [:]
        for (name, value) in raw {
            guard !["content-length", "content-type", "transfer-encoding", "connection"].contains(name.lowercased()) else { continue }
            guard name.range(of: "^[A-Za-z0-9!#$%&'*+.^_`|~-]+$", options: .regularExpression) != nil,
                  let text = value.stringValue, !text.utf8.contains(13), !text.utf8.contains(10) else {
                throw AppError.spider("Spider proxy 响应头无效")
            }
            headers[name] = text
        }
        self.headers = headers
    }
}
