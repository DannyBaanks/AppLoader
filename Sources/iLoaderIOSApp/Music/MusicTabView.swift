import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

private enum MusicSection: String, CaseIterable, Identifiable {
    case youtube = "YouTube"
    case songs = "Descargadas"
    case home = "Inicio"
    case artists = "Artistas"
    case albums = "Álbumes"
    case playlists = "Playlists"

    var id: String { rawValue }
}

struct MusicTabView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var audio: AudioEngine
    @StateObject private var ytStore: YouTubeDownloadStore

    @State private var section: MusicSection = .youtube
    @State private var query = ""
    @State private var showSettings = false
    @State private var showMetadata = false
    @State private var showFileImporter = false
    @State private var showCreatePlaylist = false
    @State private var newPlaylistName = ""

    init(library: LibraryStore, audio: AudioEngine) {
        self.library = library
        self.audio = audio
        _ytStore = StateObject(wrappedValue: YouTubeDownloadStore(musicRootURL: library.musicRootURL))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                sectionPicker
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .padding(.bottom, 8)
                    .background(ISyTheme.background)

                Group {
                    switch section {
                    case .youtube:
                        YouTubeDownloadView(store: ytStore, library: library)
                    case .home:
                        homeContent
                    case .songs:
                        songsContent
                    case .artists:
                        artistsContent
                    case .albums:
                        albumsContent
                    case .playlists:
                        playlistsContent
                    }
                }
            }
            .background(ISyTheme.background)
            .navigationTitle("Música")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showMetadata = true
                    } label: {
                        Image(systemName: "wand.and.stars")
                            .foregroundStyle(ISyTheme.electricPurple)
                    }
                    .accessibilityLabel("Preparar metadatos")

                    Button {
                        showFileImporter = true
                    } label: {
                        Image(systemName: "plus.circle")
                            .foregroundStyle(ISyTheme.neonGreen)
                    }
                    .accessibilityLabel("Importar audio")

                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .foregroundStyle(ISyTheme.textPrimary)
                    }
                    .accessibilityLabel("Ajustes de Música")
                }
            }
            .sheet(isPresented: $showSettings) {
                MusicSettingsView(
                    library: library,
                    audio: audio,
                    openMetadata: { showMetadata = true }
                )
            }
            .sheet(isPresented: $showMetadata) {
                MusicMetadataSheet(library: library)
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.audio],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    library.importFromFiles(urls: urls)
                }
            }
            .alert("Nueva playlist", isPresented: $showCreatePlaylist) {
                TextField("Nombre", text: $newPlaylistName)
                Button("Crear") {
                    library.createUserPlaylist(name: newPlaylistName)
                    newPlaylistName = ""
                }
                Button("Cancelar", role: .cancel) { newPlaylistName = "" }
            }
        }
    }

    private var sectionPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MusicSection.allCases) { item in
                    let active = section == item
                    Button {
                        section = item
                    } label: {
                        Text(item.rawValue)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(active ? ISyTheme.neonGreen : ISyTheme.surface)
                            .foregroundStyle(active ? Color.black : ISyTheme.textPrimary)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var favoriteTracks: [Track] {
        library.tracks.filter { library.isFavorite($0.id) }
    }

    private var recentTracks: [Track] {
        let map = Dictionary(uniqueKeysWithValues: library.tracks.map { ($0.id, $0) })
        var seen = Set<String>()
        var out: [Track] = []
        for entry in library.state.history {
            if !seen.contains(entry.trackId), let t = map[entry.trackId] {
                seen.insert(entry.trackId)
                out.append(t)
                if out.count >= 10 { break }
            }
        }
        return out
    }

    private var homeContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("iLoader Music")
                            .font(.title.weight(.bold))
                            .foregroundStyle(ISyTheme.textPrimary)
                        Text("100% Offline • \(library.tracks.count) canciones")
                            .font(.caption)
                            .foregroundStyle(ISyTheme.neonGreen)
                    }
                    Spacer()
                    if library.state.showMalbolgato {
                        MalbolgatoBadge(size: 38)
                    }
                }

                if library.tracks.isEmpty {
                    VStack(spacing: 14) {
                        if library.state.showMalbolgato {
                            MalbolgatoBadge(size: 64)
                        }
                        Text("Tu biblioteca local está vacía")
                            .font(.headline)
                            .foregroundStyle(ISyTheme.textPrimary)
                        Text("Sincroniza música desde iLoader Music Desktop por AFC (Documents/Música) o impórtala desde la app Archivos.")
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(ISyTheme.textSecondary)
                        HStack(spacing: 10) {
                            Button("Importar audio") { showFileImporter = true }
                                .buttonStyle(.borderedProminent)
                                .tint(ISyTheme.electricPurple)
                            Button("Reescanear") { library.reloadLibrary() }
                                .buttonStyle(.bordered)
                                .tint(ISyTheme.neonGreen)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .background(ISyTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                } else {
                    HStack(spacing: 12) {
                        Button(action: { audio.play(tracks: library.tracks, startAt: 0) }) {
                            Label("Reproducir todo", systemImage: "play.fill")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(ISyTheme.accentGradient)
                                .foregroundStyle(Color.black)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        Button(action: {
                            library.state.shuffleEnabled = true
                            library.savePersistedState()
                            audio.play(tracks: library.tracks, startAt: Int.random(in: 0..<library.tracks.count))
                        }) {
                            Label("Aleatorio", systemImage: "shuffle")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(ISyTheme.surfaceElevated)
                                .foregroundStyle(ISyTheme.textPrimary)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }

                    Button {
                        showMetadata = true
                    } label: {
                        HStack {
                            Image(systemName: "wand.and.stars")
                                .foregroundStyle(ISyTheme.electricPurple)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Preparar metadatos y portadas")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ISyTheme.textPrimary)
                                Text("Motor Rust (iTunes, Deezer, MusicBrainz + lofty)")
                                    .font(.caption2)
                                    .foregroundStyle(ISyTheme.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(ISyTheme.textSecondary)
                        }
                        .padding(12)
                        .background(ISyTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    if !favoriteTracks.isEmpty {
                        Text("Favoritos")
                            .font(.headline)
                            .foregroundStyle(ISyTheme.textPrimary)
                        ForEach(Array(favoriteTracks.prefix(6).enumerated()), id: \.element.id) { idx, track in
                            MusicTrackRow(library: library, audio: audio, track: track) {
                                audio.play(tracks: favoriteTracks, startAt: idx)
                            }
                        }
                    }

                    if !recentTracks.isEmpty {
                        Text("Escuchado recientemente")
                            .font(.headline)
                            .foregroundStyle(ISyTheme.textPrimary)
                        ForEach(Array(recentTracks.enumerated()), id: \.element.id) { idx, track in
                            MusicTrackRow(library: library, audio: audio, track: track) {
                                audio.play(tracks: recentTracks, startAt: idx)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 100)
        }
        .refreshable { library.reloadLibrary() }
    }

    private var filteredSongs: [Track] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return library.tracks }
        return library.tracks.filter {
            $0.title.lowercased().contains(q)
                || $0.displayArtist.lowercased().contains(q)
                || $0.displayAlbum.lowercased().contains(q)
        }
    }

    private var songsContent: some View {
        List {
            ForEach(Array(filteredSongs.enumerated()), id: \.element.id) { idx, track in
                MusicTrackRow(library: library, audio: audio, track: track) {
                    audio.play(tracks: filteredSongs, startAt: idx)
                }
                .listRowBackground(ISyTheme.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .background(ISyTheme.background)
        .searchable(text: $query, prompt: "Buscar canción, artista o álbum")
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 80) }
    }

    private var artistsContent: some View {
        List(library.artists, id: \.self) { artist in
            let artistTracks = library.tracks.filter { $0.displayArtist == artist }
            NavigationLink {
                MusicTrackCollectionView(title: artist, tracks: artistTracks, library: library, audio: audio)
            } label: {
                HStack {
                    Image(systemName: "person.wave.2.fill")
                        .foregroundStyle(ISyTheme.electricPurple)
                    VStack(alignment: .leading) {
                        Text(artist).foregroundStyle(ISyTheme.textPrimary)
                        Text("\(artistTracks.count) canciones")
                            .font(.caption)
                            .foregroundStyle(ISyTheme.textSecondary)
                    }
                }
            }
            .listRowBackground(ISyTheme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(ISyTheme.background)
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 80) }
    }

    private var albumsContent: some View {
        List(library.albums, id: \.album) { item in
            NavigationLink {
                MusicTrackCollectionView(title: item.album, tracks: item.tracks, library: library, audio: audio)
            } label: {
                HStack(spacing: 12) {
                    ArtworkImageView(
                        url: item.tracks.first.flatMap { library.artworkURL(for: $0) },
                        audioURL: item.tracks.first.map { library.fileURL(for: $0) },
                        title: item.album,
                        cornerRadius: 8,
                        size: 48
                    )
                    VStack(alignment: .leading) {
                        Text(item.album).foregroundStyle(ISyTheme.textPrimary)
                        Text("\(item.artist) • \(item.tracks.count) pistas")
                            .font(.caption)
                            .foregroundStyle(ISyTheme.textSecondary)
                    }
                }
            }
            .listRowBackground(ISyTheme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(ISyTheme.background)
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 80) }
    }

    private var playlistsContent: some View {
        List {
            Button {
                showCreatePlaylist = true
            } label: {
                Label("Crear nueva playlist", systemImage: "plus.circle.fill")
                    .foregroundStyle(ISyTheme.neonGreen)
            }
            .listRowBackground(ISyTheme.surface)

            ForEach(library.playlists) { playlist in
                let items = library.tracks(for: playlist)
                NavigationLink {
                    MusicTrackCollectionView(title: playlist.name, tracks: items, library: library, audio: audio)
                } label: {
                    HStack {
                        Image(systemName: "music.note.list")
                            .foregroundStyle(ISyTheme.neonGreen)
                        VStack(alignment: .leading) {
                            Text(playlist.name).foregroundStyle(ISyTheme.textPrimary)
                            Text("\(items.count) canciones")
                                .font(.caption)
                                .foregroundStyle(ISyTheme.textSecondary)
                        }
                    }
                }
                .listRowBackground(ISyTheme.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .background(ISyTheme.background)
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 80) }
    }
}

private struct MusicTrackCollectionView: View {
    let title: String
    let tracks: [Track]
    @ObservedObject var library: LibraryStore
    @ObservedObject var audio: AudioEngine

    var body: some View {
        List {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                MusicTrackRow(library: library, audio: audio, track: track) {
                    audio.play(tracks: tracks, startAt: idx)
                }
                .listRowBackground(ISyTheme.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .background(ISyTheme.background)
        .navigationTitle(title)
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 80) }
    }
}

private struct MusicTrackRow: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var audio: AudioEngine
    let track: Track
    let onPlay: () -> Void

    var isActive: Bool { audio.currentTrack?.id == track.id }

    var body: some View {
        HStack(spacing: 12) {
            ArtworkImageView(
                url: library.artworkURL(for: track),
                audioURL: library.fileURL(for: track),
                title: track.title,
                cornerRadius: 8,
                size: 46
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.body.weight(isActive ? .semibold : .regular))
                    .foregroundStyle(isActive ? ISyTheme.neonGreen : ISyTheme.textPrimary)
                    .lineLimit(1)
                Text("\(track.displayArtist) • \(track.displayAlbum)")
                    .font(.caption)
                    .foregroundStyle(ISyTheme.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(track.formattedDuration)
                .font(.caption.monospacedDigit())
                .foregroundStyle(ISyTheme.textSecondary)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
        .contextMenu {
            Button(action: { audio.enqueueNext(track) }) {
                Label("Reproducir a continuación", systemImage: "text.insert")
            }
            Button(action: { audio.appendToQueue(track) }) {
                Label("Añadir a la cola", systemImage: "text.append")
            }
            Button(action: { library.toggleFavorite(track.id) }) {
                Label(
                    library.isFavorite(track.id) ? "Quitar de favoritos" : "Favorito",
                    systemImage: library.isFavorite(track.id) ? "heart.slash" : "heart"
                )
            }
            Button(role: .destructive, action: { library.deleteTrackFromDevice(track) }) {
                Label("Eliminar del iPhone", systemImage: "trash")
            }
        }
    }
}
