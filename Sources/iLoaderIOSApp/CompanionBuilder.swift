import Foundation
import UIKit
import iLoaderIOSCore

/// Hace la copia a partir del propio AppLoader instalado: no hay que descargar nada.
enum CompanionBuilder {
    static func build(to ipa: URL) throws {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent("AppLoader2-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }

        let app = work.appendingPathComponent("AppLoader2.app", isDirectory: true)
        try files.copyItem(at: Bundle.main.bundleURL, to: app)
        let plugin = app.appendingPathComponent("PlugIns/LiveProcess.appex", isDirectory: true)
        guard files.fileExists(atPath: plugin.path) else {
            throw CoreError.validation("Esta compilación de AppLoader no incluye apps dentro de AppLoader.")
        }
        // La firma y el perfil son de AppLoader; las apps incluidas solo las instala AppLoader.
        for folder in [app, plugin] {
            for name in ["_CodeSignature", "embedded.mobileprovision", "SC_Info"] {
                try? files.removeItem(at: folder.appendingPathComponent(name))
            }
        }
        for name in try files.contentsOfDirectory(atPath: app.path) where name.hasSuffix(".ipa") {
            try files.removeItem(at: app.appendingPathComponent(name))
        }

        try rewrite(app.appendingPathComponent("Info.plist"), Companion.info)
        try rewrite(plugin.appendingPathComponent("Info.plist")) { info in
            var info = info
            info["CFBundleIdentifier"] = Companion.bundleID + ".LiveProcess"
            return info
        }
        try badge(app.appendingPathComponent("AppIcon.png"))
        try? files.removeItem(at: ipa)
        try RustBridge.zipApp(app, to: ipa)
    }

    private static func rewrite(_ url: URL, _ change: ([String: Any]) -> [String: Any]) throws {
        guard let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any] else {
            throw CoreError.validation("No se pudo leer la información de AppLoader.")
        }
        let data = try PropertyListSerialization.data(fromPropertyList: change(info), format: .binary, options: 0)
        try data.write(to: url, options: .atomic)
    }

    /// Un «2» en la esquina para distinguir las dos en el selector de apps.
    private static func badge(_ url: URL) throws {
        guard let icon = UIImage(contentsOfFile: url.path) else { return }
        let side: CGFloat = 1024
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let png = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { _ in
            icon.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
            let disc = CGRect(x: 590, y: 590, width: 340, height: 340)
            UIColor.white.setFill()
            UIBezierPath(ovalIn: disc).fill()
            let text = "2" as NSString
            let style: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 250, weight: .bold), .foregroundColor: UIColor.black
            ]
            let size = text.size(withAttributes: style)
            text.draw(at: CGPoint(x: disc.midX - size.width / 2, y: disc.midY - size.height / 2), withAttributes: style)
        }
        try png.write(to: url, options: .atomic)
    }
}
