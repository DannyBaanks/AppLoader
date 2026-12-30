import Foundation

/// AppLoader 2: copia de AppLoader firmada como otra app. Solo muestra las apps contenidas que se
/// abren desde su icono de Inicio, para que tengan una ventana aparte. AppLoader sigue siendo la
/// dueña de sus archivos y le presta los de una app cada vez.
public enum Companion {
    /// No empieza como el de AppLoader: varias búsquedas comparan Bundle ID por prefijo.
    public static let bundleID = "dev.isyco.apploader2"
    public static let name = "AppLoader 2"
    public static let scheme = "apploader2"

    public static func isCompanion(bundleId: String?) -> Bool {
        bundleId.map { CatalogApp.matches(installed: $0, original: bundleID) } ?? false
    }

    /// `apploader2://open/<UUID>`, con el préstamo si AppLoader lo está entregando.
    public static func url(for id: UUID, grant: GuestGrant? = nil) throws -> URL {
        var link = scheme + "://open/" + id.uuidString
        if let grant {
            let data = try JSONEncoder().encode(grant).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            link += "?grant=" + data
        }
        guard let url = URL(string: link) else { throw CoreError.validation("No se pudo preparar el enlace.") }
        return url
    }

    public static func parse(_ url: URL) -> (id: UUID, grant: GuestGrant?)? {
        guard url.scheme?.lowercased() == scheme, url.host == "open",
              let id = UUID(uuidString: url.lastPathComponent) else { return nil }
        guard let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "grant" })?.value else { return (id, nil) }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64),
              let grant = try? JSONDecoder().decode(GuestGrant.self, from: data), grant.id == id else { return nil }
        return (id, grant)
    }

    /// Convierte el Info.plist de AppLoader en el de la copia: otra identidad y nada de lo que no usa.
    public static func info(from host: [String: Any]) -> [String: Any] {
        var info = host
        info["CFBundleIdentifier"] = bundleID
        info["CFBundleDisplayName"] = name
        info["CFBundleName"] = name
        info["CFBundleURLTypes"] = [["CFBundleURLName": bundleID, "CFBundleURLSchemes": [scheme]]]
        info["LSApplicationQueriesSchemes"] = ["apploader"]
        // Que una app con música siga sonando al salir.
        info["UIBackgroundModes"] = ["audio"]
        for key in ["BGTaskSchedulerPermittedIdentifiers", "UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace",
                    "UIApplicationShortcutItems", "UTImportedTypeDeclarations", "NSLocalNetworkUsageDescription"] {
            info[key] = nil
        }
        return info
    }
}

/// Permiso para abrir una app contenida: su carpeta y la de sus datos, y ninguna otra.
public struct GuestGrant: Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let folder: String
    public let home: String
    /// Carpetas prestadas: el paquete de la app y sus datos. `permits` lleva el permiso de cada una.
    public let paths: [String]
    public let permits: [String]
    public let icon: Data?

    public init(id: UUID, name: String, folder: String, home: String, paths: [String], permits: [String], icon: Data?) {
        self.id = id
        self.name = name
        self.folder = folder
        self.home = home
        self.paths = paths
        self.permits = permits
        self.icon = icon
    }
}
