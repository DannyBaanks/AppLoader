import Foundation

/// App propia que se publica como `.ipa` sin firmar en los Releases de su repositorio de GitHub.
/// Cada persona la firma en su iPhone con su cuenta de Apple.
public struct CatalogApp: Equatable, Identifiable, Sendable {
    public var id: String { bundleId }
    public let name: String
    public let summary: String
    /// `dueño/repositorio` en GitHub.
    public let repo: String
    /// El `.ipa` descargado debe declarar exactamente este Bundle ID.
    public let bundleId: String
    public let allowsPrerelease: Bool

    public init(name: String, summary: String, repo: String, bundleId: String, allowsPrerelease: Bool) {
        self.name = name
        self.summary = summary
        self.repo = repo
        self.bundleId = bundleId
        self.allowsPrerelease = allowsPrerelease
    }

    public var isAppLoader: Bool { bundleId == SelfUpdate.bundleID }

    public var releasesURL: URL { URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=30")! }

    /// La firma añade el equipo al Bundle ID: `{bid}.{team}` o `XTL-{team}.{bid}`.
    public func matches(installedBundleId id: String) -> Bool {
        Self.matches(installed: id, original: bundleId)
    }

    public static func matches(installed id: String, original: String) -> Bool {
        id == original || id.hasPrefix(original + ".") || id.hasSuffix("." + original)
    }

    /// Nombre de la copia local. Lleva la huella para no pisar el `.ipa` de la versión instalada.
    public func fileName(for release: CatalogRelease) -> String {
        filePrefix + release.sha256.prefix(16) + ".ipa"
    }

    public var filePrefix: String { "Catalogo-" + bundleId + "-" }
}

public enum AppCatalog {
    /// Un tercero no puede ofrecer algo que reemplace una app nuestra y reciba sus datos.
    public static func isOurs(_ bundleId: String) -> Bool {
        let id = bundleId.lowercased()
        return id.hasPrefix("dev.isyco.") || id.hasPrefix("dev.isypocket.")
            || (apps + [appLoader]).map(\.bundleId).contains { $0.lowercased() == id }
            || BundledAppCatalog.all.contains { $0.sourceBundleId.lowercased() == id }
    }

    public static let appLoader = CatalogApp(
        name: "AppLoader", summary: "Esta app",
        repo: "DannyBaanks/AppLoader", bundleId: SelfUpdate.bundleID, allowsPrerelease: false
    )

    public static let apps = [
        CatalogApp(name: "ISyCode Móvil", summary: "Conversa con GUS y tus agentes",
                   repo: "DannyBaanks/iSyCodeMovil", bundleId: "dev.iyscode.movil", allowsPrerelease: true),
        CatalogApp(name: "ISyMusic", summary: "Tu música, sin conexión",
                   repo: "DannyBaanks/ISyMusic", bundleId: "dev.isyco.isymusic", allowsPrerelease: true),
        CatalogApp(name: "ISyWebKit", summary: "Navegador para YouTube Music",
                   repo: "DannyBaanks/ISyWebKit", bundleId: "dev.isyco.isywebkit", allowsPrerelease: true),
    ]
}

/// Un `.ipa` publicado que se puede comprobar: sin huella SHA-256 de GitHub no se ofrece.
public struct CatalogRelease: Equatable, Sendable {
    public let tag: String
    public let publishedAt: Date
    public let downloadURL: URL
    public let sizeBytes: Int
    public let sha256: String

    /// `v0.3.0` → `0.3.0`. Las etiquetas de CI (`ci-286-1`) no son una versión.
    public var version: String? {
        let raw = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return CatalogVersion.parts(raw) == nil ? nil : raw
    }

    public var label: String { version ?? tag }

    /// Publicaciones con `.ipa` utilizable, de la más nueva a la más vieja.
    public static func parse(_ data: Data, for app: CatalogApp) throws -> [CatalogRelease] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([Payload].self, from: data).compactMap { release in
            guard !release.draft, app.allowsPrerelease || !release.prerelease,
                  let published = release.published_at else { return nil }
            let usable = release.assets.compactMap { asset -> CatalogRelease? in
                guard asset.name.lowercased().hasSuffix(".ipa"), asset.state == "uploaded", asset.size > 0,
                      let digest = asset.digest, digest.hasPrefix("sha256:"),
                      SelfUpdate.valid(String(digest.dropFirst(7))),
                      let url = URL(string: asset.browser_download_url), url.scheme == "https",
                      url.host == "github.com",
                      url.path.lowercased().hasPrefix("/\(app.repo)/releases/download/".lowercased())
                else { return nil }
                return CatalogRelease(tag: release.tag_name, publishedAt: published, downloadURL: url,
                                      sizeBytes: asset.size, sha256: String(digest.dropFirst(7)))
            }
            // Con dos `.ipa` en el mismo Release no hay forma de saber cuál es la app.
            return usable.count == 1 ? usable[0] : nil
        }
        .sorted { $0.publishedAt > $1.publishedAt }
    }

    private struct Payload: Decodable {
        struct Asset: Decodable {
            let name: String
            let state: String
            let size: Int
            let digest: String?
            let browser_download_url: String
        }
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let published_at: Date?
        let assets: [Asset]
    }
}

public enum CatalogStatus: Equatable, Sendable {
    case notInstalled
    /// Es la última publicada.
    case current
    /// Es una publicación anterior, o su versión es menor.
    case outdated
    /// No coincide con ninguna publicación: compilación propia o importada de otro lado.
    case custom

    /// Se decide por huella, porque dos compilaciones de CI pueden llevar la misma versión.
    /// - Parameter installedSHA256: huella del `.ipa` del que salió la app, si se conserva.
    public static func of(installedVersion: String?, installedSHA256: String?,
                          releases: [CatalogRelease]) -> CatalogStatus {
        guard let installedVersion else { return .notInstalled }
        guard let latest = releases.first else { return .custom }
        if let installedSHA256 {
            if installedSHA256 == latest.sha256 { return .current }
            if releases.contains(where: { $0.sha256 == installedSHA256 }) { return .outdated }
        }
        if let published = latest.version, CatalogVersion.isNewer(published, than: installedVersion) { return .outdated }
        return .custom
    }
}

public enum CatalogVersion {
    /// Acepta `0.6.6` y también `0.6.6 (11)`, como se muestra en la biblioteca.
    static func parts(_ text: String) -> [Int]? {
        let fields = text.prefix { $0 != " " }.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !fields.isEmpty, fields.allSatisfy({ $0 != nil }) else { return nil }
        return fields.compactMap { $0 }
    }

    public static func isNewer(_ candidate: String, than installed: String) -> Bool {
        guard var a = parts(candidate), var b = parts(installed) else { return false }
        while a.count < b.count { a.append(0) }
        while b.count < a.count { b.append(0) }
        return b.lexicographicallyPrecedes(a)
    }
}
