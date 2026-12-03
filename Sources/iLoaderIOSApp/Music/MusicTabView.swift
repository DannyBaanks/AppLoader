import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

private enum MusicSection: String, CaseIterable, Identifiable {
    case youtube = "YouTube"
    case downloaded = "Descargadas"

    var id: String { rawValue }
}

struct MusicTabView: View {
    @ObservedObject var library: LibraryStore
    @StateObject private var ytStore: YouTubeDownloadStore
    @Environment(\.openURL) private var openURL

    @State private var section: MusicSection = .youtube
    @State private var query = ""
    @State private var showMetadata = false
    @State private var showFileImporter = false
    @State private var editingTrack: Track?
    @State private var shareURLs: [URL] = []
    @State private var showShareSheet = false

    init(library: LibraryStore) {
        self.library = library
        _ytStore = StateObject(wrappedValue: YouTubeDownloadStore(musicRootURL: library.musicRootURL))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                sectionPicker
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .padding(.bottom, 8)
                    .background(ISyTheme.background)

                Group {
                    switch section {
                    case .youtube:
                        YouTubeDownloadView(store: ytStore, library: library)
                    case .downloaded:
                        downloadedContent
                    }
                }

                bottomISyMusicImportBar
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
                }
            }
            .sheet(isPresented: $showMetadata) {
                MusicMetadataSheet(library: library)
            }
            .sheet(item: $editingTrack) { track in
                TrackQuickMetadataEditor(track: track, library: library)
            }
            .sheet(isPresented: $showShareSheet) {
                MusicShareSheet(items: shareURLs)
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
        }
    }

    private var sectionPicker: some View {
        HStack(spacing: 8) {
            ForEach(MusicSection.allCases) { item in
                let active = section == item
                let badge = item == .downloaded && !library.tracks.isEmpty ? " (\(library.tracks.count))" : ""
                Button {
                    section = item
                    if item == .downloaded {
                        library.reloadLibrary()
                    }
                } label: {
                    Text("\(item.rawValue)\(badge)")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            active ? ISyTheme.neonGreen : ISyTheme.surface,
                            in: Capsule()
                        )
                        .foregroundStyle(active ? .black : ISyTheme.textPrimary)
                }
            }
        }
    }

    // MARK: - Barra inferior para importar a tu PWA de ISyMusic (Inicio)

    private var bottomISyMusicImportBar: some View {
        VStack(spacing: 6) {
            Divider().overlay(ISyTheme.border)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Listo para tu PWA de ISyMusic")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ISyTheme.textPrimary)
                    Text("Abre ISyMusic en Inicio → Importar → \(ytStore.activeDownloadFolderLabel)")
                        .font(.caption2)
                        .foregroundStyle(ISyTheme.textSecondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

                Button {
                    if let url = ytStore.filesAppURL {
                        openURL(url)
                    }
                } label: {
                    Label("Archivos", systemImage: "folder.fill")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, ALSpacing.md)
                        .frame(minHeight: ALSpacing.touchMin)
                        .background(ISyTheme.electricPurple, in: ALShape.control)
                        .foregroundStyle(.white)
                }

                Button {
                    let urls = ytStore.recentDownloadedURLs.isEmpty
                        ? library.tracks.map { library.fileURL(for: $0) }
                        : ytStore.recentDownloadedURLs
                    if !urls.isEmpty {
                        shareURLs = urls
                        showShareSheet = true
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.bold))
                        .frame(minWidth: ALSpacing.touchMin, minHeight: ALSpacing.touchMin)
                        .background(ISyTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(ISyTheme.neonGreen)
                }
                .disabled(ytStore.recentDownloadedURLs.isEmpty && library.tracks.isEmpty)
                .accessibilityLabel("Compartir pistas .m4a")
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 10)
        }
        .background(ISyTheme.background)
    }

    // MARK: - Descargadas (gestión de archivos y edición de metadatos para ISyMusic)

    private var filteredTracks: [Track] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return library.tracks }
        return library.tracks.filter {
            $0.title.lowercased().contains(q)
                || $0.artist.lowercased().contains(q)
                || $0.album.lowercased().contains(q)
                || $0.relativePath.lowercased().contains(q)
        }
    }

    private var downloadedContent: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(ISyTheme.textSecondary)
                    TextField("Buscar en descargadas…", text: $query)
                        .foregroundStyle(ISyTheme.textPrimary)
                        .autocorrectionDisabled()
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(ISyTheme.textSecondary)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(ISyTheme.surface, in: RoundedRectangle(cornerRadius: 12))

                HStack(spacing: 8) {
                    Button {
                        showMetadata = true
                    } label: {
                        Label("Auto-etiquetar (HD)", systemImage: "wand.and.stars")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(ISyTheme.electricPurple, in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.white)
                    }
                    .disabled(library.tracks.isEmpty)

                    Button {
                        shareURLs = filteredTracks.map { library.fileURL(for: $0) }
                        if !shareURLs.isEmpty {
                            showShareSheet = true
                        }
                    } label: {
                        Label("Compartir", systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(ISyTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(ISyTheme.neonGreen)
                    }
                    .disabled(filteredTracks.isEmpty)

                    Button {
                        library.reloadLibrary()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.bold))
                            .padding(9)
                            .background(ISyTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(ISyTheme.textPrimary)
                    }
                    .accessibilityLabel("Recargar")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 10)

            if filteredTracks.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 36))
                        .foregroundStyle(ISyTheme.textSecondary)
                    Text(library.tracks.isEmpty ? "Aún no hay pistas descargadas" : "Sin coincidencias")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ISyTheme.textPrimary)
                    Text("Descarga desde la pestaña YouTube para verlas aquí, editar sus tags y pasarlas a ISyMusic.")
                        .font(.caption)
                        .foregroundStyle(ISyTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredTracks) { track in
                            downloadedTrackRow(track)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 24)
                }
            }
        }
        .background(ISyTheme.background)
    }

    private func downloadedTrackRow(_ track: Track) -> some View {
        HStack(spacing: 10) {
            ArtworkImageView(
                url: library.artworkURL(for: track),
                audioURL: library.fileURL(for: track),
                title: track.title,
                cornerRadius: 8,
                size: 48
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ISyTheme.textPrimary)
                    .lineLimit(1)
                Text("\(track.displayArtist) • \(track.displayAlbum)")
                    .font(.caption)
                    .foregroundStyle(ISyTheme.textSecondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(track.format.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(ISyTheme.surfaceElevated, in: Capsule())
                        .foregroundStyle(ISyTheme.neonGreen)
                    Text(track.formattedDuration)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(ISyTheme.textSecondary)
                    Text(ByteCountFormatter.string(fromByteCount: track.sizeBytes, countStyle: .file))
                        .font(.caption2)
                        .foregroundStyle(ISyTheme.textSecondary)
                }
            }

            Spacer(minLength: 4)

            Button {
                editingTrack = track
            } label: {
                Image(systemName: "pencil.circle.fill")
                    .font(.title3)
                    .foregroundStyle(ISyTheme.electricPurple)
            }
            .accessibilityLabel("Editar metadatos")

            Button {
                shareURLs = [library.fileURL(for: track)]
                showShareSheet = true
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.subheadline)
                    .foregroundStyle(ISyTheme.textSecondary)
            }
            .accessibilityLabel("Compartir pista")
        }
        .padding(10)
        .background(ISyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(ISyTheme.border, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            editingTrack = track
        }
        .contextMenu {
            Button {
                editingTrack = track
            } label: {
                Label("Editar metadatos", systemImage: "pencil")
            }
            Button {
                shareURLs = [library.fileURL(for: track)]
                showShareSheet = true
            } label: {
                Label("Compartir .m4a", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive) {
                deleteTrack(track)
            } label: {
                Label("Eliminar archivo", systemImage: "trash")
            }
        }
    }

    private func deleteTrack(_ track: Track) {
        library.deleteTrackFromDevice(track)
    }
}

// MARK: - Editor de metadatos por pista (manual exacto + búsqueda HD iTunes/Deezer/MusicBrainz)

private struct TrackQuickMetadataEditor: View {
    let track: Track
    @ObservedObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var artist: String
    @State private var album: String
    @State private var yearText: String
    @State private var trackNumberText: String
    @State private var renameFile = false

    @State private var plannedRow: MusicPlanRow?
    @State private var selectedCoverKey: String = ""
    @State private var isLookingUp = false
    @State private var isSaving = false
    @State private var lookupStatus: String?
    @State private var errorMessage: String?
    @State private var showDeleteConfirm = false

    init(track: Track, library: LibraryStore) {
        self.track = track
        self.library = library
        _title = State(initialValue: track.title)
        _artist = State(initialValue: track.artist == "Artista desconocido" ? "" : track.artist)
        _album = State(initialValue: track.album == "Importado" || track.album == "Sincronizado" ? "" : track.album)
        _yearText = State(initialValue: track.year.map(String.init) ?? "")
        _trackNumberText = State(initialValue: track.trackNumber.map(String.init) ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        ArtworkImageView(
                            url: library.artworkURL(for: track),
                            audioURL: library.fileURL(for: track),
                            title: track.title,
                            cornerRadius: 10,
                            size: 60
                        )
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.relativePath)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Text("\(track.format.uppercased()) • \(track.formattedDuration) • \(ByteCountFormatter.string(fromByteCount: track.sizeBytes, countStyle: .file))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section("Etiquetas del archivo") {
                    TextField("Título", text: $title)
                    TextField("Artista", text: $artist)
                    TextField("Álbum", text: $album)
                    HStack {
                        TextField("Año (ej. 2024)", text: $yearText)
                            .keyboardType(.numberPad)
                        Divider()
                        TextField("Pista #", text: $trackNumberText)
                            .keyboardType(.numberPad)
                    }
                    Toggle("Renombrar archivo a Artista - Título", isOn: $renameFile)
                        .tint(ISyTheme.electricPurple)
                }

                Section("Autocompletar metadatos y portada HD") {
                    Button {
                        runOnlineLookup()
                    } label: {
                        HStack {
                            if isLookingUp {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "wand.and.stars")
                            }
                            Text(isLookingUp ? "Buscando en iTunes / Deezer / MusicBrainz…" : "Buscar metadatos y portada HD")
                        }
                        .foregroundStyle(ISyTheme.electricPurple)
                    }
                    .disabled(isLookingUp || isSaving)

                    if let status = lookupStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(ISyTheme.neonGreen)
                    }

                    if let row = plannedRow, !row.covers.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Elige portada a embeber:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    Button {
                                        selectedCoverKey = ""
                                    } label: {
                                        VStack(spacing: 3) {
                                            RoundedRectangle(cornerRadius: 8)
                                                .fill(ISyTheme.surfaceElevated)
                                                .frame(width: 56, height: 56)
                                                .overlay(
                                                    Text("Actual")
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(ISyTheme.textSecondary)
                                                )
                                            Text("Conservar")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(selectedCoverKey.isEmpty ? ISyTheme.neonGreen : .secondary)
                                        }
                                        .padding(3)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10)
                                                .stroke(selectedCoverKey.isEmpty ? ISyTheme.neonGreen : Color.clear, lineWidth: 2)
                                        )
                                    }
                                    .buttonStyle(.plain)

                                    ForEach(row.covers) { cover in
                                        let chosen = selectedCoverKey == cover.key
                                        Button {
                                            selectedCoverKey = cover.key
                                        } label: {
                                            VStack(spacing: 3) {
                                                #if canImport(UIKit)
                                                if let img = ArtworkCache.shared.image(fromDataURL: cover.preview) {
                                                    Image(uiImage: img)
                                                        .resizable()
                                                        .scaledToFill()
                                                        .frame(width: 56, height: 56)
                                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                                } else {
                                                    RoundedRectangle(cornerRadius: 8)
                                                        .fill(ISyTheme.surfaceElevated)
                                                        .frame(width: 56, height: 56)
                                                        .overlay(Image(systemName: "photo").foregroundStyle(ISyTheme.textSecondary))
                                                }
                                                #endif
                                                Text(cover.provider)
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(chosen ? ISyTheme.neonGreen : .secondary)
                                            }
                                            .padding(3)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10)
                                                    .stroke(chosen ? ISyTheme.neonGreen : Color.clear, lineWidth: 2)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }

                if let err = errorMessage {
                    Section {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("Eliminar archivo del iPhone", systemImage: "trash")
                    }
                    .disabled(isSaving || isLookingUp)
                }
            }
            .navigationTitle("Editar metadatos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Guardando…" : "Guardar") {
                        save()
                    }
                    .disabled(isSaving || isLookingUp || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .confirmationDialog(
                "¿Eliminar «\(track.title)» del iPhone?",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("Eliminar archivo", role: .destructive) {
                    library.deleteTrackFromDevice(track)
                    dismiss()
                }
                Button("Cancelar", role: .cancel) {}
            }
        }
    }

    private func runOnlineLookup() {
        isLookingUp = true
        errorMessage = nil
        lookupStatus = nil
        let filePath = library.fileURL(for: track).path
        let customFolder = library.customFolderURL
        let cacheDir = library.metadataCacheDirURL.path
        let curTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let curArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = track.durationMs > 0 ? track.durationSeconds : nil

        Task.detached(priority: .userInitiated) {
            let scoped = customFolder?.startAccessingSecurityScopedResource() ?? false
            defer { if scoped { customFolder?.stopAccessingSecurityScopedResource() } }
            do {
                let req = MusicPlanRequest(
                    path: filePath,
                    title: curTitle.isEmpty ? nil : curTitle,
                    channel: curArtist.isEmpty ? nil : curArtist,
                    durationSecs: duration
                )
                let settings = MusicTagSettings(online: true, renameFiles: false)
                let plan = try RustBridge.musicPlanTags(
                    requests: [req],
                    settings: settings,
                    cacheDir: cacheDir
                ) { _, _ in }

                await MainActor.run {
                    isLookingUp = false
                    if let row = plan.rows.first {
                        plannedRow = row
                        if !row.parsedTitle.isEmpty { title = row.parsedTitle }
                        if let a = row.parsedArtist, !a.isEmpty { artist = a }
                        if let al = row.album, !al.isEmpty { album = al }
                        if let y = row.year { yearText = String(y) }
                        if let tn = row.trackNumber { trackNumberText = String(tn) }
                        selectedCoverKey = row.chosenCover ?? row.covers.first?.key ?? ""
                        let providers = row.providers.isEmpty ? "local" : row.providers.joined(separator: ", ")
                        lookupStatus = "Encontrado (\(providers)) · confianza \(row.confidence)%. Revisa y pulsa Guardar."
                    } else {
                        lookupStatus = "Sin coincidencias online. Puedes editar los campos a mano."
                    }
                }
            } catch {
                await MainActor.run {
                    isLookingUp = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func save() {
        isSaving = true
        errorMessage = nil
        let filePath = library.fileURL(for: track).path
        let customFolder = library.customFolderURL
        let cacheDir = library.metadataCacheDirURL.path
        let manifestDir = library.musicRootURL.path
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let newArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let newAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
        let newYear = Int(yearText.trimmingCharacters(in: .whitespacesAndNewlines))
        let newTrackNum = Int(trackNumberText.trimmingCharacters(in: .whitespacesAndNewlines))
        let wantRename = renameFile
        let existingRow = plannedRow
        let chosenCover = selectedCoverKey
        let ext = track.format

        Task.detached(priority: .userInitiated) {
            let scoped = customFolder?.startAccessingSecurityScopedResource() ?? false
            defer { if scoped { customFolder?.stopAccessingSecurityScopedResource() } }
            do {
                let baseRow: MusicPlanRow
                if let existingRow {
                    baseRow = existingRow
                } else {
                    let req = MusicPlanRequest(path: filePath)
                    let offlineSettings = MusicTagSettings(online: false, embedCover: false, renameFiles: false)
                    let plan = try RustBridge.musicPlanTags(
                        requests: [req],
                        settings: offlineSettings,
                        cacheDir: cacheDir
                    ) { _, _ in }
                    guard let first = plan.rows.first else {
                        throw NSError(domain: "TrackMetadata", code: -1, userInfo: [
                            NSLocalizedDescriptionKey: "No se pudo leer el archivo de audio."
                        ])
                    }
                    baseRow = first
                }

                let desiredFileName: String? = wantRename
                    ? (newArtist.isEmpty ? "\(newTitle).\(ext)" : "\(newArtist) - \(newTitle).\(ext)")
                    : nil

                let decision = MusicRowDecision(
                    path: filePath,
                    cover: chosenCover.isEmpty ? "" : chosenCover,
                    fileName: desiredFileName,
                    title: newTitle,
                    artist: newArtist.isEmpty ? nil : newArtist,
                    album: newAlbum.isEmpty ? nil : newAlbum,
                    year: newYear,
                    trackNumber: newTrackNum
                )

                let applySettings = MusicTagSettings(
                    online: !chosenCover.isEmpty,
                    writeTags: true,
                    embedCover: !chosenCover.isEmpty,
                    renameFiles: wantRename
                )

                let res = try RustBridge.musicApplyTags(
                    rows: [MusicApplyRow(row: baseRow, decision: decision)],
                    settings: applySettings,
                    manifestDir: manifestDir
                ) { _, _ in }

                if res.failed > 0, let firstErr = res.errors.first {
                    throw NSError(domain: "TrackMetadata", code: -2, userInfo: [
                        NSLocalizedDescriptionKey: firstErr
                    ])
                }

                await MainActor.run {
                    library.reloadLibrary()
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isSaving = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

private struct MusicShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
