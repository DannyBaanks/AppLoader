import Foundation
import notify

/// Distingue «bloqueé el iPhone» de «salí de la app»: para iOS las dos son pasar a segundo plano.
enum ScreenLock {
    private static let token: Int32 = {
        var token: Int32 = NOTIFY_TOKEN_INVALID
        _ = notify_register_check("com.apple.springboard.lockstate", &token)
        return token
    }()

    static var isLocked: Bool {
        var state: UInt64 = 0
        return notify_get_state(token, &state) == NOTIFY_STATUS_OK && state != 0
    }
}
