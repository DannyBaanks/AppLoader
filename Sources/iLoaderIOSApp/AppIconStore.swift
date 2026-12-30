import CryptoKit
import UIKit

/// Iconos sacados de los `.ipa` guardados. Abrir un `.ipa` es lento: cada uno se lee una vez y
/// el resultado queda en Caches.
@MainActor
final class AppIconStore {
    static let shared = AppIconStore()
    static let side: CGFloat = 180

    /// `nil` guardado: ese archivo no trae icono.
    private var known: [String: UIImage?] = [:]
    private var running: [String: Task<UIImage?, Never>] = [:]

    func icon(ofIPA path: String) async -> UIImage? {
        guard let key = Self.key(for: path) else { return nil }
        if let hit = known[key] { return hit }
        let task = running[key] ?? Task.detached(priority: .utility) { Self.read(path, key: key) }
        running[key] = task
        let image = await task.value
        running[key] = nil
        known[key] = .some(image)
        return image
    }

    /// Cambia si el archivo se reemplaza por otro con el mismo nombre.
    private nonisolated static func key(for path: String) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let text = "\((path as NSString).lastPathComponent)|\(size)|\(modified)"
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func read(_ path: String, key: String) -> UIImage? {
        let files = FileManager.default
        let folder = files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("IconosDeApps", isDirectory: true)
        let saved = folder.appendingPathComponent(key + ".png")
        if let image = UIImage(contentsOfFile: saved.path) { return image }

        let work = files.temporaryDirectory.appendingPathComponent("Icono-" + UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: work) }
        guard (try? files.createDirectory(at: work, withIntermediateDirectories: true)) != nil,
              let names = try? RustBridge.extractIcon(ipaPath: path, destDir: work.path), !names.isEmpty,
              let source = GuestIcon.load(from: work) else { return nil }
        // Se dibuja aquí: la imagen original apunta a archivos que se borran al salir.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let box = CGRect(x: 0, y: 0, width: side, height: side)
        let png = UIGraphicsImageRenderer(size: box.size, format: format).pngData { _ in source.draw(in: box) }
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        try? png.write(to: saved, options: .atomic)
        return UIImage(data: png)
    }
}
