import Foundation

/// Listing a depot never downloads or executes its children.
public struct ConfigurationDepot: Equatable, Sendable {
    public struct Entry: Equatable, Sendable, Identifiable {
        public let id: Int
        public let name: String
        public let url: URL?
        public let issue: String?
    }
    public let source: ConfigurationSource
    public let baseURL: URL?
    public let entries: [Entry]
    public let omittedEntryCount: Int
    public static let maximumEntries = 128

    init(source: ConfigurationSource, baseURL: URL?, values: [JSONValue]) {
        self.source = source; self.baseURL = baseURL
        omittedEntryCount = max(0, values.count - Self.maximumEntries)
        entries = values.prefix(Self.maximumEntries).enumerated().map { index, value in
            let name = value.objectValue?["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = name.isEmpty ? "配置 \(index + 1)" : String(name.prefix(160))
            guard let reference = value.objectValue?["url"]?.stringValue,
                  reference.utf8.count <= 8192,
                  let url = try? ResourceResolver.resolve(reference, relativeTo: baseURL),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false else {
                return Entry(id: index, name: title, url: nil, issue: "入口缺少有效的 HTTP/HTTPS 地址")
            }
            return Entry(id: index, name: title, url: url, issue: nil)
        }
    }

    func association(_ entry: Entry) -> ConfigurationDepotSelection {
        let parent: URL?
        if case .remote(let url) = source { parent = url } else { parent = nil }
        return .init(parentURL: parent, parentName: source.displayName, childURL: entry.url!, childName: entry.name)
    }
}

/// Parent provenance is independent of the selected child's published bytes.
/// Local files retain only their display name; no file access grant is implied.
public struct ConfigurationDepotSelection: Codable, Equatable, Sendable {
    public let parentURL: URL?
    public let parentName: String
    public let childURL: URL
    public let childName: String
    public init(parentURL: URL?, parentName: String, childURL: URL, childName: String) {
        self.parentURL = parentURL; self.parentName = parentName
        self.childURL = childURL; self.childName = childName
    }
}
