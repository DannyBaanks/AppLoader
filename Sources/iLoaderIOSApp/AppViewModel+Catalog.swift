import CryptoKit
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
        guard !isBusy, let release = catalog[app.id]?.latest else { return }
        isBusy = true
        progressValue = 0.05
        progressStage = "\(app.name): descargando…"
        Task {
            let result: Result<(URL, IpaMetadata), Error>
            do { result = .success(try await downloadCatalogIPA(app, release)) } catch { result = .failure(error) }
            isBusy = false
            progressValue = 0
            progressStage = ""

            switch result {
            case .failure(let error):
                errorMessage = "No se pudo descargar \(app.name). \(ErrorTranslator.humanize(error.localizedDescription))"
            case .success(let (file, meta)):
                if app.isAppLoader {
                    attachSelfIPA(from: file)
                    return
                }
                let report = IpaCompatibilityReport.evaluate(
                    meta: meta, deviceIOSVersion: UIDevice.current.systemVersion)
                for place in places {
                    switch place {
                    case .container:
                        guard report.container.supported else { errorMessage = report.container.blockingReason; continue }
                        importIPAToContainer(ipaPath: file.path, meta: meta, preservingExisting: catalogContainerRecord(app))
                    case .iPhone:
                        guard report.native.supported else { errorMessage = report.native.blockingReason; continue }
                        installIPA(ipaPath: file.path, meta: meta,
                                   increasedMemoryLimit: catalogNativeRecord(app)?.increasedMemoryLimit ?? false)
                    }
                }
            }
        }
    }

    private func downloadCatalogIPA(_ app: CatalogApp, _ release: CatalogRelease) async throws -> (URL, IpaMetadata) {
        let dest = ipasDir.appendingPathComponent(app.fileName(for: release))
        if await fingerprint(ofIPA: dest.path) != release.sha256 {
            let (temp, response) = try await URLSession.shared.download(from: release.downloadURL)
            defer { try? FileManager.default.removeItem(at: temp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw CoreError.validation("GitHub no entregó el archivo. Inténtalo más tarde.")
            }
            guard await fingerprint(ofIPA: temp.path) == release.sha256 else {
                throw CoreError.validation("El archivo no coincide con el publicado y se descartó.")
            }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: temp, to: dest)
        }
        let meta = try RustBridge.inspectIPA(path: dest.path)
        guard meta.bundleId == app.bundleId else {
            try? FileManager.default.removeItem(at: dest)
            throw CoreError.validation("El archivo contiene otra app (\(meta.bundleId)) y se descartó.")
        }
        return (dest, meta)
    }

    /// Borra descargas del catálogo que ya no usa ninguna app; cada actualización deja la anterior.
    private func removeUnusedCatalogFiles() {
        guard !isBusy else { return }
        let used = Set((containerApps.map(\.sourceIpaBackupPath) + installedApps.map(\.ipaLocalPath))
            .map { ($0 as NSString).lastPathComponent })
        for app in AppCatalog.apps + [AppCatalog.appLoader] {
            let current = catalog[app.id]?.latest.map(app.fileName(for:))
            let files = (try? FileManager.default.contentsOfDirectory(atPath: ipasDir.path)) ?? []
            for file in files where file.hasPrefix(app.filePrefix) && !used.contains(file) && file != current {
                try? FileManager.default.removeItem(at: ipasDir.appendingPathComponent(file))
            }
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
        guard let path, !path.isEmpty else { return nil }
        return await Task.detached {
            guard let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
            defer { try? file.close() }
            var hash = SHA256()
            do {
                while let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
            } catch { return nil }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }
}
