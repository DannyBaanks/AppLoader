import Foundation
import iLoaderIOSCore

/// Un `.ipa` publicado por nosotros o por una biblioteca. Nada llega a la carpeta de apps sin comprobarse.
struct CatalogDownload {
    let name: String
    let url: URL
    let fileName: String
    /// El archivo debe declarar exactamente este Bundle ID.
    let bundleId: String
    /// `nil`: quien lo publica no da huella y solo se puede comprobar el Bundle ID.
    let sha256: String?
    /// 0 si no se conoce.
    let sizeBytes: Int

    func run(into folder: URL, onProgress: @escaping @MainActor (Double) -> Void) async throws -> (URL, IpaMetadata) {
        let dest = folder.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: dest.path), let meta = try? await verified(dest) { return (dest, meta) }

        try checkSpace(in: folder)
        let progress = DownloadProgress(expectedBytes: Int64(sizeBytes)) { fraction in
            Task { @MainActor in onProgress(fraction) }
        }
        let (temp, response) = try await URLSession.shared.download(from: url, delegate: progress)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CoreError.validation("\(url.host ?? "El servidor") no entregó el archivo. Inténtalo más tarde.")
        }
        let meta = try await verified(temp)
        try Task.checkCancellation()
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: temp, to: dest)
        return (dest, meta)
    }

    private func verified(_ file: URL) async throws -> IpaMetadata {
        if let sha256 {
            guard await FileFingerprint.sha256(of: file) == sha256 else {
                throw CoreError.validation("El archivo no coincide con el publicado y se descartó.")
            }
        }
        let meta = try await Task.detached { try RustBridge.inspectIPA(path: file.path) }.value
        guard meta.bundleId == bundleId else {
            throw CoreError.validation("El archivo contiene otra app (\(meta.bundleId)) y se descartó.")
        }
        return meta
    }

    /// El `.ipa` y su contenido ya descomprimido conviven un rato.
    private func checkSpace(in folder: URL) throws {
        guard sizeBytes > 0,
              let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage else { return }
        let needed = Int64(sizeBytes) * 3
        guard free < needed else { return }
        let text = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
        throw CoreError.validation("Necesitas unos \(text) libres para bajarla y prepararla.")
    }
}
