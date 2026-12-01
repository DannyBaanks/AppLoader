import Foundation
import Security

struct StoredAppleCredentials: Sendable {
    let email: String
    let password: String
}

/// Almacena credenciales de Apple ID exclusivamente en iOS Keychain
/// (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) para permitir reautenticación
/// silenciosa en renovaciones oportunistas sin escribir secretos en JSON ni logs.
enum KeychainStore {
    private static let service = "dev.isyco.iloaderios.appleid"
    private static let accountKey = "primary"

    static func save(email: String, password: String) -> Bool {
        let payload: [String: String] = ["email": email, "password": password]
        guard let data = try? JSONEncoder().encode(payload) else { return false }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey,
        ]
        SecItemDelete(query as CFDictionary)

        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(insert as CFDictionary, nil)
        return status == errSecSuccess
    }

    static func load() -> StoredAppleCredentials? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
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
        return StoredAppleCredentials(email: email, password: password)
    }

    static func hasCredentials() -> Bool {
        load() != nil
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
