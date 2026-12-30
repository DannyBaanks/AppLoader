import Foundation

/// Permiso de acceso a una carpeta que se le puede dar a otra app.
///
/// Un marcador de `URL` no sirve para esto: iOS lo ata a la app que lo creó y a cualquier otra le
/// responde que no tiene autorización. El permiso que lleva dentro no tiene esa atadura.
@MainActor
enum GuestPermit {
    private typealias Issue = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UInt32) -> UnsafeMutablePointer<CChar>?
    private typealias Consume = @convention(c) (UnsafePointer<CChar>) -> Int64

    /// Cada permiso se activa una sola vez y dura lo que viva este proceso.
    private static var active: Set<String> = []

    static func make(_ folder: URL) throws -> String {
        guard let issue = symbol("sandbox_extension_issue_file", as: Issue.self),
              let token = issue("com.apple.app-sandbox.read-write", folder.path, 0) else {
            throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: folder.path])
        }
        defer { free(token) }
        return String(cString: token)
    }

    /// Los permisos caducan al reiniciar el iPhone; por eso también se comprueba la carpeta.
    static func activate(_ permit: String, folder: String) -> Bool {
        if !active.contains(permit) {
            guard let consume = symbol("sandbox_extension_consume", as: Consume.self), consume(permit) >= 0 else { return false }
            active.insert(permit)
        }
        return access(folder, R_OK | W_OK) == 0
    }

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        // RTLD_DEFAULT
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
    }
}
