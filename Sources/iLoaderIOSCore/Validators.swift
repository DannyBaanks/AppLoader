import Foundation

public enum Validators {
    public static func validateEmail(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed.contains("@"), trimmed.contains(".") else {
            throw CoreError.validation("Introduce un Apple ID (correo) válido.")
        }
        return trimmed
    }

    public static func normalizeAnisetteURL(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "https://mac-ani.jkcoxson.com"
        }
        // RemoteV3 añade /v3/... a la URL base, sin quitar las barras finales.
        let base = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URLComponents(string: base),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else {
            throw CoreError.validation("Usa la URL base del servidor Anisette, sin credenciales ni parámetros.")
        }
        var normalized = url
        normalized.scheme = scheme
        while normalized.percentEncodedPath.hasSuffix("/") { normalized.percentEncodedPath.removeLast() }
        guard let result = normalized.string else {
            throw CoreError.validation("Revisa la URL del servidor Anisette.")
        }
        return result
    }

    public static func validateHostIP(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "10.7.0.1"
        }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ part in
            guard let num = Int(part), num >= 0, num <= 255 else { return false }
            return String(num) == part
        }) else {
            throw CoreError.validation("IP del dispositivo inválida (ej. 10.7.0.1 para LocalDevVPN/StosVPN).")
        }
        return trimmed
    }

    public static func sanitizeTwoFactorCode(_ raw: String) throws -> String {
        let digits = raw.filter { $0.isNumber }
        guard digits.count == 6 else {
            throw CoreError.validation("El código 2FA de Apple debe tener exactamente 6 dígitos.")
        }
        return digits
    }

    public static func sanitizeFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let mapped = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let s = String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        return s.isEmpty ? "app" : s
    }
}
