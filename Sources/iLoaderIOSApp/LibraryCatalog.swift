import Foundation
import UIKit
import iLoaderIOSCore

/// Bibliotecas de otros autores. Todas empiezan apagadas y no se consulta ninguna sin activarla.
@MainActor
final class LibraryCatalog: ObservableObject {
    @Published private(set) var enabled: Set<String>
    @Published private(set) var custom: [LibrarySource]
    @Published private(set) var listings: [String: SourceListing] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var loading: Set<String> = []

    private var loadedAt: [String: Date] = [:]
    private let defaults = UserDefaults.standard
    private static let enabledKey = "librariesEnabled"
    private static let customKey = "librariesCustom"
    private static let maxBytes = 20 << 20
    private static let maxAge: TimeInterval = 3600

    init() {
        enabled = Set(defaults.stringArray(forKey: Self.enabledKey) ?? [])
        custom = defaults.data(forKey: Self.customKey)
            .flatMap { try? JSONDecoder().decode([LibrarySource].self, from: $0) } ?? []
    }

    var all: [LibrarySource] { AppSources.known + custom }
    var active: [LibrarySource] { all.filter { enabled.contains($0.id) } }
    var available: [LibrarySource] { all.filter { !enabled.contains($0.id) } }

    func isCustom(_ source: LibrarySource) -> Bool { custom.contains { $0.id == source.id } }

    func enable(_ source: LibrarySource) {
        enabled.insert(source.id)
        save()
    }

    func disable(_ source: LibrarySource) {
        enabled.remove(source.id)
        listings[source.id] = nil
        errors[source.id] = nil
        loadedAt[source.id] = nil
        save()
    }

    func remove(_ source: LibrarySource) {
        disable(source)
        custom.removeAll { $0.id == source.id }
        save()
    }

    /// Agrega y activa la del enlace. Devuelve `nil` si no es un enlace https válido.
    func add(link: String) -> LibrarySource? {
        guard let url = LibrarySource.parseLink(link) else { return nil }
        if let known = all.first(where: { $0.url == url }) {
            enable(known)
            return known
        }
        let host = url.host ?? url.absoluteString
        let source = LibrarySource(identifier: "", name: host, summary: "Agregada por ti", url: url)
        custom.append(source)
        enable(source)
        return source
    }

    func loadIfStale(_ source: LibrarySource) async {
        if let date = loadedAt[source.id], Date().timeIntervalSince(date) < Self.maxAge { return }
        await load(source)
    }

    func load(_ source: LibrarySource) async {
        guard enabled.contains(source.id), !loading.contains(source.id) else { return }
        loading.insert(source.id)
        defer { loading.remove(source.id) }
        do {
            let listing = try await Self.fetch(source.url)
            // Pudo apagarse mientras respondía.
            guard enabled.contains(source.id) else { return }
            listings[source.id] = listing
            errors[source.id] = nil
            loadedAt[source.id] = Date()
            rename(source, listing)
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { return }
            errors[source.id] = (error as? CoreError)?.localizedDescription ?? "No se pudo consultar \(source.host). Revisa tu conexión."
        }
    }

    private func rename(_ source: LibrarySource, _ listing: SourceListing) {
        guard let idx = custom.firstIndex(where: { $0.id == source.id }), custom[idx].name != listing.name else { return }
        custom[idx] = LibrarySource(identifier: listing.identifier, name: listing.name, summary: source.summary, url: source.url)
        save()
    }

    private func save() {
        defaults.set(enabled.sorted(), forKey: Self.enabledKey)
        defaults.set(try? JSONEncoder().encode(custom), forKey: Self.customKey)
    }

    private static func fetch(_ url: URL) async throws -> SourceListing {
        let request = URLRequest(url: url, timeoutInterval: 30)
        let (file, response) = try await LibraryNetwork.session.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CoreError.validation("\(url.host ?? "La biblioteca") no respondió como se esperaba.")
        }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= maxBytes else { throw CoreError.validation("La lista es demasiado grande.") }
        let version = UIDevice.current.systemVersion
        return try await Task.detached {
            try SourceListing.parse(Data(contentsOf: file), iOSVersion: version)
        }.value
    }
}
