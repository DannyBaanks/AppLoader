import Foundation

public struct AppLibraryState: Codable, Equatable, Sendable {
    public var settings: SideloadSettings
    public var installedApps: [InstalledAppRecord]
    public var pairingFilePath: String?

    public init(
        settings: SideloadSettings = SideloadSettings(),
        installedApps: [InstalledAppRecord] = [],
        pairingFilePath: String? = nil
    ) {
        self.settings = settings
        self.installedApps = installedApps
        self.pairingFilePath = pairingFilePath
    }
}

public final class AppLibraryStore {
    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("iloader_state.json")
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601
    }

    public func load() -> AppLibraryState {
        guard let data = try? Data(contentsOf: fileURL),
              var state = try? decoder.decode(AppLibraryState.self, from: data) else {
            return AppLibraryState()
        }
        let deprecatedHosts = ["https://ani.sidestore.io", "https://ani.f00d.dev", "https://ani.846969.xyz"]
        if deprecatedHosts.contains(state.settings.anisetteUrl) {
            state.settings.anisetteUrl = "https://mac-ani.jkcoxson.com"
        }
        return state
    }

    public func save(_ state: AppLibraryState) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try encoder.encode(state)
        try data.write(to: fileURL, options: .atomic)
    }

    public func upsertInstalledApp(_ record: InstalledAppRecord) throws -> AppLibraryState {
        var state = load()
        if let idx = state.installedApps.firstIndex(where: { $0.bundleId == record.bundleId }) {
            state.installedApps[idx] = record
        } else {
            state.installedApps.insert(record, at: 0)
        }
        state.installedApps.sort { $0.signedAt > $1.signedAt }
        try save(state)
        return state
    }

    public func removeInstalledApp(bundleId: String) throws -> AppLibraryState {
        var state = load()
        state.installedApps.removeAll { $0.bundleId == bundleId }
        try save(state)
        return state
    }
}
