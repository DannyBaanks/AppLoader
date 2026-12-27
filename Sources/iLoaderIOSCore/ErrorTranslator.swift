import Foundation

public enum ErrorTranslator {
    /// Traduce errores técnicos de Apple, iOS (`installation_proxy`, `afcd`, `lockdownd`),
    /// Anisette y `isideload` a mensajes claros en español sin exponer rutas internas ni secretos.
    public static func humanize(_ raw: String) -> String {
        let lower = raw.lowercased()

        if lower.contains("error al iniciar sesión en apple id") || lower.contains("failed to log in to apple id") {
            return appleLogin(raw)
        }

        if lower.contains("no space left on device")
            || lower.contains("code=28")
            || lower.contains("falta de espacio")
            || lower.contains("ixuserpresentableerrordomain code=11")
        {
            return "Sin espacio suficiente en el iPhone para instalar la app. Libera al menos 500 MB en Configuración → General → Espacio del iPhone e inténtalo de nuevo."
        }

        if lower.contains("maximum number of installed")
            || lower.contains("free provisioning profile has reached")
            || lower.contains("maximum number of apps")
            || lower.contains("3 apps")
        {
            return "Alcanzaste el límite de 3 apps firmadas activas de una cuenta Apple gratuita. Elimina o desactiva una app firmada antes de instalar otra."
        }

        if lower.contains("maximum number of certificates")
            || lower.contains("7460")
            || lower.contains("too many certificates")
        {
            return "Tu cuenta Apple ya alcanzó el límite de certificados de desarrollo. Por seguridad, iLoader no revoca certificados automáticamente al renovar; revoca uno manualmente en Cuenta → Certificados."
        }

        if lower.contains("maximum number of app ids")
            || lower.contains("10 app ids")
            || lower.contains("exceeds the maximum number of app ids")
        {
            return "Alcanzaste el límite semanal de 10 App IDs de una cuenta Apple gratuita. Espera a que expire alguno o reutiliza una app ya registrada."
        }

        if lower.contains("finishmachineprovisioning")
            || lower.contains("anisette")
            || (lower.contains("401") && lower.contains("gsa.apple.com"))
        {
            return "El servidor Anisette no pudo autenticar con Apple. Cambia de servidor Anisette en Cuenta (ej. mac-ani.jkcoxson.com o ani.iloader.app) y pulsa «Reiniciar datos de Anisette»."
        }

        if lower.contains("invalidcredentials")
            || lower.contains("-20101")
            || lower.contains("apple id or password was incorrect")
            || lower.contains("incorrect password")
        {
            return "Correo o contraseña de Apple ID incorrectos. Verifica tus credenciales en la pestaña Cuenta."
        }

        if lower.contains("invalidhostid")
            || lower.contains("escrowbag")
            || lower.contains("pairing file inválido")
            || lower.contains("pairrecord")
        {
            return "El archivo .mobiledevicepairing es inválido o caducó. Reimpórtalo en Ajustes."
        }

        if lower.contains("connection refused")
            || lower.contains("timed out")
            || lower.contains("network is unreachable")
            || lower.contains("host is down")
            || lower.contains("no route to host")
            || lower.contains("device socket io failed")
            || lower.contains("broken pipe")
            || lower.contains("connection reset")
        {
            return "No se pudo mantener conexión con el iPhone (túnel local/VPN). Verifica que LocalDevVPN (o StosVPN) esté activo en 10.7.0.1 con Wi-Fi encendido y que el iPhone esté desbloqueado."
        }

        if lower.contains("memory") || lower.contains("jetsam") || lower.contains("cannot allocate") {
            return "Memoria RAM insuficiente en el dispositivo durante el proceso. Cierra otras apps en segundo plano e inténtalo de nuevo."
        }

        if lower.contains("developer mode") || lower.contains("modo de desarrollador") {
            return "Activa el Modo de desarrollador en Ajustes → Privacidad y seguridad → Modo de desarrollador."
        }

        if lower.contains("429 too many requests") {
            return "Apple está frenando los inicios de sesión de tu cuenta por ahora. Espera un rato antes de volver a intentarlo."
        }

        // Fallback: limpiar rutas de compilación de Cargo (/home/.../.cargo/...)
        let cleanedLines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t│●")) }
            .filter { line in
                !line.isEmpty
                    && !line.contains("/.cargo/registry/")
                    && !line.hasPrefix("├")
                    && !line.hasPrefix("╰")
                    && line != "|"
            }
        // La causa concreta (código HTTP, fallo de red) siempre viene al final de la cadena.
        let shown = cleanedLines.count > 3 ? cleanedLines.prefix(2) + cleanedLines.suffix(1) : cleanedLines
        let summary = shown.joined(separator: " — ")
        return summary.isEmpty ? "Ocurrió un error inesperado durante la operación." : summary
    }
}
