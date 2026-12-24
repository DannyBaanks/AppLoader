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

    public static func profile(id: UUID, name: String, icon: Data) throws -> Data {
        let identifier = "dev.isyco.apploader.shortcut." + id.uuidString
        let clip: [String: Any] = [
            "PayloadType": "com.apple.webClip.managed", "PayloadVersion": 1,
            "PayloadIdentifier": identifier + ".clip", "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": name, "Label": name, "URL": url(for: id).absoluteString,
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
}
