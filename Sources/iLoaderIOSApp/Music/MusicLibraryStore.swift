import Foundation
import AVFoundation
import CryptoKit
import iLoaderIOSCore

@MainActor
public final class LibraryStore: ObservableObject {
    @Published public private(set) var tracks: [Track] = []
    @Published public private(set) var playlists: [MusicPlaylist] = []
    @Published public var state: PlayerPersistedState = .default
    @Published public private(set) var lastImportSummary: String?
    @Published public private(set) var isScanning: Bool = false

    public let documentsURL: URL
    public let musicRootURL: URL
    public let spanishMusicRootURL: URL
    public let manifestURL: URL
    public let stateURL: URL
    public let metadataCacheDirURL: URL

    private let customFolderBookmarkKey = "iLoaderYT.customDownloadFolderBookmark"
    private let customFolderNameKey = "iLoaderYT.customDownloadFolderName"
    public private(set) var customFolderURL: URL?

    private let supportedExtensions: Set<String> = ["m4a", "mp3", "flac", "wav", "aac", "aiff", "opus"]
    private let fm = FileManager.default

    public init() {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.documentsURL = docs
        self.musicRootURL = docs.appendingPathComponent("Music", isDirectory: true)
        self.spanishMusicRootURL = docs.appendingPathComponent("Música", isDirectory: true)
        self.manifestURL = musicRootURL.appendingPathComponent("manifest.json")
        self.stateURL = musicRootURL.appendingPathComponent("player_state.json")
        self.metadataCacheDirURL = caches.appendingPathComponent("iLoaderMusicMeta", isDirectory: true)

        try? fm.createDirectory(at: musicRootURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: metadataCacheDirURL, withIntermediateDirectories: true)
        loadPersistedState()
        reloadLibrary()
    }

    public func fileURL(for track: Track) -> URL {
        if track.rootFolderName == "__custom__", let custom = customFolderURL {
            return custom.appendingPathComponent(track.relativePath)
        }
        let base: URL
        if let folder = track.rootFolderName, !folder.isEmpty {
            base = documentsURL.appendingPathComponent(folder, isDirectory: true)
        } else {
            base = musicRootURL
        }
        return base.appendingPathComponent(track.relativePath)
    }

    /// Ejecuta una operación de archivo manejando automáticamente el acceso security-scoped
    /// cuando la pista vive en una carpeta personalizada elegida en Archivos.
    public func withFileAccess<T>(for track: Track, _ body: (URL) throws -> T) rethrows -> T {
        let url = fileURL(for: track)
        let folder = (track.rootFolderName == "__custom__") ? customFolderURL : nil
        let accessed = folder?.startAccessingSecurityScopedResource() ?? false
        defer {
            if accessed {
                folder?.stopAccessingSecurityScopedResource()
            }
        }
        return try body(url)
    }

    private func resolveCustomFolderBookmark() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: customFolderBookmarkKey) else {
            return nil
        }
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) else {
            return nil
        }
        if stale {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            if let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(fresh, forKey: customFolderBookmarkKey)
            }
        }
        return url
    }

    public func artworkURL(for track: Track) -> URL? {
        guard let rel = track.artworkRelativePath, !rel.isEmpty else { return nil }
        let base: URL
        if let folder = track.rootFolderName, !folder.isEmpty {
            base = documentsURL.appendingPathComponent(folder, isDirectory: true)
        } else {
            base = musicRootURL
        }
        let url = base.appendingPathComponent(rel)
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    public func reloadLibrary() {
        isScanning = true
        defer { isScanning = false }
        #if canImport(UIKit)
        ArtworkCache.shared.clear()
        #endif

        var loadedTracks: [Track] = []
        var loadedPlaylists: [MusicPlaylist] = []
        var knownKeys: Set<String> = []

        if let data = try? Data(contentsOf: manifestURL),
           let manifest = try? JSONDecoder().decode(SyncManifest.self, from: data) {
            for var track in manifest.tracks {
                if track.rootFolderName == nil {
                    track.rootFolderName = "Music"
                }
                let fullURL = fileURL(for: track)
                guard let attrs = try? fm.attributesOfItem(atPath: fullURL.path),
                      let fileSize = attrs[.size] as? Int64,
                      fileSize > 0 else {
                    continue
                }
                loadedTracks.append(track)
                knownKeys.insert("Music::" + track.relativePath)
            }
            loadedPlaylists = manifest.playlists
        }

        // Escanear tanto Documents/Music como Documents/Música (destino por defecto de iLoader Music Desktop por AFC)
        let discoveredEn = scanUnindexedAudioFiles(in: musicRootURL, folderName: "Music", excluding: knownKeys)
        loadedTracks.append(contentsOf: discoveredEn)

        if fm.fileExists(atPath: spanishMusicRootURL.path) {
            let discoveredEs = scanUnindexedAudioFiles(in: spanishMusicRootURL, folderName: "Música", excluding: knownKeys)
            loadedTracks.append(contentsOf: discoveredEs)
        }

        customFolderURL = resolveCustomFolderBookmark()
        if let customURL = customFolderURL {
            let stdCustom = customURL.standardizedFileURL.path
            let stdDefault = musicRootURL.standardizedFileURL.path
            let stdEs = spanishMusicRootURL.standardizedFileURL.path
            if stdCustom != stdDefault && stdCustom != stdEs {
                let accessed = customURL.startAccessingSecurityScopedResource()
                defer { if accessed { customURL.stopAccessingSecurityScopedResource() } }
                let discoveredCustom = scanUnindexedAudioFiles(in: customURL, folderName: "__custom__", excluding: knownKeys)
                loadedTracks.append(contentsOf: discoveredCustom)
            }
        }

        loadedTracks.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

        let desktopIds = Set(loadedPlaylists.map { $0.id })
        let localOnly = state.userPlaylists.filter { !desktopIds.contains($0.id) }
        self.tracks = loadedTracks
        self.playlists = loadedPlaylists + localOnly
    }

    private func scanUnindexedAudioFiles(
        in rootURL: URL,
        folderName: String,
        excluding known: Set<String>
    ) -> [Track] {
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let rootPath = rootURL.standardizedFileURL.path
        var found: [Track] = []

        for case let url as URL in enumerator {
            let stdPath = url.standardizedFileURL.path
            guard stdPath.hasPrefix(rootPath) else { continue }
            var rel = String(stdPath.dropFirst(rootPath.count))
            if rel.hasPrefix("/") { rel.removeFirst() }
            if rel.hasPrefix(".staging/") || rel.hasSuffix(".tmp") || known.contains("\(folderName)::\(rel)") {
                continue
            }
            let ext = url.pathExtension.lowercased()
            guard supportedExtensions.contains(ext) else { continue }

            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard vals?.isRegularFile == true, let size = vals?.fileSize, size > 0 else { continue }

            let asset = AVURLAsset(url: url)
            let durationSec = CMTimeGetSeconds(asset.duration)
            let durationMs: Int64 = durationSec.isFinite && durationSec > 0 ? Int64(durationSec * 1000.0) : 0

            var title = url.deletingPathExtension().lastPathComponent
            var artist = "Artista desconocido"
            var album = folderName == "Música" ? "Sincronizado" : "Importado"
            var year: Int?

            for item in asset.commonMetadata {
                guard let key = item.commonKey, let val = item.stringValue, !val.isEmpty else { continue }
                switch key {
                case .commonKeyTitle: title = val
                case .commonKeyArtist: artist = val
                case .commonKeyAlbumName: album = val
                case .commonKeyCreationDate:
                    let prefix = String(val.prefix(4))
                    if let y = Int(prefix), (1900...2100).contains(y) {
                        year = y
                    }
                default: break
                }
            }

            let keySeed = "\(folderName)::\(rel)"
            #if canImport(UIKit)
            if folderName == "__custom__" {
                _ = ArtworkCache.shared.image(forArtworkURL: nil, audioURL: url)
            }
            #endif
            let digest = SHA256.hash(data: Data(keySeed.utf8)).map { String(format: "%02x", $0) }.joined()
            found.append(Track(
                id: "local-\(digest.prefix(16))",
                title: title,
                artist: artist,
                album: album,
                trackNumber: nil,
                genre: nil,
                year: year,
                durationMs: durationMs,
                format: ext,
                sizeBytes: Int64(size),
                sha256: "",
                relativePath: rel,
                artworkRelativePath: nil,
                sourceType: folderName == "Música" ? "afc_sync" : (folderName == "__custom__" ? "custom_folder" : "files_app"),
                rootFolderName: folderName
            ))
        }
        return found
    }

    public func importFromFiles(urls: [URL]) {
        let importDir = musicRootURL.appendingPathComponent("Imported", isDirectory: true)
        try? fm.createDirectory(at: importDir, withIntermediateDirectories: true)

        var importedCount = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) {
                    for case let child as URL in enumerator {
                        if supportedExtensions.contains(child.pathExtension.lowercased()) {
                            if copyAudioFileSafely(child, toDir: importDir) {
                                importedCount += 1
                            }
                        }
                    }
                }
            } else if supportedExtensions.contains(url.pathExtension.lowercased()) {
                if copyAudioFileSafely(url, toDir: importDir) {
                    importedCount += 1
                }
            }
        }

        lastImportSummary = "Importadas \(importedCount) pista(s) desde Archivos"
        reloadLibrary()
    }

    private func copyAudioFileSafely(_ source: URL, toDir destDir: URL) -> Bool {
        let baseName = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        var target = destDir.appendingPathComponent("\(baseName).\(ext)")
        var suffix = 2
        while fm.fileExists(atPath: target.path) {
            target = destDir.appendingPathComponent("\(baseName) (\(suffix)).\(ext)")
            suffix += 1
        }
        do {
            try fm.copyItem(at: source, to: target)
            return true
        } catch {
            return false
        }
    }

    public func toggleFavorite(_ trackId: String) {
        if state.favoriteTrackIds.contains(trackId) {
            state.favoriteTrackIds.remove(trackId)
        } else {
            state.favoriteTrackIds.insert(trackId)
        }
        savePersistedState()
    }

    public func isFavorite(_ trackId: String) -> Bool {
        state.favoriteTrackIds.contains(trackId)
    }

    public func recordPlay(_ trackId: String) {
        state.history.insert(PlayHistoryEntry(trackId: trackId), at: 0)
        if state.history.count > 200 {
            state.history = Array(state.history.prefix(200))
        }
        savePersistedState()
    }

    public func createUserPlaylist(name: String, trackIds: [String] = []) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let pl = MusicPlaylist(
            id: "pl-\(UUID().uuidString.lowercased())",
            name: trimmed,
            description: nil,
            trackIds: trackIds,
            isUserCreated: true,
            updatedAt: ISO8601DateFormatter().string(from: Date())
        )
        state.userPlaylists.append(pl)
        savePersistedState()
        reloadLibrary()
    }

    public func addTrack(_ trackId: String, toPlaylist playlistId: String) {
        if let idx = state.userPlaylists.firstIndex(where: { $0.id == playlistId }) {
            if !state.userPlaylists[idx].trackIds.contains(trackId) {
                state.userPlaylists[idx].trackIds.append(trackId)
                savePersistedState()
                reloadLibrary()
            }
        }
    }

    public func deleteTrackFromDevice(_ track: Track) {
        withFileAccess(for: track) { full in
            try? fm.removeItem(at: full)
        }
        tracks.removeAll { $0.id == track.id }
        state.favoriteTrackIds.remove(track.id)
        savePersistedState()
    }

    public var totalLibraryBytes: Int64 {
        tracks.reduce(0) { $0 + $1.sizeBytes }
    }

    public var availableDeviceBytes: Int64 {
        let values = try? musicRootURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    public var artists: [String] {
        Array(Set(tracks.map { $0.displayArtist })).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    public var albums: [(album: String, artist: String, tracks: [Track])] {
        let grouped = Dictionary(grouping: tracks) { "\($0.displayArtist)|||\($0.displayAlbum)" }
        return grouped.values.compactMap { list -> (String, String, [Track])? in
            guard let first = list.first else { return nil }
            let sorted = list.sorted { ($0.trackNumber ?? 9999) < ($1.trackNumber ?? 9999) }
            return (first.displayAlbum, first.displayArtist, sorted)
        }.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    public func tracks(for playlist: MusicPlaylist) -> [Track] {
        let map = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        return playlist.trackIds.compactMap { map[$0] }
    }

    public func savePersistedState() {
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }

    private func loadPersistedState() {
        if let data = try? Data(contentsOf: stateURL),
           let decoded = try? JSONDecoder().decode(PlayerPersistedState.self, from: data) {
            self.state = decoded
        }
    }
}
