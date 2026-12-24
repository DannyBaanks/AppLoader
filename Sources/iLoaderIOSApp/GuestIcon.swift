import SwiftUI
import UIKit
import iLoaderIOSCore

/// Icono de una app contenida: el que trae su `.app` o, si no trae ninguno, sus iniciales.
@MainActor
enum GuestIcon {
    private static let cache = NSCache<NSString, UIImage>()

    static func bundled(for app: ContainerAppRecord, in bundleURL: URL) -> UIImage? {
        let stamp = app.lastSignedAt?.timeIntervalSince1970 ?? 0
        let key = "\(app.bundleFolderName)|\(app.version)|\(stamp)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = load(from: bundleURL)
                ?? (app.bundleId == "dev.isyco.isymusic" ? UIImage(named: "ISyMusic-180") : nil) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    /// PNG cuadrado y opaco de 180 px, como los iconos de Inicio del iPhone.
    static func homeScreenPNG(for app: ContainerAppRecord, in bundleURL: URL) -> Data {
        let side: CGFloat = 180
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: rect.size, format: format).pngData { ctx in
            if let icon = bundled(for: app, in: bundleURL) {
                icon.draw(in: rect)
                return
            }
            // Un tono fijo por app para distinguir de un vistazo dos iconos con iniciales.
            let hue = app.bundleId.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value } % 360
            UIColor(hue: CGFloat(hue) / 360, saturation: 0.6, brightness: 0.55, alpha: 1).setFill()
            ctx.fill(rect)
            let text = ALAppInitialsIcon.initials(of: app.appName) as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 76, weight: .semibold), .foregroundColor: UIColor.white
            ]
            let size = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: attrs)
        }
    }

    private static func load(from bundleURL: URL) -> UIImage? {
        guard let info = NSDictionary(contentsOf: bundleURL.appendingPathComponent("Info.plist")) as? [String: Any] else {
            return nil
        }
        let names = GuestShortcut.iconNames(info: info)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: bundleURL.path)) ?? []
        for name in names {
            let sizes = files
                .filter { $0.hasPrefix(name) && $0.lowercased().hasSuffix(".png") }
                .compactMap { UIImage(contentsOfFile: bundleURL.appendingPathComponent($0).path) }
            if let best = sizes.max(by: { $0.size.width * $0.scale < $1.size.width * $1.scale }) { return best }
        }
        guard let bundle = Bundle(url: bundleURL) else { return nil }
        return names.lazy.compactMap { UIImage(named: $0, in: bundle, compatibleWith: nil) }.first
    }
}

struct GuestIconView: View {
    let app: ContainerAppRecord
    let bundleURL: URL
    var size: CGFloat = 40

    var body: some View {
        if let icon = GuestIcon.bundled(for: app, in: bundleURL) {
            Image(uiImage: icon)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
                .accessibilityHidden(true)
        } else {
            ALAppInitialsIcon(name: app.appName, size: size)
        }
    }
}

/// Lo primero que se ve al abrir una app contenida: su icono sobre el fondo del sistema.
struct GuestSplash: View {
    let app: ContainerAppRecord?
    let bundleURL: URL?

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            if let app, let bundleURL {
                GuestIconView(app: app, bundleURL: bundleURL, size: 96)
            }
        }
        .accessibilityHidden(true)
    }
}
