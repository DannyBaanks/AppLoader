import Foundation
import notify
import iLoaderIOSCore

/// Dice a la otra app qué proceso tiene abierto cada invitado. Dos procesos sobre los mismos datos
/// los dañarían. iOS guarda el valor mientras viva la app que lo publicó.
@MainActor
enum GuestBeacon {
    enum Owner: String { case appLoader = "1", companion = "2" }

    private static var tokens: [UUID: Int32] = [:]

    static func publish(_ guest: UUID, pid: Int, in owner: Owner) {
        if tokens[guest] == nil {
            var token: Int32 = NOTIFY_TOKEN_INVALID
            guard notify_register_check(name(guest, owner), &token) == NOTIFY_STATUS_OK else { return }
            tokens[guest] = token
        }
        if let token = tokens[guest] { notify_set_state(token, UInt64(pid)) }
    }

    /// No hace falta borrar el valor al cerrar: se comprueba que el proceso exista.
    static func isOpen(_ guest: UUID, in owner: Owner) -> Bool {
        var token: Int32 = NOTIFY_TOKEN_INVALID
        guard notify_register_check(name(guest, owner), &token) == NOTIFY_STATUS_OK else { return false }
        defer { notify_cancel(token) }
        var state: UInt64 = 0
        guard notify_get_state(token, &state) == NOTIFY_STATUS_OK, let pid = pid_t(exactly: state), pid > 0 else { return false }
        return getpgid(pid) > 0 || errno == EPERM
    }

    private static func name(_ guest: UUID, _ owner: Owner) -> String {
        "dev.isyco.apploader.guest.\(owner.rawValue).\(guest.uuidString)"
    }
}
