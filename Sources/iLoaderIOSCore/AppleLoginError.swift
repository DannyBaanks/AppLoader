import Foundation

extension ErrorTranslator {
    /// El informe de isideload puede contener URLs, cabeceras y datos de la cuenta.
    /// Solo salen textos locales y códigos de campos de error reconocidos.
    static func appleLogin(_ raw: String) -> String {
        // El motor anterior ya devolvía este mensaje local sin adjuntos.
        if raw == "Credenciales inválidas" { return "Credenciales inválidas" }
        let report = raw.lowercased()
        func has(_ needles: String...) -> Bool { needles.contains(where: report.contains) }

        // rootcause imprime primero el contexto exterior y al final la causa.
        // No usar números sueltos (pueden ser la línea de Rust o el código 2FA).
        func lastCode(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let last = regex.matches(in: report, range: NSRange(report.startIndex..., in: report)).last,
                  let range = Range(last.range(at: 1), in: report) else { return nil }
            return String(report[range])
        }
        let apple = lastCode(#"\b(?:(?:auth|developer) error |sms 2fa (?:request|code submission) failed \(code )(-?[0-9]{1,5})\b"#)
        let http = lastCode(#"\b(?:http(?:/\d(?:\.\d)?)?(?: status(?: (?:client|server) error)?)?|status code|received)[: ]+\(?([45][0-9]{2})\b"#)
        let unknownMethod = has("cannot submit code without knowing which method to use")
        let twoFactor = unknownMethod || has("2fa", "two-factor", "verification code") || apple == "-21669"
        let anisette = has("anisette", "provisioning socket", "machineprovisioning", "/v3/get_headers", "/v3/client_info")

        let stage: String
        if anisette {
            stage = "Verificación con Anisette"
        } else if twoFactor {
            stage = "Verificación en dos pasos (2FA)"
        } else if has("equipo developer") {
            stage = "Consulta del equipo Developer"
        } else if has("developersession", "app token request") {
            stage = "Sesión de Apple Developer"
        } else if has("proof login", "spd from login") {
            stage = "Verificación de contraseña"
        } else if has("initial login") {
            stage = "Solicitud inicial a Apple"
        } else {
            stage = "Inicio de sesión con Apple ID"
        }
        let codes = [apple.map { "Apple \($0)" }, http.map { "HTTP \($0)" }].compactMap { $0 }
        let heading = codes.isEmpty ? stage : "\(stage) (\(codes.joined(separator: ", ")))"

        let advice: String
        if apple == "-29004" && has("initial login") {
            advice = "Apple rechazó el entorno antes de comprobar la contraseña. Revisa la versión de AppLoader y la configuración de Anisette."
        } else if apple == "-20970" && has("initial login") {
            advice = "Apple rechazó la solicitud antes de comprobar la contraseña. Revisa el correo y la versión de AppLoader."
        } else if http == "429" || has("429 too many requests") {
            advice = "Demasiadas solicitudes. Espera un rato antes de volver a intentarlo."
        } else if apple == "-20101" || has("invalidcredentials", "incorrect password", "apple id or password was incorrect") {
            advice = "Revisa el correo y la contraseña de tu cuenta Apple."
        } else if has("timed out", "timeout", "dns error", "connection refused", "connection reset",
                      "network is unreachable", "no route to host", "not connected to the internet") {
            advice = "Falló la conexión. Comprueba el acceso a Internet y vuelve a intentarlo."
        } else if anisette {
            advice = "Revisa el servidor en Ajustes → Cuenta Apple → Opciones avanzadas. Si el fallo persiste, prueba otro servidor de confianza."
        } else if unknownMethod {
            advice = "No se pudo elegir el método de verificación. Revisa los dispositivos de confianza de tu cuenta Apple."
        } else if has("additional authentication required") {
            advice = "Apple solicita un paso adicional. Revisa los avisos de tu cuenta Apple en Ajustes del iPhone."
        } else if has("no 2fa code provided", "no 2fa method selected") {
            advice = "La verificación quedó pendiente. Inicia sesión desde Ajustes → Cuenta Apple para completarla."
        } else if http?.first == "5" {
            advice = "El servicio devolvió un error. Inténtalo más tarde."
        } else if twoFactor {
            advice = "Revisa tu dispositivo de confianza o los SMS. Si hace falta, solicita un nuevo código."
        } else if !codes.isEmpty {
            advice = "La solicitud falló. Si se repite, indica esta etapa y el código al pedir ayuda."
        } else {
            advice = "La operación falló sin indicar la causa. Vuelve a intentarlo desde Ajustes → Cuenta Apple."
        }
        return "\(heading). \(advice)"
    }
}
