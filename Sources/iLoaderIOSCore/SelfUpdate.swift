import Foundation

/// La firma del iPhone modifica el paquete. El hash del contenido anterior
/// a la firma permite reconocer la compilación después de reiniciar.
public struct SelfUpdate: Codable, Equatable, Sendable, Identifiable {
    public static let bundleID = "dev.isyco.iloaderios"
    public let payload: String
    public let archive: String
    public let version: String
    public var id: String { archive }

    public init(meta: IpaMetadata, sha256: String) throws {
        guard meta.bundleId == Self.bundleID, meta.executable == "iLoaderIOS",
              !meta.isEncryptedFairplay, meta.extensionNames.contains("LiveProcess.appex"),
              let hash = meta.appLoaderPayloadSha256, Self.valid(hash), Self.valid(sha256) else {
            throw CoreError.validation("Elige un IPA unificado de AppLoader con huella de compilación y LiveProcess.")
        }
        self.payload = hash
        self.archive = sha256
        self.version = meta.displayVersion
    }

    public static func valid(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public func matchesInstalled(payload running: String, receipt: SelfUpdate?) -> Bool {
        guard running == payload else { return false }
        // Tras la primera instalación externa solo conocemos la huella del contenido.
        guard let receipt, receipt.payload == running else { return true }
        return receipt.archive == archive
    }
}
