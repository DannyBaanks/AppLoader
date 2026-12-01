import Foundation

public struct ApiEnvelope<T: Decodable>: Decodable {
    public let ok: Bool
    public let data: T?
    public let error: String?

    public static func decode(_ json: String) throws -> T {
        guard let raw = json.data(using: .utf8) else {
            throw CoreError.invalidUTF8
        }
        let env = try JSONDecoder().decode(ApiEnvelope<T>.self, from: raw)
        if env.ok, let data = env.data {
            return data
        }
        throw CoreError.backend(env.error ?? "Error desconocido del motor Rust")
    }

    public static func decodeOptional(_ json: String) throws -> T? {
        guard let raw = json.data(using: .utf8) else {
            throw CoreError.invalidUTF8
        }
        let env = try JSONDecoder().decode(ApiEnvelope<T?>.self, from: raw)
        if env.ok {
            return env.data ?? nil
        }
        throw CoreError.backend(env.error ?? "Error desconocido del motor Rust")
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
}

public struct InstallResult: Codable, Equatable, Sendable {
    public let installed: Bool
    public let appName: String
    public let bundleId: String
    public let deviceName: String
    public let deviceUdid: String
}

public struct InstalledAppRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { bundleId }
    public let bundleId: String
    public let appName: String
    public let version: String
    public let ipaLocalPath: String
    public let signedAt: Date
    public let expiresAt: Date
    public let increasedMemoryLimit: Bool

    public init(
        bundleId: String,
        appName: String,
        version: String,
        ipaLocalPath: String,
        signedAt: Date = Date(),
        validityDays: Int = 7,
        increasedMemoryLimit: Bool = false
    ) {
        self.bundleId = bundleId
        self.appName = appName
        self.version = version
        self.ipaLocalPath = ipaLocalPath
        self.signedAt = signedAt
        self.expiresAt = Calendar.current.date(byAdding: .day, value: validityDays, to: signedAt)
            ?? signedAt.addingTimeInterval(TimeInterval(validityDays * 86400))
        self.increasedMemoryLimit = increasedMemoryLimit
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

    public init(
        anisetteUrl: String = "https://mac-ani.jkcoxson.com",
        hostIp: String = "10.7.0.1",
        autoRevokeMaxCerts: Bool = true,
        increasedMemoryLimit: Bool = false,
        savedEmail: String = ""
    ) {
        self.anisetteUrl = anisetteUrl
        self.hostIp = hostIp
        self.autoRevokeMaxCerts = autoRevokeMaxCerts
        self.increasedMemoryLimit = increasedMemoryLimit
        self.savedEmail = savedEmail
    }
}
