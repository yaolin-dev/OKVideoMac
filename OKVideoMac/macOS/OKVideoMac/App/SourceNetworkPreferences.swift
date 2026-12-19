import Foundation
import OKVideoCore
import OKVideoPersistence

/// Choices are local to a configuration identity, never written into its source bytes.
struct SourceNetworkPreferences {
    let defaults: UserDefaults
    private func key(_ id: UUID) -> String { "configuration.network.v1." + id.uuidString.lowercased() }

    func load(_ id: UUID) throws -> ConfigurationNetworkSelection {
        guard defaults.object(forKey: key(id)) != nil else { return .init() }
        do {
            guard let data = defaults.data(forKey: key(id)) else { throw CocoaError(.coderReadCorrupt) }
            return try JSONDecoder().decode(ConfigurationNetworkSelection.self, from: data)
        }
        catch { throw AppError.configuration("此源的本地网络选项无法读取，请重新保存网络设置") }
    }

    func save(_ selection: ConfigurationNetworkSelection, record: StoredConfiguration) throws {
        try save(selection, record: record, configuration: AppState.configurationContent(for: record))
    }

    func save(_ selection: ConfigurationNetworkSelection, record: StoredConfiguration,
              configuration: FongMiConfiguration) throws {
        _ = try ConfigurationNetworkPolicy.resolve(configuration, selection: selection, baseURL: record.baseURL)
        defaults.set(try JSONEncoder().encode(selection), forKey: key(record.id))
    }

    func capture(record: StoredConfiguration, configuration: FongMiConfiguration) -> Result<ConfigurationNetworkPolicy, Error> {
        Result { try ConfigurationNetworkPolicy.resolve(configuration, selection: load(record.id), baseURL: record.baseURL) }
    }
}
