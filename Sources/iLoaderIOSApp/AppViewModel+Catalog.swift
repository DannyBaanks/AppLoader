import Foundation
import UIKit
import iLoaderIOSCore

/// Dónde vive una app del catálogo. La misma puede estar en los dos lugares a la vez.
enum CatalogPlace {
    case container
    case iPhone
}

struct CatalogEntry: Equatable {
    var releases: [CatalogRelease] = []
    var container: CatalogStatus = .notInstalled
    var iPhone: CatalogStatus = .notInstalled

    var latest: CatalogRelease? { releases.first }
    var hasUpdate: Bool { container == .outdated || iPhone == .outdated }
    var outdatedPlaces: [CatalogPlace] {
        (container == .outdated ? [.container] : []) + (iPhone == .outdated ? [.iPhone] : [])
    }
}

// MARK: - Nuestras apps, desde los Releases de GitHub

extension AppViewModel {
    /// GitHub permite 60 consultas por hora sin cuenta y cada revisión gasta una por app.
    private static let catalogMaxAge: TimeInterval = 6 * 3600

    var catalogUpdateCount: Int { catalog.values.filter(\.hasUpdate).count }

    func refreshCatalogIfStale() {
        if let checked = catalogCheckedAt, Date().timeIntervalSince(checked) < Self.catalogMaxAge { return }
        Task { await refreshCatalog() }
    }

    func refreshCatalog() async {
        guard !isCheckingCatalog else { return }
        isCheckingCatalog = true
        defer { isCheckingCatalog = false }

        var failure: String?
        for app in AppCatalog.apps + [AppCatalog.appLoader] {
            do {
                let releases = try await Self.fetchReleases(of: app)
                catalog[app.id, default: CatalogEntry()].releases = releases
            } catch {
                failure = error.localizedDescription
            }
        }
        catalogError = failure
        if failure == nil { catalogCheckedAt = Date() }
        await updateCatalogStatus()
        removeUnusedCatalogFiles()
    }

    /// Compara lo instalado con lo publicado sin volver a preguntar a GitHub.
    func updateCatalogStatus() async {
        for app in AppCatalog.apps {
            guard let releases = catalog[app.id]?.releases else { continue }
            let inside = catalogContainerRecord(app)
            let native = catalogNativeRecord(app)
            let insideHash = await fingerprint(ofIPA: inside?.sourceIpaBackupPath)
            let nativeHash = await fingerprint(ofIPA: native?.ipaLocalPath)
            catalog[app.id]?.container = .of(
                installedVersion: inside?.version, installedSHA256: insideHash, releases: releases)
            catalog[app.id]?.iPhone = .of(
                installedVersion: native?.version, installedSHA256: nativeHash, releases: releases)
        }
        if let latest = catalog[AppCatalog.appLoader.id]?.latest?.version {
            let running = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            catalog[AppCatalog.appLoader.id]?.iPhone =
                CatalogVersion.isNewer(latest, than: running) ? .outdated : .current
        }
    }

    func catalogContainerRecord(_ app: CatalogApp) -> ContainerAppRecord? {
        ContainerSlotAllocator.importTarget(bundleId: app.bundleId, in: containerApps)
    }

    func catalogNativeRecord(_ app: CatalogApp) -> InstalledAppRecord? {
        installedApps.first { app.matches(installedBundleId: $0.bundleId) }
    }

    /// Baja la última publicación, comprueba que sea la que GitHub declara y la firma con tu cuenta.
    func getCatalogApp(_ app: CatalogApp, for places: [CatalogPlace]) {
        guard let release = catalog[app.id]?.latest else { return }
        let download = CatalogDownload(
            name: app.name, url: release.downloadURL, fileName: app.fileName(for: release),
            bundleId: app.bundleId, sha256: release.sha256, sizeBytes: release.sizeBytes)
        fetch(download) { [self] file, meta in
            if app.isAppLoader {
                attachSelfIPA(from: file)
            } else {
                put(file, meta, in: places, inside: catalogContainerRecord(app), native: catalogNativeRecord(app))
            }
        }
    }

    // MARK: Bibliotecas de otros autores

    func libraryEntry(_ app: SourceApp, in source: LibrarySource) -> CatalogEntry {
        CatalogEntry(
            container: app.status(installedFile: libraryContainerRecord(app)?.sourceIpaBackupPath, in: source),
            iPhone: app.status(installedFile: libraryNativeRecord(app)?.ipaLocalPath, in: source))
    }

    func libraryContainerRecord(_ app: SourceApp) -> ContainerAppRecord? {
        ContainerSlotAllocator.importTarget(bundleId: app.bundleId, in: containerApps)
    }

    func libraryNativeRecord(_ app: SourceApp) -> InstalledAppRecord? {
        installedApps.first { app.matches(installedBundleId: $0.bundleId) }
    }

    func getLibraryApp(_ app: SourceApp, from source: LibrarySource, for places: [CatalogPlace]) {
        let download = CatalogDownload(
            name: app.name, url: app.downloadURL, fileName: app.fileName(in: source),
            bundleId: app.bundleId, sha256: app.sha256, sizeBytes: app.sizeBytes)
        fetch(download) { [self] file, meta in
            put(file, meta, in: places, inside: libraryContainerRecord(app), native: libraryNativeRecord(app))
        }
    }

    // MARK: Descarga y colocación

    /// Ruta actual de un `.ipa` guardado: iOS cambia la carpeta de la app al actualizarla.
    func existingIPA(_ path: String) -> String? {
        guard !path.isEmpty else { return nil }
        if FileManager.default.fileExists(atPath: path) { return path }
        let moved = ipasDir.appendingPathComponent((path as NSString).lastPathComponent).path
        return FileManager.default.fileExists(atPath: moved) ? moved : nil
    }

    private func fetch(_ download: CatalogDownload, then use: @escaping (URL, IpaMetadata) -> Void) {
        guard !isBusy else { return }
        isBusy = true
        progressValue = 0
        progressStage = "\(download.name): descargando…"
        downloadTask = Task {
            let result: Result<(URL, IpaMetadata), Error>
            do {
                result = .success(try await download.run(into: ipasDir) { [weak self] fraction in
                    self?.progressValue = Float(fraction)
                })
            } catch {
                result = .failure(error)
            }
            let wasCancelled = Task.isCancelled
            downloadTask = nil
            isBusy = false
            progressValue = 0
            progressStage = ""
            switch result {
            case .success(let (file, meta)):
                if !wasCancelled { use(file, meta) }
            case .failure(let error):
                if wasCancelled || (error as? URLError)?.code == .cancelled { return }
                errorMessage = "No se pudo descargar \(download.name). \(ErrorTranslator.humanize(error.localizedDescription))"
            }
        }
    }

    private func put(_ file: URL, _ meta: IpaMetadata, in places: [CatalogPlace],
                     inside: ContainerAppRecord?, native: InstalledAppRecord?) {
        let report = IpaCompatibilityReport.evaluate(meta: meta, deviceIOSVersion: UIDevice.current.systemVersion)
        for place in places {
            switch place {
            case .container:
                guard report.container.supported else { errorMessage = report.container.blockingReason; continue }
                importIPAToContainer(ipaPath: file.path, meta: meta, preservingExisting: inside)
            case .iPhone:
                guard report.native.supported else { errorMessage = report.native.blockingReason; continue }
                installIPA(ipaPath: file.path, meta: meta, increasedMemoryLimit: native?.increasedMemoryLimit ?? false)
            }
        }
    }

    /// Borra descargas del catálogo que ya no usa ninguna app; cada actualización deja la anterior.
    private func removeUnusedCatalogFiles() {
        guard !isBusy else { return }
        let paths = containerApps.map(\.sourceIpaBackupPath) + installedApps.map(\.ipaLocalPath)
            + [pendingJournal?.backupIpaPath, selectedIpaURL?.path].compactMap { $0 }
        let used = Set(paths.map { ($0 as NSString).lastPathComponent })
        for app in AppCatalog.apps + [AppCatalog.appLoader] {
            let current = catalog[app.id]?.latest.map(app.fileName(for:))
            let files = (try? FileManager.default.contentsOfDirectory(atPath: ipasDir.path)) ?? []
            for file in files where file.hasPrefix(app.filePrefix) && !used.contains(file) && file != current {
                try? FileManager.default.removeItem(at: ipasDir.appendingPathComponent(file))
            }
        }
        let recent = Date().addingTimeInterval(-3600)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: ipasDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix(SourceApp.filePrefix) && !used.contains(file.lastPathComponent) {
            guard let saved = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  saved < recent else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func fetchReleases(of app: CatalogApp) async throws -> [CatalogRelease] {
        var request = URLRequest(url: app.releasesURL, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try CatalogRelease.parse(data, for: app)
        case 403, 429: throw CoreError.validation("GitHub pide esperar un rato antes de volver a buscar.")
        default: throw CoreError.validation("GitHub no respondió como se esperaba.")
        }
    }

    private func fingerprint(ofIPA path: String?) async -> String? {
        guard let path = path.flatMap(existingIPA) else { return nil }
        return await FileFingerprint.sha256(of: URL(fileURLWithPath: path))
    }
}
