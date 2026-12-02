import SwiftUI
import SafariServices
import UniformTypeIdentifiers
import iLoaderIOSCore

struct YouTubeDownloadView: View {
    @ObservedObject var store: YouTubeDownloadStore
    @ObservedObject var library: LibraryStore
    @Environment(\.openURL) private var openURL

    @State private var showClientImporter = false
    @State private var showManualOAuthSheet = false
    @State private var manualClientId = ""
    @State private var manualClientSecret = ""
    @State private var showOAuthSection = false
    @State private var showShareSheet = false

    private let isyMusicURL = URL(string: "https://dannybaanks.github.io/ISyMusic/")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                isyMusicBanner
                searchAndLinkCard
                oauthAccountCard

                if store.isDownloading {
                    downloadProgressCard
                }

                if let banner = store.statusBanner {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(ISyTheme.neonGreen)
                        Text(banner)
                            .font(.caption)
                            .foregroundStyle(ISyTheme.textPrimary)
                        Spacer()
                    }
                    .padding(10)
                    .background(ISyTheme.neonGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                if let err = store.errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(ISyTheme.danger)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(ISyTheme.textPrimary)
                        Spacer()
                    }
                    .padding(10)
                    .background(ISyTheme.danger.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                }

                if !store.recentDownloadedURLs.isEmpty && !store.isDownloading {
                    recentExportsBar
                }

                if store.isLoadingList {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(ISyTheme.neonGreen)
                        Text("Consultando YouTube…")
                            .font(.subheadline)
                            .foregroundStyle(ISyTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else if let info = store.playlistInfo {
                    resultsSection(info: info)
                } else {
                    emptyTipsCard
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 110)
        }
        .background(ISyTheme.background)
        .fileImporter(
            isPresented: $showClientImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                store.importClientSecretFile(url: url)
            }
        }
        .sheet(isPresented: Binding(
            get: { store.activeSafariURL != nil },
            set: { if !$0 { store.cancelOAuthLoginIfNeeded() } }
        )) {
            if let url = store.activeSafariURL {
                SafariSheetView(url: url)
                    .ignoresSafeArea()
            }
        }
        .sheet(isPresented: $showManualOAuthSheet) {
            manualOAuthSheet
        }
        .sheet(isPresented: $showShareSheet) {
            ShareActivitySheet(items: store.recentDownloadedURLs)
        }
    }

    // MARK: - Banner ISyMusic

    private var isyMusicBanner: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [ISyTheme.electricPurple, ISyTheme.neonGreen],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 40, height: 40)
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.black)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Túnel YouTube → iPhone")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(ISyTheme.textPrimary)
                Text("Guarda .m4a etiquetados en Archivos → AppLoader → Music para ISyMusic")
                    .font(.caption2)
                    .foregroundStyle(ISyTheme.textSecondary)
            }

            Spacer()

            Button {
                openURL(isyMusicURL)
            } label: {
                Label("ISyMusic", systemImage: "arrow.up.right.square")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(ISyTheme.electricPurple, in: Capsule())
                    .foregroundStyle(.white)
            }
        }
        .padding(12)
        .background(ISyTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(ISyTheme.border, lineWidth: 1)
        )
    }

    // MARK: - Barra de búsqueda / URL directa

    private var searchAndLinkCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(ISyTheme.textSecondary)
                    TextField("Pega link de YouTube / playlist o busca canción…", text: $store.inputQuery)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(ISyTheme.textPrimary)
                        .submitLabel(.search)
                        .onSubmit {
                            store.resolveInput()
                        }
                    if !store.inputQuery.isEmpty {
                        Button {
                            store.inputQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(ISyTheme.textSecondary)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(ISyTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))

                #if canImport(UIKit)
                Button {
                    if let clip = UIPasteboard.general.string, !clip.isEmpty {
                        store.inputQuery = clip
                        store.resolveInput()
                    }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.subheadline.weight(.semibold))
                        .padding(10)
                        .background(ISyTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(ISyTheme.neonGreen)
                }
                .accessibilityLabel("Pegar del portapapeles")
                #endif
            }

            HStack(spacing: 10) {
                Button {
                    store.resolveInput()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "bolt.fill")
                        Text("Buscar / Cargar")
                            .font(.subheadline.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(ISyTheme.neonGreen, in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(.black)
                }
                .disabled(store.isLoadingList || store.inputQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Toggle(isOn: $store.autoEnrichTags) {
                    Text("Tags HD")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ISyTheme.textSecondary)
                }
                .toggleStyle(.switch)
                .tint(ISyTheme.electricPurple)
                .fixedSize()
            }
        }
        .padding(12)
        .background(ISyTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(ISyTheme.border, lineWidth: 1)
        )
    }

    // MARK: - Cuenta YouTube (OAuth2 PKCE)

    private var oauthAccountCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showOAuthSection.toggle()
                }
            } label: {
                HStack {
                    Image(systemName: store.oauthStatus.connected ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                        .foregroundStyle(store.oauthStatus.connected ? ISyTheme.neonGreen : ISyTheme.electricPurple)
                    Text("Cuenta YouTube (Me gusta LM / Playlists)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ISyTheme.textPrimary)
                    Spacer()
                    Text(store.oauthStatus.connected ? "Conectada" : (store.oauthStatus.hasConfig ? "Lista" : "Opcional"))
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (store.oauthStatus.connected ? ISyTheme.neonGreen : ISyTheme.surfaceElevated).opacity(0.2),
                            in: Capsule()
                        )
                        .foregroundStyle(store.oauthStatus.connected ? ISyTheme.neonGreen : ISyTheme.textSecondary)
                    Image(systemName: showOAuthSection || store.oauthStatus.connected ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(ISyTheme.textSecondary)
                }
            }

            if store.oauthStatus.connected {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        quickPlaylistChip(title: "Me gusta YT Music", icon: "heart.fill", tint: ISyTheme.neonGreen) {
                            store.loadOAuthPlaylist(id: "LM", title: "Me gusta de YouTube Music")
                        }
                        quickPlaylistChip(title: "Videos Me gusta", icon: "hand.thumbsup.fill", tint: ISyTheme.electricPurple) {
                            store.loadOAuthPlaylist(id: "LL", title: "Videos que me gustan")
                        }
                        ForEach(store.userPlaylists) { pl in
                            quickPlaylistChip(title: "\(pl.title) (\(pl.itemCount))", icon: "music.note.list", tint: ISyTheme.textSecondary) {
                                store.loadOAuthPlaylist(id: pl.id, title: pl.title)
                            }
                        }
                    }
                }
            }

            if showOAuthSection {
                Divider().overlay(ISyTheme.border)
                HStack(spacing: 8) {
                    Button {
                        showClientImporter = true
                    } label: {
                        Label("Importar client_secret.json", systemImage: "doc.badge.plus")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(ISyTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                            .foregroundStyle(ISyTheme.textPrimary)
                    }

                    Button {
                        showManualOAuthSheet = true
                    } label: {
                        Text("ID/Secret")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(ISyTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                            .foregroundStyle(ISyTheme.textSecondary)
                    }

                    Spacer()

                    if store.oauthStatus.connected {
                        Button(role: .destructive) {
                            store.disconnectOAuth()
                        } label: {
                            Text("Desconectar")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ISyTheme.danger)
                        }
                    } else if store.oauthStatus.hasConfig {
                        Button {
                            store.beginOAuthLogin()
                        } label: {
                            Label(store.isLoggingIn ? "Esperando…" : "Conectar Google", systemImage: "safari")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(ISyTheme.neonGreen, in: RoundedRectangle(cornerRadius: 8))
                                .foregroundStyle(.black)
                        }
                        .disabled(store.isLoggingIn)
                    }
                }

                Text("Usa el mismo client_secret_*.json con redirect http://127.0.0.1:42813 que en iLoader desktop.")
                    .font(.caption2)
                    .foregroundStyle(ISyTheme.textSecondary)
            }
        }
        .padding(12)
        .background(ISyTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(ISyTheme.border, lineWidth: 1)
        )
    }

    private func quickPlaylistChip(title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption2)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ISyTheme.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(ISyTheme.surfaceElevated, in: Capsule())
        }
        .disabled(store.isLoadingList)
    }

    // MARK: - Progreso de descarga

    private var downloadProgressCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.currentTrackTitle.isEmpty ? "Descargando…" : store.currentTrackTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(ISyTheme.textPrimary)
                        .lineLimit(1)
                    Text(store.currentStage)
                        .font(.caption)
                        .foregroundStyle(ISyTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    store.cancelDownloads()
                } label: {
                    Text("Detener")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(ISyTheme.danger.opacity(0.2), in: Capsule())
                        .foregroundStyle(ISyTheme.danger)
                }
            }

            ProgressView(value: store.currentProgress, total: 1.0)
                .tint(ISyTheme.neonGreen)

            Text("Completadas: \(store.completedCount) / \(store.totalBatchCount)")
                .font(.caption2)
                .foregroundStyle(ISyTheme.textSecondary)
        }
        .padding(12)
        .background(ISyTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(ISyTheme.neonGreen.opacity(0.45), lineWidth: 1)
        )
    }

    private var recentExportsBar: some View {
        HStack(spacing: 10) {
            Button {
                openURL(isyMusicURL)
            } label: {
                Label("Importar en ISyMusic", systemImage: "music.note.house.fill")
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(ISyTheme.electricPurple, in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(.white)
            }

            Button {
                showShareSheet = true
            } label: {
                Label("Compartir (\(store.recentDownloadedURLs.count))", systemImage: "square.and.arrow.up")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(ISyTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(ISyTheme.textPrimary)
            }
        }
    }

    // MARK: - Resultados y lista de pistas

    private func resultsSection(info: YtPlaylistInfo) -> some View {
        let entries = store.filteredEntries
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.title)
                        .font(.headline)
                        .foregroundStyle(ISyTheme.textPrimary)
                        .lineLimit(2)
                    Text("\(entries.count) mostradas · \(info.entries.count) totales")
                        .font(.caption)
                        .foregroundStyle(ISyTheme.textSecondary)
                }
                Spacer()
                Toggle("Solo música", isOn: $store.onlyMusicFilter)
                    .labelsHidden()
                    .tint(ISyTheme.neonGreen)
                Text("Solo música")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ISyTheme.textSecondary)
            }

            HStack(spacing: 8) {
                Button {
                    store.selectAllNew(library: library)
                } label: {
                    Text("Selec. nuevas")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(ISyTheme.surfaceElevated, in: Capsule())
                        .foregroundStyle(ISyTheme.textPrimary)
                }

                if !store.selectedIds.isEmpty {
                    Button {
                        store.clearSelection()
                    } label: {
                        Text("Limpiar")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(ISyTheme.surfaceElevated, in: Capsule())
                            .foregroundStyle(ISyTheme.textSecondary)
                    }
                }

                Spacer()

                Button {
                    store.downloadSelected(library: library)
                } label: {
                    Label("Descargar (\(store.selectedIds.count))", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            store.selectedIds.isEmpty ? ISyTheme.surfaceElevated : ISyTheme.neonGreen,
                            in: Capsule()
                        )
                        .foregroundStyle(store.selectedIds.isEmpty ? ISyTheme.textSecondary : .black)
                }
                .disabled(store.selectedIds.isEmpty || store.isDownloading)
            }

            LazyVStack(spacing: 8) {
                ForEach(entries) { entry in
                    trackRow(entry)
                }
            }
        }
    }

    private func trackRow(_ entry: YtTrackEntry) -> some View {
        let selected = store.selectedIds.contains(entry.id)
        let already = store.isAlreadyDownloaded(entry, library: library)

        return HStack(spacing: 10) {
            Button {
                if entry.available {
                    store.toggleSelection(entry.id)
                }
            } label: {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? ISyTheme.neonGreen : ISyTheme.textSecondary)
            }
            .disabled(!entry.available)

            AsyncImage(url: entry.thumbnailUrl.flatMap(URL.init(string:))) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    ZStack {
                        ISyTheme.surfaceElevated
                        Image(systemName: "music.note")
                            .foregroundStyle(ISyTheme.textSecondary)
                    }
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.cleanName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(entry.available ? ISyTheme.textPrimary : ISyTheme.textSecondary)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    if let ch = entry.channel, !ch.isEmpty {
                        Text(ch)
                            .font(.caption2)
                            .foregroundStyle(ISyTheme.textSecondary)
                            .lineLimit(1)
                    }
                    Text(entry.formattedDuration)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(ISyTheme.textSecondary)

                    if entry.kind.label != "unknown" {
                        Text(entry.kind.displayBadge)
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(badgeColor(entry.kind.label).opacity(0.2), in: Capsule())
                            .foregroundStyle(badgeColor(entry.kind.label))
                    }

                    if already {
                        Text("En iPhone")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(ISyTheme.neonGreen.opacity(0.2), in: Capsule())
                            .foregroundStyle(ISyTheme.neonGreen)
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                store.downloadSingle(entry, library: library)
            } label: {
                Image(systemName: already ? "arrow.clockwise.circle" : "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(already ? ISyTheme.textSecondary : ISyTheme.neonGreen)
            }
            .disabled(!entry.available || store.isDownloading)
        }
        .padding(10)
        .background(
            selected ? ISyTheme.neonGreen.opacity(0.08) : ISyTheme.surface,
            in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(selected ? ISyTheme.neonGreen.opacity(0.45) : ISyTheme.border, lineWidth: 1)
        )
    }

    private func badgeColor(_ label: String) -> Color {
        switch label {
        case "music": return ISyTheme.neonGreen
        case "short": return .orange
        case "video": return ISyTheme.electricPurple
        default: return ISyTheme.textSecondary
        }
    }

    private var emptyTipsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cómo bajar directo a tu iPhone (sin PC)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(ISyTheme.textPrimary)
            Label("Busca cualquier canción o pega un link de YouTube / YouTube Music o playlist pública.", systemImage: "1.circle.fill")
                .font(.caption)
                .foregroundStyle(ISyTheme.textSecondary)
            Label("O conecta tu cuenta Google arriba para cargar tus «Me gusta» de YouTube Music (LM) y playlists privadas.", systemImage: "2.circle.fill")
                .font(.caption)
                .foregroundStyle(ISyTheme.textSecondary)
            Label("Pulsa descargar: cada pista se convierte a .m4a estándar con portada/tags y se guarda en Archivos → En mi iPhone → AppLoader → Music.", systemImage: "3.circle.fill")
                .font(.caption)
                .foregroundStyle(ISyTheme.textSecondary)
            Label("Abre ISyMusic y dale Importar desde esa carpeta — ¡listo!", systemImage: "4.circle.fill")
                .font(.caption)
                .foregroundStyle(ISyTheme.neonGreen)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ISyTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(ISyTheme.border, lineWidth: 1)
        )
    }

    private var manualOAuthSheet: some View {
        NavigationStack {
            Form {
                Section("Credenciales de Google Cloud OAuth") {
                    TextField("Client ID (…apps.googleusercontent.com)", text: $manualClientId)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Client Secret", text: $manualClientSecret)
                }
                Section {
                    Text("Asegúrate de tener http://127.0.0.1:42813 en los URIs de redireccionamiento autorizados.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("OAuth YouTube")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { showManualOAuthSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        store.saveManualOAuthConfig(clientId: manualClientId, clientSecret: manualClientSecret)
                        showManualOAuthSheet = false
                    }
                    .disabled(manualClientId.isEmpty || manualClientSecret.isEmpty)
                }
            }
        }
    }
}

// MARK: - SFSafariViewController + Share Sheet wrappers

private struct SafariSheetView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let vc = SFSafariViewController(url: url)
        vc.dismissButtonStyle = .cancel
        return vc
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

private struct ShareActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
