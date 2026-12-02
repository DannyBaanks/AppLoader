import Foundation

// MARK: - Reproductor offline (iLoader Music)

public struct Track: Identifiable, Codable, Equatable, Hashable {
    public let id: String
    public var title: String
    public var artist: String
    public var album: String
    public var trackNumber: Int?
    public var genre: String?
    public var year: Int?
    public var durationMs: Int64
    public var format: String
    public var sizeBytes: Int64
    public var sha256: String
    public var relativePath: String
    public var artworkRelativePath: String?
    public var sourceType: String?
    /// Carpeta raíz donde vive el archivo (`Music` o `Música` cuando viene de AFC desktop).
    public var rootFolderName: String?

    public init(
        id: String,
        title: String,
        artist: String,
        album: String,
        trackNumber: Int? = nil,
        genre: String? = nil,
        year: Int? = nil,
        durationMs: Int64,
        format: String,
        sizeBytes: Int64,
        sha256: String = "",
        relativePath: String,
        artworkRelativePath: String? = nil,
        sourceType: String? = nil,
        rootFolderName: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.trackNumber = trackNumber
        self.genre = genre
        self.year = year
        self.durationMs = durationMs
        self.format = format
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.relativePath = relativePath
        self.artworkRelativePath = artworkRelativePath
        self.sourceType = sourceType
        self.rootFolderName = rootFolderName
    }

    public var durationSeconds: Double {
        Double(durationMs) / 1000.0
    }

    public var formattedDuration: String {
        let total = max(0, Int(durationMs / 1000))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    public var displayArtist: String {
        artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Artista desconocido" : artist
    }

    public var displayAlbum: String {
        album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Álbum desconocido" : album
    }
}

public struct MusicPlaylist: Identifiable, Codable, Equatable, Hashable {
    public let id: String
    public var name: String
    public var description: String?
    public var trackIds: [String]
    public var isUserCreated: Bool?
    public var updatedAt: String?

    public init(
        id: String,
        name: String,
        description: String? = nil,
        trackIds: [String],
        isUserCreated: Bool? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.trackIds = trackIds
        self.isUserCreated = isUserCreated
        self.updatedAt = updatedAt
    }
}

public struct SyncManifest: Codable, Equatable {
    public var schemaVersion: Int
    public var generatedAt: String
    public var tracks: [Track]
    public var playlists: [MusicPlaylist]

    public init(
        schemaVersion: Int,
        generatedAt: String,
        tracks: [Track],
        playlists: [MusicPlaylist]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.tracks = tracks
        self.playlists = playlists
    }

    public static let empty = SyncManifest(
        schemaVersion: 1,
        generatedAt: "",
        tracks: [],
        playlists: []
    )
}

public enum RepeatMode: String, Codable, CaseIterable {
    case off
    case all
    case one

    public var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    public var symbolName: String {
        switch self {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }
}

public struct PlayHistoryEntry: Identifiable, Codable, Equatable {
    public let id: String
    public let trackId: String
    public let playedAt: Date

    public init(id: String = UUID().uuidString, trackId: String, playedAt: Date = Date()) {
        self.id = id
        self.trackId = trackId
        self.playedAt = playedAt
    }
}

public struct GapTransitionMeasurement: Identifiable, Codable, Equatable {
    public let id: String
    public let fromTrackId: String
    public let toTrackId: String
    public let fromTitle: String
    public let toTitle: String
    public let measuredGapMs: Double
    public let mode: String
    public let timestamp: Date

    public init(
        id: String = UUID().uuidString,
        fromTrackId: String,
        toTrackId: String,
        fromTitle: String,
        toTitle: String,
        measuredGapMs: Double,
        mode: String,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.fromTrackId = fromTrackId
        self.toTrackId = toTrackId
        self.fromTitle = fromTitle
        self.toTitle = toTitle
        self.measuredGapMs = measuredGapMs
        self.mode = mode
        self.timestamp = timestamp
    }
}

public struct PlayerPersistedState: Codable, Equatable {
    public var favoriteTrackIds: Set<String>
    public var history: [PlayHistoryEntry]
    public var userPlaylists: [MusicPlaylist]
    public var queueTrackIds: [String]
    public var currentTrackIndex: Int
    public var currentTimeSeconds: Double
    public var shuffleEnabled: Bool
    public var repeatMode: RepeatMode
    public var crossfadeEnabled: Bool
    public var crossfadeSeconds: Double
    public var showMalbolgato: Bool

    public init(
        favoriteTrackIds: Set<String>,
        history: [PlayHistoryEntry],
        userPlaylists: [MusicPlaylist],
        queueTrackIds: [String],
        currentTrackIndex: Int,
        currentTimeSeconds: Double,
        shuffleEnabled: Bool,
        repeatMode: RepeatMode,
        crossfadeEnabled: Bool,
        crossfadeSeconds: Double,
        showMalbolgato: Bool
    ) {
        self.favoriteTrackIds = favoriteTrackIds
        self.history = history
        self.userPlaylists = userPlaylists
        self.queueTrackIds = queueTrackIds
        self.currentTrackIndex = currentTrackIndex
        self.currentTimeSeconds = currentTimeSeconds
        self.shuffleEnabled = shuffleEnabled
        self.repeatMode = repeatMode
        self.crossfadeEnabled = crossfadeEnabled
        self.crossfadeSeconds = crossfadeSeconds
        self.showMalbolgato = showMalbolgato
    }

    public static let `default` = PlayerPersistedState(
        favoriteTrackIds: [],
        history: [],
        userPlaylists: [],
        queueTrackIds: [],
        currentTrackIndex: 0,
        currentTimeSeconds: 0,
        shuffleEnabled: false,
        repeatMode: .off,
        crossfadeEnabled: false,
        crossfadeSeconds: 3.0,
        showMalbolgato: true
    )
}

// MARK: - Motor Rust de metadatos y etiquetado (FFI)

public struct MusicPlanRequest: Codable, Equatable {
    public let path: String
    public let title: String?
    public let channel: String?
    public let durationSecs: Double?

    public init(
        path: String,
        title: String? = nil,
        channel: String? = nil,
        durationSecs: Double? = nil
    ) {
        self.path = path
        self.title = title
        self.channel = channel
        self.durationSecs = durationSecs
    }
}

public struct MusicTagSettings: Codable, Equatable {
    public var online: Bool
    public var providers: [String]
    public var writeTags: Bool
    public var embedCover: Bool
    public var renameFiles: Bool
    public var minScore: Int
    public var limit: Int

    public init(
        online: Bool = true,
        providers: [String] = ["itunes", "deezer", "musicbrainz"],
        writeTags: Bool = true,
        embedCover: Bool = true,
        renameFiles: Bool = true,
        minScore: Int = 45,
        limit: Int = 5
    ) {
        self.online = online
        self.providers = providers
        self.writeTags = writeTags
        self.embedCover = embedCover
        self.renameFiles = renameFiles
        self.minScore = minScore
        self.limit = limit
    }
}

public struct MusicCoverOption: Codable, Equatable, Identifiable {
    public var id: String { key }
    public let key: String
    public let provider: String
    public let url: String
    public let preview: String?
    public let width: Int
    public let sameAs: [String]
}

public struct MusicPlanAlternative: Codable, Equatable {
    public let artist: String?
    public let title: String
    public let score: Int
}

public struct MusicPlanRow: Codable, Equatable, Identifiable {
    public let id: String
    public let path: String
    public let fileName: String
    public let proposedName: String
    public let changed: Bool
    public let parsedArtist: String?
    public let parsedTitle: String
    public let parsedTrack: Int?
    public let dropped: [String]
    public let parseConfidence: Int
    public let alternatives: [MusicPlanAlternative]
    public let album: String?
    public let albumArtist: String?
    public let year: Int?
    public let trackNumber: Int?
    public let discNumber: Int?
    public let genre: String?
    public let covers: [MusicCoverOption]
    public let chosenCover: String?
    public let providers: [String]
    public let confidence: Int
    public let notes: [String]
    public let alreadyTagged: Bool
    public let currentCover: String?
    public let needsWrite: Bool
    public let status: String
}

public struct MusicPlanResponse: Codable, Equatable {
    public let rows: [MusicPlanRow]
    public let summary: String
    public let total: Int
    public let ready: Int
    public let review: Int
    public let unmatched: Int
    public let coverChoice: Int
    public let providersUsed: [String]
    public let online: Bool
}

public struct MusicRowDecision: Codable, Equatable {
    public var path: String
    public var cover: String?
    public var fileName: String?
    public var title: String?
    public var artist: String?
    public var album: String?
    public var year: Int?
    public var trackNumber: Int?

    public init(
        path: String,
        cover: String? = nil,
        fileName: String? = nil,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        year: Int? = nil,
        trackNumber: Int? = nil
    ) {
        self.path = path
        self.cover = cover
        self.fileName = fileName
        self.title = title
        self.artist = artist
        self.album = album
        self.year = year
        self.trackNumber = trackNumber
    }
}

public struct MusicApplyRow: Codable, Equatable {
    public let row: MusicPlanRow
    public let decision: MusicRowDecision?

    public init(row: MusicPlanRow, decision: MusicRowDecision? = nil) {
        self.row = row
        self.decision = decision
    }
}

public struct MusicApplyResult: Codable, Equatable {
    public let tagged: Int
    public let renamed: Int
    public let skipped: Int
    public let failed: Int
    public let errors: [String]
    public let manifest: String
    public let files: [String]
}

public struct MusicManifestSummary: Codable, Equatable, Identifiable {
    public var id: String { path }
    public let path: String
    public let createdAt: String
    public let entryCount: Int
    public let fileName: String
}

public struct MusicRevertResult: Codable, Equatable {
    public let reverted: Int
    public let failed: Int
    public let errors: [String]
}

public struct MusicNameParse: Codable, Equatable {
    public let artist: String?
    public let title: String
    public let display: String
    public let track: Int?
    public let version: String?
    public let featured: [String]
    public let dropped: [String]
    public let confidence: Int
    public let alternatives: [String]
    public let currentCover: String?
}

// MARK: - Túnel directo YouTube -> iPhone (FFI)

public struct YtTrackKind: Codable, Equatable, Hashable {
    public let label: String
    public let confidence: Int
    public let evidence: [String]

    public var isLikelyMusic: Bool {
        label == "music" || label == "unknown"
    }

    public var displayBadge: String {
        switch label {
        case "music": return "Música"
        case "short": return "Short"
        case "video": return "Video"
        default: return "Sin clasificar"
        }
    }
}

public struct YtTrackEntry: Identifiable, Codable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let cleanName: String
    public let url: String
    public let channel: String?
    public let durationSecs: Double?
    public let thumbnailUrl: String?
    public let index: Int
    public let available: Bool
    public let kind: YtTrackKind

    public var formattedDuration: String {
        guard let d = durationSecs, d.isFinite, d > 0 else { return "--:--" }
        let total = Int(d.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

public struct YtPlaylistInfo: Codable, Equatable {
    public let title: String
    public let kind: String
    public let entries: [YtTrackEntry]
    public let total: Int?
}

public struct YtPlaylistSummary: Identifiable, Codable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let itemCount: Int
}

public struct YtOAuthStatus: Codable, Equatable {
    public let hasConfig: Bool
    public let connected: Bool

    public static let empty = YtOAuthStatus(hasConfig: false, connected: false)
}

public struct YtOAuthLoginStart: Codable, Equatable {
    public let authUrl: String
    public let redirectUri: String
    public let state: String
}

public struct YtDownloadResult: Codable, Equatable {
    public let videoId: String
    public let title: String
    public let channel: String?
    public let cleanName: String
    public let durationSecs: Double?
    public let thumbnailUrl: String?
    public let mimeType: String
    public let itag: Int
    public let bytesDownloaded: Int64
    public let destPath: String
}

public struct YtBasicTagResult: Codable, Equatable {
    public let tagged: Bool
    public let coverEmbedded: Bool
    public let title: String
    public let artist: String?
}
