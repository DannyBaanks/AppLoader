import Foundation
import AVFoundation
import iLoaderIOSCore

@MainActor
final class YouTubeDownloadStore: ObservableObject {
    @Published var inputQuery: String = ""
    @Published var playlistInfo: YtPlaylistInfo?
    @Published var selectedIds: Set<String> = []
    @Published var downloadedIds: Set<String> = []
    @Published var onlyMusicFilter: Bool = false
    @Published var autoEnrichTags: Bool = true

    @Published var oauthStatus: YtOAuthStatus = .empty
    @Published var userPlaylists: [YtPlaylistSummary] = []
    @Published var activeSafariURL: URL?

    @Published var isLoadingList: Bool = false
    @Published var isLoggingIn: Bool = false
    @Published var isDownloading: Bool = false
    @Published var currentTrackTitle: String = ""
    @Published var currentStage: String = ""
    @Published var currentProgress: Double = 0
    @Published var completedCount: Int = 0
    @Published var totalBatchCount: Int = 0
    @Published var failedTracks: [String] = []
    @Published var statusBanner: String?
    @Published var errorMessage: String?
    @Published var recentDownloadedURLs: [URL] = []
    @Published var customFolderName: String?

    let oauthConfigDir: URL
    private let defaultMusicRootURL: URL
    private let downloadedIndexURL: URL
    private let tempWorkDir: URL
    private let folderBookmarkKey = "iLoaderYT.customDownloadFolderBookmark"
    private let folderNameKey = "iLoaderYT.customDownloadFolderName"
    private var cancelRequested = false

    var activeDownloadFolderLabel: String {
        if let name = customFolderName, !name.isEmpty {
            return name
        }
        return "AppLoader / Music"
    }

    var filesAppURL: URL? {
        let dir = resolveDownloadDirectory().url
        var comps = URLComponents(url: dir, resolvingAgainstBaseURL: false)
        comps?.scheme = "shareddocuments"
        return comps?.url
    }

    init(musicRootURL: URL) {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.defaultMusicRootURL = musicRootURL
        self.oauthConfigDir = appSupport.appendingPathComponent("iLoaderIOS/music_oauth", isDirectory: true)
        self.downloadedIndexURL = musicRootURL.appendingPathComponent(".yt_downloaded_ids.json")
        self.tempWorkDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("iLoaderYTDownloads", isDirectory: true)

        try? fm.createDirectory(at: oauthConfigDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: tempWorkDir, withIntermediateDirectories: true)

        self.customFolderName = UserDefaults.standard.string(forKey: folderNameKey)
        loadDownloadedIndex()
        refreshOAuthStatus()
    }

    // MARK: - Carpeta destino de descarga (iOS Files security-scoped bookmark)

    func setCustomDownloadFolder(url: URL) {
        errorMessage = nil
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let bookmark = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            let displayName = url.lastPathComponent.isEmpty ? "Carpeta elegida" : url.lastPathComponent
            UserDefaults.standard.set(bookmark, forKey: folderBookmarkKey)
            UserDefaults.standard.set(displayName, forKey: folderNameKey)
            customFolderName = displayName
            statusBanner = "Carpeta de descarga: \(displayName)"
        } catch {
            errorMessage = "No se pudo guardar la carpeta elegida: \(error.localizedDescription)"
        }
    }

    func resetDownloadFolder() {
        UserDefaults.standard.removeObject(forKey: folderBookmarkKey)
        UserDefaults.standard.removeObject(forKey: folderNameKey)
        customFolderName = nil
        statusBanner = "Carpeta restablecida a Archivos → AppLoader → Music"
    }

    private func resolveDownloadDirectory() -> (url: URL, isSecurityScoped: Bool) {
        guard let data = UserDefaults.standard.data(forKey: folderBookmarkKey) else {
            return (defaultMusicRootURL, false)
        }
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) else {
            return (defaultMusicRootURL, false)
        }
        if stale {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            if let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(fresh, forKey: folderBookmarkKey)
            }
        }
        return (url, true)
    }

    // MARK: - Persistencia de IDs ya descargados

    private func loadDownloadedIndex() {
        guard let data = try? Data(contentsOf: downloadedIndexURL),
              let ids = try? JSONDecoder().decode([String].self, from: data) else {
            return
        }
        downloadedIds = Set(ids)
    }

    private func persistDownloadedIndex() {
        if let data = try? JSONEncoder().encode(Array(downloadedIds).sorted()) {
            try? data.write(to: downloadedIndexURL, options: [.atomic])
        }
    }

    func isAlreadyDownloaded(_ entry: YtTrackEntry, library: LibraryStore) -> Bool {
        if downloadedIds.contains(entry.id) {
            return true
        }
        let target = entry.cleanName.lowercased()
        return library.tracks.contains { track in
            let stem = URL(fileURLWithPath: track.relativePath)
                .deletingPathExtension()
                .lastPathComponent
                .lowercased()
            return stem == target
        }
    }

    var filteredEntries: [YtTrackEntry] {
        guard let info = playlistInfo else { return [] }
        if !onlyMusicFilter {
            return info.entries
        }
        return info.entries.filter { $0.kind.isLikelyMusic }
    }

    // MARK: - Búsqueda / URL / Playlist pública (sin OAuth)

    func resolveInput() {
        let query = inputQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            errorMessage = "Pega un enlace de YouTube / YouTube Music o escribe una canción."
            return
        }
        errorMessage = nil
        statusBanner = nil
        isLoadingList = true

        Task.detached(priority: .userInitiated) {
            do {
                let info = try RustBridge.ytResolve(input: query)
                await MainActor.run {
                    self.playlistInfo = info
                    self.onlyMusicFilter = false
                    if info.kind == "video", let first = info.entries.first {
                        self.selectedIds = [first.id]
                    } else {
                        self.selectedIds = []
                    }
                    self.isLoadingList = false
                    self.statusBanner = "Cargado: \(info.title) (\(info.entries.count) pistas)"
                }
            } catch {
                await MainActor.run {
                    self.isLoadingList = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    // MARK: - YouTube OAuth2 PKCE (127.0.0.1:42813) + Data API v3

    func refreshOAuthStatus() {
        let dir = oauthConfigDir.path
        if let st = try? RustBridge.ytOAuthStatus(configDir: dir) {
            oauthStatus = st
            if st.connected && userPlaylists.isEmpty {
                loadUserPlaylists()
            }
        }
    }

    func importClientSecretFile(url: URL) {
        errorMessage = nil
        statusBanner = nil
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let raw = try String(contentsOf: url, encoding: .utf8)
            let st = try RustBridge.ytOAuthImportJSON(configDir: oauthConfigDir.path, rawJSON: raw)
            oauthStatus = st
            statusBanner = "Credenciales de Google OAuth importadas. Ahora pulsa «Conectar Google»."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveManualOAuthConfig(clientId: String, clientSecret: String) {
        errorMessage = nil
        statusBanner = nil
        do {
            let st = try RustBridge.ytOAuthSaveConfig(
                configDir: oauthConfigDir.path,
                clientId: clientId,
                clientSecret: clientSecret
            )
            oauthStatus = st
            statusBanner = "Client ID y Secret guardados."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func beginOAuthLogin() {
        errorMessage = nil
        statusBanner = nil
        isLoggingIn = true
        let dir = oauthConfigDir.path

        Task.detached(priority: .userInitiated) {
            do {
                let start = try RustBridge.ytOAuthBeginLogin(configDir: dir)
                guard let url = URL(string: start.authUrl) else {
                    throw NSError(domain: "YouTubeOAuth", code: -1, userInfo: [
                        NSLocalizedDescriptionKey: "URL de autorización inválida"
                    ])
                }
                await MainActor.run {
                    self.activeSafariURL = url
                    self.statusBanner = "Inicia sesión con Google en la ventana de Safari…"
                }
                let finalStatus = try RustBridge.ytOAuthWaitLogin(configDir: dir)
                await MainActor.run {
                    self.oauthStatus = finalStatus
                    self.activeSafariURL = nil
                    self.isLoggingIn = false
                    self.statusBanner = "Cuenta de YouTube conectada. Ya puedes cargar tus Me gusta (LM) y playlists."
                    self.loadUserPlaylists()
                }
            } catch {
                await MainActor.run {
                    self.activeSafariURL = nil
                    self.isLoggingIn = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func cancelOAuthLoginIfNeeded() {
        guard isLoggingIn else { return }
        activeSafariURL = nil
        isLoggingIn = false
        Task.detached {
            RustBridge.ytOAuthCancelLogin()
        }
    }

    func disconnectOAuth() {
        let dir = oauthConfigDir.path
        Task.detached(priority: .userInitiated) {
            let st = (try? RustBridge.ytOAuthDisconnect(configDir: dir)) ?? .empty
            await MainActor.run {
                self.oauthStatus = st
                self.userPlaylists = []
                self.statusBanner = "Cuenta de YouTube desconectada."
            }
        }
    }

    func loadUserPlaylists() {
        let dir = oauthConfigDir.path
        Task.detached(priority: .userInitiated) {
            do {
                let list = try RustBridge.ytOAuthListPlaylists(configDir: dir)
                await MainActor.run {
                    self.userPlaylists = list
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func loadOAuthPlaylist(id: String, title: String) {
        errorMessage = nil
        statusBanner = nil
        isLoadingList = true
        let dir = oauthConfigDir.path

        Task.detached(priority: .userInitiated) {
            do {
                let info = try RustBridge.ytOAuthListPlaylistItems(
                    configDir: dir,
                    playlistId: id,
                    title: title
                )
                await MainActor.run {
                    self.playlistInfo = info
                    // Para Videos que me gustan (LL) activar filtro Solo música por defecto
                    self.onlyMusicFilter = (id == "LL")
                    self.selectedIds = []
                    self.isLoadingList = false
                    self.statusBanner = "\(info.title): \(info.entries.count) pistas cargadas"
                }
            } catch {
                await MainActor.run {
                    self.isLoadingList = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Selección

    func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    func selectAllNew(library: LibraryStore) {
        let ids = filteredEntries
            .filter { $0.available && !isAlreadyDownloaded($0, library: library) }
            .map(\.id)
        selectedIds = Set(ids)
    }

    func clearSelection() {
        selectedIds.removeAll()
    }

    // MARK: - Descarga directa + remux M4A estándar + tags/portada

    func downloadSingle(_ entry: YtTrackEntry, library: LibraryStore) {
        startBatchDownload(entries: [entry], library: library)
    }

    func downloadSelected(library: LibraryStore) {
        let entries = filteredEntries.filter { selectedIds.contains($0.id) && $0.available }
        guard !entries.isEmpty else {
            errorMessage = "Selecciona al menos una canción disponible para descargar."
            return
        }
        startBatchDownload(entries: entries, library: library)
    }

    func cancelDownloads() {
        cancelRequested = true
        currentStage = "Cancelando al terminar la pista actual…"
    }

    private func startBatchDownload(entries: [YtTrackEntry], library: LibraryStore) {
        guard !isDownloading else { return }
        cancelRequested = false
        errorMessage = nil
        statusBanner = nil
        failedTracks = []
        recentDownloadedURLs = []
        isDownloading = true
        completedCount = 0
        totalBatchCount = entries.count

        let resolvedDest = resolveDownloadDirectory()
        let destFolderURL = resolvedDest.url
        let destIsScoped = resolvedDest.isSecurityScoped
        let destFolderLabel = activeDownloadFolderLabel
        let cacheDir = library.metadataCacheDirURL.path
        let manifestDir = library.musicRootURL.appendingPathComponent(".meta_manifests", isDirectory: true).path
        let enrichEnabled = autoEnrichTags
        let workDir = tempWorkDir

        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let scopedAccess = destIsScoped ? destFolderURL.startAccessingSecurityScopedResource() : false
            defer {
                if scopedAccess {
                    destFolderURL.stopAccessingSecurityScopedResource()
                }
            }
            if !destIsScoped {
                try? fm.createDirectory(at: destFolderURL, withIntermediateDirectories: true)
            }
            try? fm.createDirectory(at: workDir, withIntermediateDirectories: true)

            var savedURLs: [URL] = []
            var failures: [String] = []
            var doneIds: [String] = []

            for (idx, entry) in entries.enumerated() {
                let cancelled = await MainActor.run { self.cancelRequested }
                if cancelled { break }

                await MainActor.run {
                    self.currentTrackTitle = entry.cleanName
                    self.currentStage = "(\(idx + 1)/\(entries.count)) Conectando con YouTube…"
                    self.currentProgress = 0.02
                }

                let rawURL = workDir.appendingPathComponent("\(entry.id).dash.m4a")
                let finalURL = Self.uniqueDestinationURL(in: destFolderURL, baseName: entry.cleanName, ext: "m4a")

                do {
                    // 1. Descarga directa por chunks 1 MiB desde InnerTube VISIONOS (Rust puro)
                    let dl = try RustBridge.ytDownloadAudio(
                        videoId: entry.id,
                        destPath: rawURL.path
                    ) { frac, stage in
                        Task { @MainActor in
                            self.currentProgress = Double(frac) * 0.65
                            self.currentStage = "(\(idx + 1)/\(entries.count)) \(stage)"
                        }
                    }

                    // 2. Remux nativo iOS (ftypdash -> ftypM4A estándar compatible con ISyMusic / Safari)
                    await MainActor.run {
                        self.currentProgress = 0.72
                        self.currentStage = "(\(idx + 1)/\(entries.count)) Empaquetando M4A para ISyMusic…"
                    }
                    let remuxed = await Self.remuxToStandardM4A(source: rawURL, destination: finalURL)
                    if !remuxed {
                        if fm.fileExists(atPath: finalURL.path) {
                            try? fm.removeItem(at: finalURL)
                        }
                        try fm.copyItem(at: rawURL, to: finalURL)
                    }
                    try? fm.removeItem(at: rawURL)

                    // 3. Tags básicos + carátula cuadrada 1:1 desde YouTube (siempre)
                    await MainActor.run {
                        self.currentProgress = 0.82
                        self.currentStage = "(\(idx + 1)/\(entries.count)) Escribiendo etiquetas y portada…"
                    }
                    _ = try? RustBridge.ytWriteBasicTags(
                        filePath: finalURL.path,
                        title: dl.title,
                        artist: dl.channel,
                        album: nil,
                        thumbnailUrl: dl.thumbnailUrl ?? entry.thumbnailUrl
                    )

                    // 4. Enriquecimiento multi-proveedor (iTunes / Deezer / MusicBrainz) si está activo
                    if enrichEnabled {
                        await MainActor.run {
                            self.currentProgress = 0.90
                            self.currentStage = "(\(idx + 1)/\(entries.count)) Buscando álbum y portada HD…"
                        }
                        let req = MusicPlanRequest(
                            path: finalURL.path,
                            title: dl.cleanName,
                            channel: dl.channel,
                            durationSecs: dl.durationSecs ?? entry.durationSecs
                        )
                        let settings = MusicTagSettings(renameFiles: false)
                        if let plan = try? RustBridge.musicPlanTags(
                            requests: [req],
                            settings: settings,
                            cacheDir: cacheDir,
                            onProgress: { _, _ in }
                        ), let row = plan.rows.first,
                           (row.status == "ready" || (row.status == "review" && row.confidence >= 80)) {
                            _ = try? RustBridge.musicApplyTags(
                                rows: [MusicApplyRow(row: row, decision: nil)],
                                settings: settings,
                                manifestDir: manifestDir,
                                onProgress: { _, _ in }
                            )
                        }
                    }

                    savedURLs.append(finalURL)
                    doneIds.append(entry.id)
                    await MainActor.run {
                        self.downloadedIds.insert(entry.id)
                        self.selectedIds.remove(entry.id)
                        self.completedCount = doneIds.count
                        self.currentProgress = 1.0
                    }
                } catch {
                    try? fm.removeItem(at: rawURL)
                    failures.append("\(entry.cleanName): \(error.localizedDescription)")
                }
            }

            await MainActor.run {
                self.persistDownloadedIndex()
                self.recentDownloadedURLs = savedURLs
                self.failedTracks = failures
                self.isDownloading = false
                self.currentStage = ""
                self.currentTrackTitle = ""
                library.reloadLibrary()

                if !savedURLs.isEmpty {
                    let plural = savedURLs.count == 1 ? "pista guardada" : "pistas guardadas"
                    self.statusBanner = "✅ \(savedURLs.count) \(plural) en \(destFolderLabel) (listas para ISyMusic)."
                }
                if !failures.isEmpty {
                    self.errorMessage = "\(failures.count) pista(s) fallaron: \(failures.first ?? "")"
                }
            }
        }
    }

    nonisolated private static func uniqueDestinationURL(in dir: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        let safe = baseName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "track" : baseName
        let direct = dir.appendingPathComponent("\(safe).\(ext)")
        if !fm.fileExists(atPath: direct.path) {
            return direct
        }
        for n in 2...99 {
            let candidate = dir.appendingPathComponent("\(safe) (\(n)).\(ext)")
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return dir.appendingPathComponent("\(safe)_\(Int(Date().timeIntervalSince1970)).\(ext)")
    }

    /// Convierte `ftypdash` (MP4 fragmentado de YouTube) a `.m4a` Apple estándar (`ftypM4A ` con `moov`
    /// al inicio) usando `AVAssetExportSession` nativo de iOS. Así ISyMusic PWA y Safari lo leen al 100%.
    nonisolated private static func remuxToStandardM4A(source: URL, destination: URL) async -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try? fm.removeItem(at: destination)
        }
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            return false
        }
        session.outputURL = destination
        session.outputFileType = .m4a
        session.shouldOptimizeForNetworkUse = true

        return await withCheckedContinuation { continuation in
            session.exportAsynchronously {
                let ok = (session.status == .completed) && fm.fileExists(atPath: destination.path)
                continuation.resume(returning: ok)
            }
        }
    }
}
