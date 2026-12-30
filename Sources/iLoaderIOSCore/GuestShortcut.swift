import Foundation

/// Los enlaces solo identifican una instalación local. No aceptan rutas ni comandos.
public enum GuestShortcut {
    public static func url(for id: UUID) -> URL {
        URL(string: "apploader://open/" + id.uuidString)!
    }

    public static func target(_ url: URL) -> UUID? {
        guard let id = UUID(uuidString: url.lastPathComponent),
              url.absoluteString == self.url(for: id).absoluteString else { return nil }
        return id
    }

    public static func profile(id: UUID, name: String, icon: Data, link: URL? = nil) throws -> Data {
        let identifier = "dev.isyco.apploader.shortcut." + id.uuidString
        let clip: [String: Any] = [
            "PayloadType": "com.apple.webClip.managed", "PayloadVersion": 1,
            "PayloadIdentifier": identifier + ".clip", "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": name, "Label": name, "URL": (link ?? url(for: id)).absoluteString,
            "FullScreen": true, "IsRemovable": true, "Icon": icon, "Precomposed": true
        ]
        let root: [String: Any] = [
            "PayloadType": "Configuration", "PayloadVersion": 1, "PayloadIdentifier": identifier,
            "PayloadUUID": UUID().uuidString, "PayloadDisplayName": name + " · AppLoader",
            "PayloadDescription": "Añade el icono de " + name + " para abrirla con AppLoader en este iPhone.",
            "PayloadRemovalDisallowed": false, "PayloadContent": [clip]
        ]
        return try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }

    /// Respuesta del servidor local que entrega el perfil a Safari. Solo existe esa ruta de un uso.
    public static func httpResponse(to request: Data, path: String, profile: Data) -> Data {
        let line = String(decoding: request.prefix { $0 != 13 && $0 != 10 }, as: UTF8.self)
        let parts = line.split(separator: " ")
        let found = parts.count == 3 && ["GET", "HEAD"].contains(parts[0]) && parts[1] == path
        let body = found ? profile : Data()
        let head = [
            found ? "HTTP/1.1 200 OK" : "HTTP/1.1 404 Not Found",
            "Content-Type: " + (found ? "application/x-apple-aspen-config" : "text/plain"),
            "Content-Length: \(body.count)", "Cache-Control: no-store", "Connection: close", "", ""
        ].joined(separator: "\r\n")
        return Data(head.utf8) + (parts.first == "HEAD" ? Data() : body)
    }

    /// Nombres de icono que declara el Info.plist de una app, del más al menos específico.
    public static func iconNames(info: [String: Any]) -> [String] {
        var names: [String] = []
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            guard let primary = (info[key] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any] else { continue }
            names += (primary["CFBundleIconFiles"] as? [String] ?? []).reversed()
            if let name = primary["CFBundleIconName"] as? String { names.append(name) }
        }
        names += (info["CFBundleIconFiles"] as? [String] ?? []).reversed()
        for key in ["CFBundleIconName", "CFBundleIconFile"] {
            if let name = info[key] as? String { names.append(name) }
        }
        var seen = Set<String>()
        return names.map { $0.lowercased().hasSuffix(".png") ? String($0.dropLast(4)) : $0 }
            .filter { !$0.isEmpty && !$0.contains("/") && seen.insert($0).inserted }
    }
}
