import Foundation

/// A successful provider call must still produce a real playlist. In
/// particular, an error object or an HTML login page is not an empty success.
public struct ProviderLiveContent: Equatable, Sendable {
    public let rawData: Data
    public let playlist: LivePlaylist

    public init(value: JSONValue, configuration: LiveConfiguration, baseURL: URL?,
                mediaURLs: [LiveMediaURLOverride] = []) throws {
        let data: Data
        switch value {
        case .string(let text):
            let prefix = text.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" }).prefix(128).lowercased()
            guard !prefix.hasPrefix("<!doctype html"), !prefix.hasPrefix("<html") else {
                throw AppError.live("动态直播接口返回了网页，请检查来源或登录状态")
            }
            data = Data(text.utf8)
        case .array, .object:
            data = try JSONEncoder().encode(value)
        default:
            throw AppError.live("动态直播接口没有返回有效的频道列表")
        }
        guard !data.isEmpty, data.count <= LiveSourceLoader.maximumSourceSize else {
            throw AppError.live("动态直播列表为空或超过 32 MiB 限制")
        }
        let document = try LiveSourceDocument.attaching(LiveSourceDefaults(configuration), to: data, mediaURLs: mediaURLs)
        let parsed = try LiveSourceParser().parse(document, baseURL: baseURL)
        guard !parsed.groups.isEmpty, parsed.groups.contains(where: { !$0.channels.isEmpty }) else {
            throw AppError.live("动态直播接口未返回可用频道，已保留原列表")
        }
        self.rawData = document
        self.playlist = parsed
    }
}

/// A cached list belongs to one immutable provider configuration. This is
/// refresh metadata only; reading a cached playlist never executes a provider.
public struct ProviderLiveReference: Codable, Equatable, Sendable {
    public let configurationID: UUID
    public let configurationRevision: String
    public let live: LiveConfiguration

    public init(configurationID: UUID, configurationRevision: String, live: LiveConfiguration) {
        self.configurationID = configurationID
        self.configurationRevision = configurationRevision
        self.live = live
    }

    public func validate() throws {
        guard configurationRevision.count == 64,
              configurationRevision.allSatisfy({ $0.isHexDigit }),
              live.groups.isEmpty,
              !(live.api?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) else {
            throw AppError.live("动态直播来源快照无效，请重新同步所属配置")
        }
    }
}

/// Exact URL + request headers identify a route. Two channels using the same
/// Android URL with different headers must receive distinct media capabilities.
public struct LiveMediaURLOverride: Codable, Equatable, Sendable {
    public let url: String
    public let headers: [String: String]
    public let resolvedURL: String
    public init(url: String, headers: [String: String], resolvedURL: String) {
        self.url = url; self.headers = headers; self.resolvedURL = resolvedURL
    }
}
