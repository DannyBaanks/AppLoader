import Foundation

/// Marcador que lleva dentro el permiso de acceso a una carpeta, para dárselo a otro proceso.
enum GuestBookmark {
    static func make(_ url: URL) throws -> Data {
        // `withSecurityScope` no está expuesto en iOS; es la misma opción que usa el contenedor.
        try url.bookmarkData(options: URL.BookmarkCreationOptions(rawValue: 1 << 11))
    }

    /// Los permisos caducan al reiniciar el iPhone o al reemplazar la app.
    static func isUsable(_ data: Data, file: String?) -> Bool {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else { return false }
        defer { url.stopAccessingSecurityScopedResource() }
        if let file { return FileManager.default.isReadableFile(atPath: url.appendingPathComponent(file).path) }
        return FileManager.default.isWritableFile(atPath: url.path)
    }

    static func path(_ data: Data) -> String? {
        var stale = false
        return try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale).path
    }
}
