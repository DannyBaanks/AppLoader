import Foundation

public struct AppLibraryState: Codable, Equatable, Sendable {
    public var settings: SideloadSettings
    public var renewalSettings: RenewalSettings
    public var installedApps: [InstalledAppRecord]
    public var pairingFilePath: String?
    public var pendingSelfRenewal: SelfRenewalCheckpoint?

    public init(
        settings: SideloadSettings = SideloadSettings(),
        renewalSettings: RenewalSettings = RenewalSettings(),
        installedApps: [InstalledAppRecord] = [],
        pairingFilePath: String? = nil,
        pendingSelfRenewal: SelfRenewalCheckpoint? = nil
    ) {
        self.settings = settings
        self.renewalSettings = renewalSettings
        self.installedApps = installedApps
        self.pairingFilePath = pairingFilePath
        self.pendingSelfRenewal = pendingSelfRenewal
    }

    private enum CodingKeys: String, CodingKey {
        case settings, renewalSettings, installedApps, pairingFilePath, pendingSelfRenewal
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.settings = try c.decodeIfPresent(SideloadSettings.self, forKey: .settings) ?? SideloadSettings()
        self.renewalSettings = try c.decodeIfPresent(RenewalSettings.self, forKey: .renewalSettings) ?? RenewalSettings()
        self.installedApps = try c.decodeIfPresent([InstalledAppRecord].self, forKey: .installedApps) ?? []
        self.pairingFilePath = try c.decodeIfPresent(String.self, forKey: .pairingFilePath)
        self.pendingSelfRenewal = try c.decodeIfPresent(SelfRenewalCheckpoint.self, forKey: .pendingSelfRenewal)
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
            var merged = record
            // Preservar autorización individual de autorrenovación si ya existía
            if !record.autoRenewAuthorized && state.installedApps[idx].autoRenewAuthorized {
                merged.autoRenewAuthorized = true
            }
            if state.installedApps[idx].isSelfApp {
                merged.isSelfApp = true
            }
            state.installedApps[idx] = merged
        } else {
            state.installedApps.insert(record, at: 0)
        }
        state.installedApps.sort { lhs, rhs in
            if lhs.isSelfApp != rhs.isSelfApp {
                return lhs.isSelfApp
            }
            return lhs.signedAt > rhs.signedAt
        }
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
