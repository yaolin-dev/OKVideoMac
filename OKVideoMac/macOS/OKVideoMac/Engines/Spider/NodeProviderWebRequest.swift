import Foundation
import OKVideoCore

/// FongMi Web's URL/mode/cookie contract. Completion requires one entire
/// cookie group on the current origin, with at least one changed value.
struct NodeProviderWebRequest: Equatable, Sendable {
    let contract: ProviderWebRequest
    var url: URL { contract.url }
    var mode: ProviderWebRequest.Mode { contract.mode }
    var groups: [ProviderWebRequest.CookieGroup] { contract.cookies }

    init(_ value: JSONValue) throws {
        guard let data = try? JSONEncoder().encode(value), data.count <= 262144,
              let parsed = FongMiPlaybackMetadata.web(value),
              NodeWebProfile.httpURL(parsed.url.absoluteString) != nil,
              parsed.cookies.allSatisfy({ group in
                  NodeWebProfile.httpURL(group.url.absoluteString) != nil
                      && group.keys.allSatisfy({ $0.utf8.count <= 1024 })
              }) else {
            throw AppError.spider("Node 网页地址、模式或 Cookie 条件无效")
        }
        contract = parsed
    }

    func isComplete(page: URL?, initial: ProviderWebRequest.CookieSnapshot, headers: [URL: String]) -> Bool {
        guard let page else { return false }
        return contract.isComplete(page: page, initial: initial, headers: headers)
    }

    static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased() && port(lhs) == port(rhs)
    }

    @MainActor
    func headers(in profile: NodeWebProfile) async -> [URL: String] {
        var result: [URL: String] = [:]
        for group in groups {
            result[group.url] = await profile.cookieHeader(for: group.url)
        }
        return result
    }
}
