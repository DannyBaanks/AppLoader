import Foundation

public struct ApiEnvelope<T: Decodable>: Decodable {
    public let ok: Bool
    public let data: T?
    public let error: String?

    private var failure: CoreError {
        let message = error ?? "Error desconocido del motor Rust"
        if T.self == LoginInfo.self {
            return .backend(ErrorTranslator.appleLogin(message))
        }
        return .backend(ErrorTranslator.humanize(message))
    }

    public static func decode(_ json: String) throws -> T {
        guard let raw = json.data(using: .utf8) else {
            throw CoreError.invalidUTF8
        }
        let env = try JSONDecoder().decode(ApiEnvelope<T>.self, from: raw)
        if env.ok, let data = env.data {
            return data
        }
        throw env.failure
    }

    public static func decodeOptional(_ json: String) throws -> T? {
        guard let raw = json.data(using: .utf8) else {
            throw CoreError.invalidUTF8
        }
        let env = try JSONDecoder().decode(ApiEnvelope<T>.self, from: raw)
        if env.ok {
            return env.data
        }
        throw env.failure
    }
}

public enum CoreError: Error, LocalizedError, Equatable {
    case invalidUTF8
    case backend(String)
    case validation(String)

    public var errorDescription: String? {
        switch self {
        case .invalidUTF8:
            return "Respuesta UTF-8 inválida del motor nativo"
        case .backend(let msg):
            return msg
        case .validation(let msg):
            return msg
        }
    }
}

public struct IpaMetadata: Codable, Equatable, Sendable {
    public let appName: String
    public let bundleId: String
    public let version: String
    public let shortVersion: String
    public let minOs: String
    public let executable: String
    public let sizeBytes: UInt64
    public let estimatedUnpackedBytes: UInt64
    public let hasExtensions: Bool
    public let extensionNames: [String]
    public let isEncryptedFairplay: Bool
    public let appLoaderPayloadSha256: String?

    public init(
        appName: String,
        bundleId: String,
        version: String,
        shortVersion: String,
        minOs: String,
        executable: String,
        sizeBytes: UInt64,
        estimatedUnpackedBytes: UInt64 = 0,
        hasExtensions: Bool = false,
        extensionNames: [String] = [],
        isEncryptedFairplay: Bool = false,
        appLoaderPayloadSha256: String? = nil
    ) {
        self.appName = appName
        self.bundleId = bundleId
        self.version = version
        self.shortVersion = shortVersion
        self.minOs = minOs
        self.executable = executable
        self.sizeBytes = sizeBytes
        self.estimatedUnpackedBytes = estimatedUnpackedBytes
        self.hasExtensions = hasExtensions
        self.extensionNames = extensionNames
        self.isEncryptedFairplay = isEncryptedFairplay
        self.appLoaderPayloadSha256 = appLoaderPayloadSha256
    }

    private enum CodingKeys: String, CodingKey {
        case appName, bundleId, version, shortVersion, minOs, executable, sizeBytes
        case estimatedUnpackedBytes, hasExtensions, extensionNames, isEncryptedFairplay, appLoaderPayloadSha256
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.appName = try c.decode(String.self, forKey: .appName)
        self.bundleId = try c.decode(String.self, forKey: .bundleId)
        self.version = try c.decode(String.self, forKey: .version)
        self.shortVersion = try c.decode(String.self, forKey: .shortVersion)
        self.minOs = try c.decode(String.self, forKey: .minOs)
        self.executable = try c.decode(String.self, forKey: .executable)
        self.sizeBytes = try c.decode(UInt64.self, forKey: .sizeBytes)
        self.estimatedUnpackedBytes = try c.decodeIfPresent(UInt64.self, forKey: .estimatedUnpackedBytes) ?? sizeBytes
        self.hasExtensions = try c.decodeIfPresent(Bool.self, forKey: .hasExtensions) ?? false
        self.extensionNames = try c.decodeIfPresent([String].self, forKey: .extensionNames) ?? []
        self.isEncryptedFairplay = try c.decodeIfPresent(Bool.self, forKey: .isEncryptedFairplay) ?? false
        self.appLoaderPayloadSha256 = try c.decodeIfPresent(String.self, forKey: .appLoaderPayloadSha256)
    }

    public var displayVersion: String {
        if !shortVersion.isEmpty && !version.isEmpty && shortVersion != version {
            return "\(shortVersion) (\(version))"
        }
        return !shortVersion.isEmpty ? shortVersion : version
    }

    public var formattedSize: String {
        let mb = Double(sizeBytes) / (1024.0 * 1024.0)
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        let kb = Double(sizeBytes) / 1024.0
        return String(format: "%.0f KB", max(1.0, kb))
    }
}

public struct PairingSummary: Codable, Equatable, Sendable {
    public let udid: String
    public let hostId: String
    public let systemBuid: String
    public let wifiMac: String
    public let hasEscrowBag: Bool
}

public struct DeviceProbeInfo: Codable, Equatable, Sendable {
    public let name: String
    public let udid: String
    public let productType: String
    public let iosVersion: String
    public let hostIp: String
}

public struct LoginInfo: Codable, Equatable, Sendable {
    public let email: String
    public let teamId: String
    public let teamName: String
}

public struct CertInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: String { serialNumber }
    public let name: String
    public let certificateId: String
    public let serialNumber: String
    public let machineName: String
}

public struct AppIdItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { appIdId }
    public let appIdId: String
    public let name: String
    public let identifier: String
    public let expirationDate: String
}

public struct AppIdsPayload: Codable, Equatable, Sendable {
    public let availableQuantity: Int64
    public let maxQuantity: Int64
    public let appIds: [AppIdItem]
}

public struct SignResult: Codable, Equatable, Sendable {
    public let signedIpaPath: String
    public let appName: String
    public let bundleId: String
    public let expiresAt: String?

    public init(signedIpaPath: String, appName: String, bundleId: String, expiresAt: String? = nil) {
        self.signedIpaPath = signedIpaPath
        self.appName = appName
        self.bundleId = bundleId
        self.expiresAt = expiresAt
    }
}

public struct InstallResult: Codable, Equatable, Sendable {
    public let installed: Bool
    public let appName: String
    public let bundleId: String
    public let deviceName: String
    public let deviceUdid: String
    public let expiresAt: String?

    public init(
        installed: Bool,
        appName: String,
        bundleId: String,
        deviceName: String,
        deviceUdid: String,
        expiresAt: String? = nil
    ) {
        self.installed = installed
        self.appName = appName
        self.bundleId = bundleId
        self.deviceName = deviceName
        self.deviceUdid = deviceUdid
        self.expiresAt = expiresAt
    }
}

public struct FastRefreshResult: Codable, Equatable, Sendable {
    public let refreshed: Bool
    public let bundleId: String
    public let matchedAppId: String
    public let matchedAppIds: [String]
    public let profilesInstalled: Int
    public let deviceName: String
    public let deviceUdid: String
    public let profileBytes: Int
    public let expiresAt: String?

    private enum CodingKeys: String, CodingKey {
        case refreshed, bundleId, matchedAppId, matchedAppIds, profilesInstalled
        case deviceName, deviceUdid, profileBytes, expiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.refreshed = try c.decode(Bool.self, forKey: .refreshed)
        self.bundleId = try c.decode(String.self, forKey: .bundleId)
        self.matchedAppId = try c.decode(String.self, forKey: .matchedAppId)
        self.matchedAppIds = try c.decodeIfPresent([String].self, forKey: .matchedAppIds) ?? [matchedAppId]
        self.profilesInstalled = try c.decodeIfPresent(Int.self, forKey: .profilesInstalled) ?? max(1, matchedAppIds.count)
        self.deviceName = try c.decode(String.self, forKey: .deviceName)
        self.deviceUdid = try c.decode(String.self, forKey: .deviceUdid)
        self.profileBytes = try c.decode(Int.self, forKey: .profileBytes)
        self.expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt)
    }
}

public struct InstalledAppRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { bundleId }
    public let bundleId: String
    public var appName: String
    public var version: String
    public var ipaLocalPath: String
    public var signedAt: Date
    public var expiresAt: Date
    public var expiryIsFromProfile: Bool
    public var increasedMemoryLimit: Bool
    public var autoRenewAuthorized: Bool
    public var isSelfApp: Bool
    public var lastAttemptAt: Date?
    public var lastAttemptResult: RenewalOutcome
    public var nextCheckAt: Date?

    public init(
        bundleId: String,
        appName: String,
        version: String,
        ipaLocalPath: String,
        signedAt: Date = Date(),
        expiresAt: Date? = nil,
        validityDays: Int = 7,
        expiryIsFromProfile: Bool = false,
        increasedMemoryLimit: Bool = false,
        autoRenewAuthorized: Bool = false,
        isSelfApp: Bool = false,
        lastAttemptAt: Date? = nil,
        lastAttemptResult: RenewalOutcome = .never,
        nextCheckAt: Date? = nil
    ) {
        self.bundleId = bundleId
        self.appName = appName
        self.version = version
        self.ipaLocalPath = ipaLocalPath
        self.signedAt = signedAt
        if let realExpiry = expiresAt {
            self.expiresAt = realExpiry
        } else {
            self.expiresAt = Calendar.current.date(byAdding: .day, value: validityDays, to: signedAt)
                ?? signedAt.addingTimeInterval(TimeInterval(validityDays * 86400))
        }
        self.expiryIsFromProfile = expiryIsFromProfile
        self.increasedMemoryLimit = increasedMemoryLimit
        self.autoRenewAuthorized = autoRenewAuthorized
        self.isSelfApp = isSelfApp
        self.lastAttemptAt = lastAttemptAt
        self.lastAttemptResult = lastAttemptResult
        self.nextCheckAt = nextCheckAt
    }

    private enum CodingKeys: String, CodingKey {
        case bundleId, appName, version, ipaLocalPath, signedAt, expiresAt
        case expiryIsFromProfile, increasedMemoryLimit, autoRenewAuthorized
        case isSelfApp, lastAttemptAt, lastAttemptResult, nextCheckAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.bundleId = try c.decode(String.self, forKey: .bundleId)
        self.appName = try c.decode(String.self, forKey: .appName)
        self.version = try c.decode(String.self, forKey: .version)
        self.ipaLocalPath = try c.decode(String.self, forKey: .ipaLocalPath)
        self.signedAt = try c.decode(Date.self, forKey: .signedAt)
        self.expiresAt = try c.decode(Date.self, forKey: .expiresAt)
        self.expiryIsFromProfile = try c.decodeIfPresent(Bool.self, forKey: .expiryIsFromProfile) ?? false
        self.increasedMemoryLimit = try c.decodeIfPresent(Bool.self, forKey: .increasedMemoryLimit) ?? false
        self.autoRenewAuthorized = try c.decodeIfPresent(Bool.self, forKey: .autoRenewAuthorized) ?? false
        self.isSelfApp = try c.decodeIfPresent(Bool.self, forKey: .isSelfApp) ?? false
        self.lastAttemptAt = try c.decodeIfPresent(Date.self, forKey: .lastAttemptAt)
        self.lastAttemptResult = try c.decodeIfPresent(RenewalOutcome.self, forKey: .lastAttemptResult) ?? .never
        self.nextCheckAt = try c.decodeIfPresent(Date.self, forKey: .nextCheckAt)
    }

    public func remainingSeconds(from now: Date = Date()) -> TimeInterval {
        expiresAt.timeIntervalSince(now)
    }

    public func remainingDays(from now: Date = Date()) -> Int {
        let secs = remainingSeconds(from: now)
        if secs <= 0 { return 0 }
        return Int(ceil(secs / 86400.0))
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        remainingSeconds(from: now) <= 0
    }

    public func expiryLabel(from now: Date = Date()) -> String {
        let secs = remainingSeconds(from: now)
        if secs <= 0 { return "Expirada" }
        let hours = Int(secs / 3600)
        if hours < 24 {
            return "\(max(1, hours)) h restantes"
        }
        let days = Int(ceil(secs / 86400.0))
        return days == 1 ? "1 día restante" : "\(days) días restantes"
    }
}

public struct AnisettePreset: Equatable, Identifiable, Sendable {
    public var id: String { url }
    public let name: String
    public let url: String

    public static let defaults: [AnisettePreset] = [
        AnisettePreset(name: "Jkcoxson (mac-ani.jkcoxson.com)", url: "https://mac-ani.jkcoxson.com"),
        AnisettePreset(name: "iLoader (ani.iloader.app)", url: "https://ani.iloader.app"),
        AnisettePreset(name: "SideStore (new.ani.sidestore.io)", url: "https://new.ani.sidestore.io"),
    ]
}

public struct SideloadSettings: Codable, Equatable, Sendable {
    public var anisetteUrl: String
    public var hostIp: String
    public var autoRevokeMaxCerts: Bool
    public var increasedMemoryLimit: Bool
    public var savedEmail: String
    /// Restaurar automáticamente las apps incluidas en el IPA (p. ej. WDA) cuando
    /// falten en la biblioteca. Requiere pairing y sesión Apple ID; el intento es
    /// silencioso si no se cumplen los requisitos.
    public var autoRestoreBundledApps: Bool

    public init(
        anisetteUrl: String = "https://mac-ani.jkcoxson.com",
        hostIp: String = "10.7.0.1",
        autoRevokeMaxCerts: Bool = false,
        increasedMemoryLimit: Bool = false,
        savedEmail: String = "",
        autoRestoreBundledApps: Bool = true
    ) {
        self.anisetteUrl = anisetteUrl
        self.hostIp = hostIp
        self.autoRevokeMaxCerts = autoRevokeMaxCerts
        self.increasedMemoryLimit = increasedMemoryLimit
        self.savedEmail = savedEmail
        self.autoRestoreBundledApps = autoRestoreBundledApps
    }

    private enum CodingKeys: String, CodingKey {
        case anisetteUrl, hostIp, autoRevokeMaxCerts, increasedMemoryLimit, savedEmail
        case autoRestoreBundledApps
    }

    /// Decodificación tolerante: un `iloader_state.json` previo sin la clave
    /// `autoRestoreBundledApps` (o sin cualquier clave futura) conserva el resto.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.anisetteUrl = try c.decodeIfPresent(String.self, forKey: .anisetteUrl)
            ?? "https://mac-ani.jkcoxson.com"
        self.hostIp = try c.decodeIfPresent(String.self, forKey: .hostIp) ?? "10.7.0.1"
        self.autoRevokeMaxCerts = try c.decodeIfPresent(Bool.self, forKey: .autoRevokeMaxCerts) ?? false
        self.increasedMemoryLimit = try c.decodeIfPresent(Bool.self, forKey: .increasedMemoryLimit) ?? false
        self.savedEmail = try c.decodeIfPresent(String.self, forKey: .savedEmail) ?? ""
        self.autoRestoreBundledApps = try c.decodeIfPresent(Bool.self, forKey: .autoRestoreBundledApps) ?? true
    }
}
