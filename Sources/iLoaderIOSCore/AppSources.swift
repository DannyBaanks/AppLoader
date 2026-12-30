import Foundation

/// Biblioteca de apps de otros autores en el formato de AltStore y SideStore.
/// No es nuestra ni la revisamos: solo se consulta si la persona la activa.
public struct LibrarySource: Codable, Equatable, Identifiable, Sendable {
    public var id: String { url.absoluteString }
    public let identifier: String
    public let name: String
    public let summary: String
    public let url: URL

    public init(identifier: String, name: String, summary: String, url: URL) {
        self.identifier = identifier
        self.name = name
        self.summary = summary
        self.url = url
    }

    /// Dominio que se consulta al activarla.
    public var host: String { url.host ?? url.absoluteString }

    /// Lee un enlace escrito o pegado. Acepta `altstore://source?url=…` y exige https.
    public static func parseLink(_ text: String) -> URL? {
        var link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parts = URLComponents(string: link),
           ["altstore", "sidestore"].contains(parts.scheme?.lowercased() ?? ""), parts.host == "source",
           let inner = parts.queryItems?.first(where: { $0.name == "url" })?.value {
            link = inner
        }
        if !link.contains("://") { link = "https://" + link }
        guard let url = SourceApp.secureURL(link), url.host?.contains(".") == true, url.user == nil else { return nil }
        return url
    }
}

public enum AppSources {
    public static let known = [
        known("eu.pokemmo.altstore", "PokeMMO", "El juego en línea, de sus autores", "https://pokemmo.com/altstore/"),
        known("com.utmapp.repos.UTM", "UTM", "Máquinas virtuales", "https://alt.getutm.app"),
        known("me.oatmealdome.altstore", "DolphiniOS", "Emulador de GameCube y Wii", "https://altstore.oatmealdome.me"),
        known("com.provenance-emu.provenance.altstore", "Provenance", "Emulador de varias consolas",
              "https://provenance-emu.com/apps.json"),
        known("com.rileytestut.AltStore", "AltStore", "Delta y Clip", "https://apps.altstore.io/"),
        known("com.sidestoreapps.community", "Comunidad SideStore", "Selección del equipo de SideStore",
              "https://community-apps.sidestore.io/sidecommunity.json"),
    ]

    private static func known(_ id: String, _ name: String, _ summary: String, _ url: String) -> LibrarySource {
        LibrarySource(identifier: id, name: name, summary: summary, url: URL(string: url)!)
    }
}

/// Contenido de una biblioteca que sirve en este iPhone.
public struct SourceListing: Equatable, Sendable {
    public let name: String
    public let identifier: String
    public let apps: [SourceApp]
    /// Apps que no se muestran: de pago por Patreon, incompatibles o mal descritas.
    public let omitted: Int

    /// - Parameter reserved: decide qué Bundle ID no puede ofrecer un tercero (los de nuestras apps).
    public static func parse(_ data: Data, iOSVersion: String,
                             reserved: (String) -> Bool = AppCatalog.isOurs) throws -> SourceListing {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = root["apps"] as? [Any] else {
            throw CoreError.validation("El enlace no contiene una biblioteca de apps.")
        }
        var seen = Set<String>()
        let apps = entries.compactMap { entry -> SourceApp? in
            guard let app = SourceApp(json: entry, iOSVersion: iOSVersion), !reserved(app.bundleId),
                  seen.insert(app.bundleId.lowercased()).inserted else { return nil }
            return app
        }
        return SourceListing(name: SourceApp.text(root["name"]) ?? "Biblioteca",
                             identifier: SourceApp.text(root["identifier"]) ?? "",
                             apps: apps, omitted: entries.count - apps.count)
    }
}

public struct SourceApp: Equatable, Identifiable, Sendable {
    public var id: String { bundleId }
    public let name: String
    public let developer: String
    public let summary: String
    public let bundleId: String
    public let iconURL: URL?
    public let version: String
    public let date: String
    public let downloadURL: URL
    /// 0 si la biblioteca no lo dice.
    public let sizeBytes: Int
    /// La mayoría de las bibliotecas no publica huella: sin ella solo se comprueba el Bundle ID.
    public let sha256: String?
    public let minOS: String?
    private let build: String

    init?(json: Any, iOSVersion: String) {
        guard let app = json as? [String: Any], app["patreon"] == nil,
              let name = Self.text(app["name"]),
              let bundleId = Self.text(app["bundleIdentifier"]), Self.isBundleId(bundleId) else { return nil }
        // Las listas viejas describen una sola versión en la propia app.
        let versions = (app["versions"] as? [Any]).flatMap { $0.isEmpty ? nil : $0 } ?? [app]
        guard let release = versions.lazy.compactMap({ Release(json: $0, iOSVersion: iOSVersion) }).first else {
            return nil
        }
        self.name = name
        self.bundleId = bundleId
        developer = Self.text(app["developerName"]) ?? ""
        summary = Self.text(app["subtitle"]) ?? Self.text(app["localizedDescription"]) ?? ""
        iconURL = Self.text(app["iconURL"]).flatMap(Self.secureURL)
        version = release.version
        build = release.build
        date = release.date
        downloadURL = release.url
        sizeBytes = release.size
        sha256 = release.sha256
        minOS = release.minOS
    }

    /// Más estricto que en nuestras apps: `com.utmapp.UTM` no es `com.utmapp.UTM.otra`.
    /// El equipo que añade la firma tiene siempre diez letras mayúsculas o números.
    public func matches(installedBundleId id: String) -> Bool {
        func isTeam(_ text: Substring) -> Bool {
            text.count == 10 && text.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
        }
        if id == bundleId { return true }
        if id.hasPrefix(bundleId + ".") { return isTeam(id.dropFirst(bundleId.count + 1)) }
        return id.hasPrefix("XTL-") && id.hasSuffix("." + bundleId)
            && isTeam(id.dropFirst(4).dropLast(bundleId.count + 1))
    }

    /// Prefijo de las copias locales de esta app bajadas de esa biblioteca.
    public func filePrefix(in source: LibrarySource) -> String {
        Self.filePrefix + bundleId + "-" + Self.mark(source.id) + "-"
    }

    /// La versión de la lista puede no coincidir con la del `.ipa`, así que lo instalado
    /// se reconoce por el nombre del archivo, que resume versión y enlace.
    public func fileName(in source: LibrarySource) -> String {
        filePrefix(in: source) + Self.mark([version, build, downloadURL.absoluteString].joined(separator: "\n")) + ".ipa"
    }

    public static let filePrefix = "Biblioteca-"

    /// - Parameter installedFile: ruta o nombre del `.ipa` del que salió la app; `nil` si no está instalada.
    public func status(installedFile: String?, in source: LibrarySource) -> CatalogStatus {
        guard let installedFile else { return .notInstalled }
        let file = installedFile.split(separator: "/").last.map(String.init) ?? ""
        if file == fileName(in: source) { return .current }
        return file.hasPrefix(filePrefix(in: source)) ? .outdated : .custom
    }

    private struct Release {
        let version: String
        let build: String
        let date: String
        let url: URL
        let size: Int
        let sha256: String?
        let minOS: String?

        init?(json: Any, iOSVersion: String) {
            guard let item = json as? [String: Any], let version = SourceApp.text(item["version"]),
                  let url = SourceApp.text(item["downloadURL"]).flatMap(SourceApp.secureURL) else { return nil }
            if let platform = SourceApp.text(item["platform"]), platform.lowercased() != "ios" { return nil }
            minOS = SourceApp.text(item["minOSVersion"])
            if let minOS, CatalogVersion.isNewer(minOS, than: iOSVersion) { return nil }
            if let maxOS = SourceApp.text(item["maxOSVersion"]), CatalogVersion.isNewer(iOSVersion, than: maxOS) { return nil }
            // Una huella ilegible no se trata como «sin huella»: no se podría comprobar lo que promete.
            sha256 = SourceApp.text(item["sha256"])?.lowercased()
            if let sha256, !SelfUpdate.valid(sha256) { return nil }
            self.version = version
            self.url = url
            build = SourceApp.text(item["buildVersion"]) ?? ""
            date = SourceApp.text(item["date"]) ?? SourceApp.text(item["versionDate"]) ?? ""
            size = max(0, (item["size"] as? NSNumber)?.intValue ?? 0)
        }
    }

    static func text(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    static func secureURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// Forma parte del nombre de un archivo: solo los caracteres que Apple permite.
    private static func isBundleId(_ text: String) -> Bool {
        text.contains(".") && !text.hasPrefix(".") && text.count <= 155
            && text.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || "0123456789.-".unicodeScalars.contains($0)) }
    }

    /// FNV-1a de 64 bits: distingue versiones, no protege nada.
    private static func mark(_ text: String) -> String {
        let hash = text.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }
}
