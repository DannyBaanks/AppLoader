import Foundation

public enum ExecutionModality: String, Codable, Equatable, CaseIterable, Sendable {
    case native
    case container

    public var label: String {
        switch self {
        case .native: return "Nativa (iOS)"
        case .container: return "Contenedor (LiveContainer)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .native: return "Nativa"
        case .container: return "Contenedor"
        }
    }
}

public enum UnifiedLibraryFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "Todas"
    case native = "Nativas"
    case container = "Contenedores"
    case needsRenewal = "Renovar"
    case hasErrors = "Errores"

    public var id: String { rawValue }
}

public enum ContainerAppStatus: Codable, Equatable, Sendable {
    case ready
    case needsResign(String)
    case interrupted(String)
    case error(String)

    public var displayLabel: String {
        switch self {
        case .ready:
            return "Lista en contenedor (LiveProcess)"
        case .needsResign(let reason):
            return "Requiere refirmado: \(reason)"
        case .interrupted(let stage):
            return "Operación interrumpida (\(stage)) — recuperable"
        case .error(let msg):
            return "Error: \(msg)"
        }
    }

    public var needsAttention: Bool {
        switch self {
        case .ready: return false
        case .needsResign, .interrupted, .error: return true
        }
    }

    public var isError: Bool {
        switch self {
        case .error, .interrupted: return true
        case .ready, .needsResign: return false
        }
    }
}

public struct ExtractedGuestInfo: Codable, Equatable, Sendable {
    public let appName: String
    public let bundleId: String
    public let version: String
    public let shortVersion: String
    public let executable: String
    public let executablePath: String
    public let destAppDir: String
    public let unpackedBytes: UInt64
    public let hasExtensions: Bool
    public let extensionNames: [String]
    public let isEncryptedFairplay: Bool

    public var displayVersion: String {
        if !shortVersion.isEmpty && !version.isEmpty && shortVersion != version {
            return "\(shortVersion) (\(version))"
        }
        return !shortVersion.isEmpty ? shortVersion : version
    }
}

public struct GuestSignResult: Codable, Equatable, Sendable {
    public let signed: Bool
    public let teamId: String
    public let certSerial: String
    public let signedFilesCount: Int
}

public struct ActiveCertificateStatus: Codable, Equatable, Sendable {
    public let hasActiveCert: Bool
    public let teamId: String
    public let certSerial: String
    public let machineName: String
    public let activeCertsCount: Int
}

public struct ContainerAppRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { bundleFolderName }
    public let bundleId: String
    public var appName: String
    public var version: String
    public let bundleFolderName: String
    public let dataUUID: String
    public let keychainGroupId: Int
    public var importedAt: Date
    public var lastLaunchedAt: Date?
    public var lastSignedAt: Date?
    public var signedCertSerial: String?
    public var signedTeamId: String?
    public var sizeBytes: UInt64
    public var sourceIpaBackupPath: String
    public var iconRelativePath: String?
    public var hasExtensions: Bool
    public var extensionNames: [String]
    public var status: ContainerAppStatus
    public var lastError: String?
    public var compatibilityNotes: [String]

    public init(
        bundleId: String,
        appName: String,
        version: String,
        bundleFolderName: String,
        dataUUID: String = UUID().uuidString,
        keychainGroupId: Int = 1,
        importedAt: Date = Date(),
        lastLaunchedAt: Date? = nil,
        lastSignedAt: Date? = nil,
        signedCertSerial: String? = nil,
        signedTeamId: String? = nil,
        sizeBytes: UInt64 = 0,
        sourceIpaBackupPath: String = "",
        iconRelativePath: String? = nil,
        hasExtensions: Bool = false,
        extensionNames: [String] = [],
        status: ContainerAppStatus = .ready,
        lastError: String? = nil,
        compatibilityNotes: [String] = []
    ) {
        self.bundleId = bundleId
        self.appName = appName
        self.version = version
        self.bundleFolderName = bundleFolderName
        self.dataUUID = dataUUID
        self.keychainGroupId = max(1, min(127, keychainGroupId))
        self.importedAt = importedAt
        self.lastLaunchedAt = lastLaunchedAt
        self.lastSignedAt = lastSignedAt
        self.signedCertSerial = signedCertSerial
        self.signedTeamId = signedTeamId
        self.sizeBytes = sizeBytes
        self.sourceIpaBackupPath = sourceIpaBackupPath
        self.iconRelativePath = iconRelativePath
        self.hasExtensions = hasExtensions
        self.extensionNames = extensionNames
        self.status = status
        self.lastError = lastError
        self.compatibilityNotes = compatibilityNotes
    }

    public var formattedSize: String {
        let mb = Double(sizeBytes) / (1024.0 * 1024.0)
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        let kb = Double(sizeBytes) / 1024.0
        return String(format: "%.0f KB", max(1.0, kb))
    }

    public func needsResign(activeCertSerial: String?) -> Bool {
        if case .needsResign = status { return true }
        guard let active = activeCertSerial, !active.isEmpty else { return false }
        guard let signed = signedCertSerial, !signed.isEmpty else { return true }
        return signed.caseInsensitiveCompare(active) != .orderedSame
    }
}

public struct OperationJournalEntry: Codable, Equatable, Sendable {
    public let operationKind: String
    public let targetBundleId: String
    public let targetName: String
    public let modality: ExecutionModality
    public let stage: String
    public let startedAt: Date
    public let backupIpaPath: String?
    /// Distingue entre clones con el mismo Bundle ID. Falta en diarios de versiones anteriores.
    public let targetFolderName: String?

    public init(
        operationKind: String,
        targetBundleId: String,
        targetName: String,
        modality: ExecutionModality,
        stage: String,
        startedAt: Date = Date(),
        backupIpaPath: String? = nil,
        targetFolderName: String? = nil
    ) {
        self.operationKind = operationKind
        self.targetBundleId = targetBundleId
        self.targetName = targetName
        self.modality = modality
        self.stage = stage
        self.startedAt = startedAt
        self.backupIpaPath = backupIpaPath
        self.targetFolderName = targetFolderName
    }
}

public struct ModalityCompatibility: Equatable, Sendable {
    public let supported: Bool
    public let blockingReason: String?
    public let warnings: [String]

    public init(supported: Bool, blockingReason: String? = nil, warnings: [String] = []) {
        self.supported = supported
        self.blockingReason = blockingReason
        self.warnings = warnings
    }
}

public struct IpaCompatibilityReport: Equatable, Sendable {
    public let native: ModalityCompatibility
    public let container: ModalityCompatibility
    public let exportSigned: ModalityCompatibility

    public static func evaluate(meta: IpaMetadata, deviceIOSVersion: String? = nil) -> IpaCompatibilityReport {
        if meta.isEncryptedFairplay {
            let reason = "El binario está cifrado con FairPlay DRM (App Store). AppLoader no elude FairPlay; usa un IPA propio o descifrado con autorización."
            return IpaCompatibilityReport(
                native: ModalityCompatibility(supported: false, blockingReason: reason),
                container: ModalityCompatibility(supported: false, blockingReason: reason),
                exportSigned: ModalityCompatibility(supported: false, blockingReason: reason)
            )
        }

        var nativeWarnings: [String] = []
        var containerWarnings: [String] = [
            "Ejecución contenida en proceso aislado LiveProcess (JIT-less): separación lógica de datos entre invitados; sin notificaciones push remotas ni widgets nativos en SpringBoard."
        ]

        if meta.hasExtensions {
            let extList = meta.extensionNames.joined(separator: ", ")
            nativeWarnings.append("Incluye \(meta.extensionNames.count) extensión(es) (\(extList)); cuentan dentro del cupo semanal de App IDs en cuentas gratuitas.")
            containerWarnings.append("Incluye \(meta.extensionNames.count) extensión(es) (\(extList)); las extensiones del sistema (widgets, Share, VPN) no se registran en iOS dentro del contenedor.")
        }

        if let devVer = deviceIOSVersion, !devVer.isEmpty, !meta.minOs.isEmpty,
           compareVersions(devVer, meta.minOs) < 0 {
            let verWarn = "Requiere iOS \(meta.minOs), superior a la versión detectada (\(devVer))."
            nativeWarnings.append(verWarn)
            containerWarnings.append(verWarn)
        }

        if meta.executable.isEmpty {
            let execErr = "Info.plist no declara CFBundleExecutable."
            return IpaCompatibilityReport(
                native: ModalityCompatibility(supported: false, blockingReason: execErr),
                container: ModalityCompatibility(supported: false, blockingReason: execErr),
                exportSigned: ModalityCompatibility(supported: false, blockingReason: execErr)
            )
        }

        return IpaCompatibilityReport(
            native: ModalityCompatibility(supported: true, warnings: nativeWarnings),
            container: ModalityCompatibility(supported: true, warnings: containerWarnings),
            exportSigned: ModalityCompatibility(supported: true, warnings: [])
        )
    }

    private static func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        let a = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let b = rhs.split(separator: ".").map { Int($0) ?? 0 }
        let n = max(a.count, b.count)
        for i in 0..<n {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av < bv ? -1 : 1 }
        }
        return 0
    }
}

public enum GuestDataFolder {
    /// LiveContainer enlaza `tmp` con la carpeta temporal del proceso invitado, que AppLoader no puede
    /// leer, y por eso iOS no logra comprimir los datos. Cada arranque vuelve a crear el enlace.
    /// Una carpeta `tmp` real no se toca.
    public static func removeTemporaryLink(in dataURL: URL) throws {
        let tmp = dataURL.appendingPathComponent("tmp").path
        let type = try? FileManager.default.attributesOfItem(atPath: tmp)[.type] as? FileAttributeType
        guard type == .typeSymbolicLink else { return }
        try FileManager.default.removeItem(atPath: tmp)
    }
}

public enum ContainerSlotAllocator {
    /// Asigna el primer `keychainGroupId` libre en `1...127` para aislar el llavero virtual
    /// de cada aplicación contenida dentro de `com.kdt.livecontainer.shared.<N>`.
    public static func nextKeychainGroupId(used: [Int]) -> Int {
        let usedSet = Set(used)
        for candidate in 1...127 where !usedSet.contains(candidate) {
            return candidate
        }
        return 1
    }

    /// Genera un nombre seguro de carpeta para el bundle `.app` del invitado.
    public static func bundleFolderName(bundleId: String) -> String {
        let safe = Validators.sanitizeFilename(bundleId)
        return safe.hasSuffix(".app") ? safe : "\(safe).app"
    }

    /// App que actualiza un `.ipa` importado desde la biblioteca. Un clon comparte Bundle ID con la
    /// original pero vive en otra carpeta; solo se actualiza desde sus propios detalles.
    public static func importTarget(bundleId: String, in apps: [ContainerAppRecord]) -> ContainerAppRecord? {
        let folder = bundleFolderName(bundleId: bundleId)
        return apps.first { $0.bundleFolderName == folder }
    }
}
