import CryptoKit
import Foundation
import Security

struct StoredAppleCredentials: Codable, Sendable {
    let email: String
    let password: String
}

/// Almacena credenciales de Apple ID usando Split-Key Envelope Encryption (AES-256-GCM + HKDF-SHA256):
/// - Clave A (`kek`) en iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
/// - Clave B (`sealKey`) y payload cifrado (`.appleid.sealed`) exclusivamente dentro de
///   `Documents/iLoaderIOS/`, directorio bloqueado por el kernel sandbox de iOS (`EPERM`)
///   para la extensión `LiveProcess.appex` incluso cuando Apple asigna `keychain-access-groups: TEAM.*`.
/// - Nunca deja correo ni contraseña en claro en el Keychain compartido ni en logs.
enum KeychainStore {
    private static let legacyPlaintextService = "dev.isyco.iloaderios.appleid"
    private static let kekService = "dev.isyco.iloaderios.appleid.kek"
    private static let accountKey = "primary"

    private static func adminDirectory() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("iLoaderIOS", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var sealKeyURL: URL {
        adminDirectory().appendingPathComponent(".admin_kc_seal.key")
    }

    private static var sealedCredsURL: URL {
        adminDirectory().appendingPathComponent(".appleid.sealed")
    }

    private static func loadOrCreateKeychainKEK() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: kekService,
            kSecAttrAccount as String: accountKey,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let existing = result as? Data,
           existing.count == 32 {
            return existing
        }

        var raw = Data(count: 32)
        let rc = raw.withUnsafeMutableBytes { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return errSecInternalError }
            return SecRandomCopyBytes(kSecRandomDefault, 32, base)
        }
        guard rc == errSecSuccess else { return nil }

        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: kekService,
            kSecAttrAccount as String: accountKey,
        ]
        SecItemDelete(deleteQuery as CFDictionary)

        var insert = deleteQuery
        insert[kSecValueData as String] = raw
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { return nil }
        return raw
    }

    private static func loadKeychainKEK() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: kekService,
            kSecAttrAccount as String: accountKey,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              data.count == 32 else {
            return nil
        }
        return data
    }

    private static func loadOrCreateLocalSealKey() -> Data? {
        let url = sealKeyURL
        if let existing = try? Data(contentsOf: url), existing.count == 32 {
            return existing
        }
        var raw = Data(count: 32)
        let rc = raw.withUnsafeMutableBytes { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return errSecInternalError }
            return SecRandomCopyBytes(kSecRandomDefault, 32, base)
        }
        guard rc == errSecSuccess else { return nil }
        do {
            try raw.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = true
            var mutableURL = url
            try? mutableURL.setResourceValues(rv)
            return raw
        } catch {
            return nil
        }
    }

    private static func deriveEnvelopeKey(kek: Data, sealKey: Data) -> SymmetricKey {
        var combined = Data(capacity: kek.count + sealKey.count)
        combined.append(kek)
        combined.append(sealKey)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: combined),
            salt: Data("dev.isyco.apploader.splitkey.v1".utf8),
            info: Data("appleid-credentials".utf8),
            outputByteCount: 32
        )
    }

    private static func deleteLegacyPlaintextKeychainItem() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyPlaintextService,
            kSecAttrAccount as String: accountKey,
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func migrateLegacyPlaintextIfPresent() -> StoredAppleCredentials? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyPlaintextService,
            kSecAttrAccount as String: accountKey,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let dict = try? JSONDecoder().decode([String: String].self, from: data),
              let email = dict["email"], !email.isEmpty,
              let password = dict["password"], !password.isEmpty
        else {
            return nil
        }
        // Migrar inmediatamente al almacenamiento sellado y purgar el item en texto plano del Keychain
        if save(email: email, password: password) {
            deleteLegacyPlaintextKeychainItem()
        }
        return StoredAppleCredentials(email: email, password: password)
    }

    static func save(email: String, password: String) -> Bool {
        // Siempre purgar cualquier item legado en claro del Keychain compartido
        deleteLegacyPlaintextKeychainItem()

        guard let kek = loadOrCreateKeychainKEK(),
              let sealKey = loadOrCreateLocalSealKey(),
              let plaintext = try? JSONEncoder().encode(StoredAppleCredentials(email: email, password: password))
        else {
            return false
        }

        let key = deriveEnvelopeKey(kek: kek, sealKey: sealKey)
        guard let sealed = try? AES.GCM.seal(plaintext, using: key),
              let combined = sealed.combined
        else {
            return false
        }

        do {
            let url = sealedCredsURL
            try combined.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = true
            var mutableURL = url
            try? mutableURL.setResourceValues(rv)
            return true
        } catch {
            return false
        }
    }

    static func load() -> StoredAppleCredentials? {
        if let legacy = migrateLegacyPlaintextIfPresent() {
            return legacy
        }
        guard let kek = loadKeychainKEK(),
              let sealKey = try? Data(contentsOf: sealKeyURL),
              sealKey.count == 32,
              let combined = try? Data(contentsOf: sealedCredsURL),
              let box = try? AES.GCM.SealedBox(combined: combined)
        else {
            return nil
        }

        let key = deriveEnvelopeKey(kek: kek, sealKey: sealKey)
        guard let plaintext = try? AES.GCM.open(box, using: key),
              let creds = try? JSONDecoder().decode(StoredAppleCredentials.self, from: plaintext),
              !creds.email.isEmpty, !creds.password.isEmpty
        else {
            return nil
        }
        return creds
    }

    static func hasCredentials() -> Bool {
        load() != nil
    }

    static func clear() {
        deleteLegacyPlaintextKeychainItem()
        let kekQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: kekService,
            kSecAttrAccount as String: accountKey,
        ]
        SecItemDelete(kekQuery as CFDictionary)
        try? FileManager.default.removeItem(at: sealedCredsURL)
        try? FileManager.default.removeItem(at: sealKeyURL)
    }
}
