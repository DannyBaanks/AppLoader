import SwiftUI
import iLoaderIOSCore

struct MusicMetadataSheet: View {
    @ObservedObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var settings = MusicTagSettings()
    @State private var plan: MusicPlanResponse?
    @State private var coverSelection: [String: String] = [:]
    @State private var manifests: [MusicManifestSummary] = []

    @State private var isRunning = false
    @State private var progressValue: Double = 0
    @State private var progressStage: String = ""
    @State private var statusBanner: String?
    @State private var errorBanner: String?

    var body: some View {
        NavigationStack {
            List {
                Section("Opciones del motor Rust (iLoader Music)") {
                    Toggle("Consultar en red (iTunes / Deezer / MusicBrainz)", isOn: $settings.online)
                        .tint(ISyTheme.neonGreen)
                    Toggle("Escribir tags (lofty)", isOn: $settings.writeTags)
                        .tint(ISyTheme.neonGreen)
                    Toggle("Embeber portada", isOn: $settings.embedCover)
                        .tint(ISyTheme.electricPurple)
                    Toggle("Renombrar a Artista - Título", isOn: $settings.renameFiles)
                        .tint(ISyTheme.electricPurple)
                }
                .listRowBackground(ISyTheme.surface)

                Section("Acciones (\(library.tracks.count) pistas locales)") {
                    Button {
                        runPlan()
                    } label: {
                        Label(
                            plan == nil ? "Analizar biblioteca (vista previa)" : "Volver a analizar",
                            systemImage: "wand.and.stars"
                        )
                        .foregroundStyle(ISyTheme.neonGreen)
                    }
                    .disabled(isRunning || library.tracks.isEmpty)

                    if let plan, !plan.rows.isEmpty {
                        Button {
                            runApply(plan: plan)
                        } label: {
                            Label(
                                "Aplicar metadatos (\(plan.rows.filter { $0.needsWrite }.count) cambios)",
                                systemImage: "checkmark.seal.fill"
                            )
                            .foregroundStyle(ISyTheme.electricPurple)
                        }
                        .disabled(isRunning)
                    }

                    if isRunning {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: max(0.05, min(1.0, progressValue)))
                                .tint(ISyTheme.neonGreen)
                            Text(progressStage.isEmpty ? "Procesando…" : progressStage)
                                .font(.caption)
                                .foregroundStyle(ISyTheme.textSecondary)
                                .lineLimit(2)
                        }
                    }

                    if let statusBanner {
                        Text(statusBanner)
                            .font(.caption)
                            .foregroundStyle(ISyTheme.neonGreen)
                    }
                    if let errorBanner {
                        Text(errorBanner)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .listRowBackground(ISyTheme.surface)

                if let plan {
                    Section("Vista previa: \(plan.summary)") {
                        ForEach(plan.rows) { row in
                            MetadataPlanRowView(
                                row: row,
                                selectedCover: Binding(
                                    get: { coverSelection[row.path] ?? row.chosenCover ?? "" },
                                    set: { coverSelection[row.path] = $0 }
                                )
                            )
                            .listRowBackground(ISyTheme.surface)
                        }
                    }
                }

                if !manifests.isEmpty {
                    Section("Manifiestos de reversión") {
                        ForEach(manifests.prefix(8)) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.fileName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(ISyTheme.textPrimary)
                                        .lineLimit(1)
                                    Text("\(item.entryCount) archivo(s) • \(item.createdAt)")
                                        .font(.caption2)
                                        .foregroundStyle(ISyTheme.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button("Revertir") {
                                    runRevert(manifest: item)
                                }
                                .buttonStyle(.bordered)
                                .tint(.orange)
                                .font(.caption)
                                .disabled(isRunning)
                            }
                            .listRowBackground(ISyTheme.surface)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(ISyTheme.background)
            .navigationTitle("Metadatos (Rust)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
            .onAppear {
                refreshManifests()
            }
        }
    }

    private func refreshManifests() {
        let dir = library.musicRootURL.path
        Task.detached {
            let list = (try? RustBridge.musicListManifests(manifestDir: dir)) ?? []
            await MainActor.run {
                self.manifests = list
            }
        }
    }

    private func runPlan() {
        let requests = library.tracks.map { track in
            MusicPlanRequest(
                path: library.fileURL(for: track).path,
                title: track.title,
                channel: track.artist == "Artista desconocido" ? nil : track.artist,
                durationSecs: track.durationMs > 0 ? track.durationSeconds : nil
            )
        }
        guard !requests.isEmpty else { return }

        let currentSettings = settings
        let cacheDir = library.metadataCacheDirURL.path
        let customFolder = library.customFolderURL
        isRunning = true
        progressValue = 0.05
        progressStage = "Iniciando análisis de \(requests.count) pista(s)…"
        statusBanner = nil
        errorBanner = nil

        Task.detached {
            let scoped = customFolder?.startAccessingSecurityScopedResource() ?? false
            defer { if scoped { customFolder?.stopAccessingSecurityScopedResource() } }
            do {
                let response = try RustBridge.musicPlanTags(
                    requests: requests,
                    settings: currentSettings,
                    cacheDir: cacheDir
                ) { p, stage in
                    Task { @MainActor in
                        self.progressValue = Double(p)
                        self.progressStage = stage
                    }
                }
                await MainActor.run {
                    self.plan = response
                    var defaults: [String: String] = [:]
                    for row in response.rows {
                        if let chosen = row.chosenCover {
                            defaults[row.path] = chosen
                        }
                    }
                    self.coverSelection = defaults
                    self.statusBanner = response.summary
                    self.isRunning = false
                }
            } catch {
                await MainActor.run {
                    self.errorBanner = error.localizedDescription
                    self.isRunning = false
                }
            }
        }
    }

    private func runApply(plan: MusicPlanResponse) {
        let applyRows: [MusicApplyRow] = plan.rows.map { row in
            let chosen = coverSelection[row.path] ?? row.chosenCover
            let decision = MusicRowDecision(
                path: row.path,
                cover: chosen
            )
            return MusicApplyRow(row: row, decision: decision)
        }
        let currentSettings = settings
        let manifestDir = library.musicRootURL.path
        let customFolder = library.customFolderURL

        isRunning = true
        progressValue = 0.05
        progressStage = "Escribiendo tags y portadas…"
        statusBanner = nil
        errorBanner = nil

        Task.detached {
            let scoped = customFolder?.startAccessingSecurityScopedResource() ?? false
            defer { if scoped { customFolder?.stopAccessingSecurityScopedResource() } }
            do {
                let result = try RustBridge.musicApplyTags(
                    rows: applyRows,
                    settings: currentSettings,
                    manifestDir: manifestDir
                ) { p, stage in
                    Task { @MainActor in
                        self.progressValue = Double(p)
                        self.progressStage = stage
                    }
                }
                await MainActor.run {
                    self.isRunning = false
                    self.statusBanner = "Aplicado: \(result.tagged) etiquetado(s), \(result.renamed) renombrado(s), \(result.skipped) sin cambios, \(result.failed) error(es)."
                    if !result.errors.isEmpty {
                        self.errorBanner = result.errors.prefix(3).joined(separator: "\n")
                    }
                    self.library.reloadLibrary()
                    self.refreshManifests()
                }
            } catch {
                await MainActor.run {
                    self.errorBanner = error.localizedDescription
                    self.isRunning = false
                }
            }
        }
    }

    private func runRevert(manifest: MusicManifestSummary) {
        let customFolder = library.customFolderURL
        isRunning = true
        progressValue = 0.4
        progressStage = "Revirtiendo \(manifest.fileName)…"
        statusBanner = nil
        errorBanner = nil

        Task.detached {
            let scoped = customFolder?.startAccessingSecurityScopedResource() ?? false
            defer { if scoped { customFolder?.stopAccessingSecurityScopedResource() } }
            do {
                let res = try RustBridge.musicRevertTags(manifestPath: manifest.path)
                await MainActor.run {
                    self.isRunning = false
                    self.statusBanner = "Revertidos: \(res.reverted) archivo(s), fallidos: \(res.failed)."
                    if !res.errors.isEmpty {
                        self.errorBanner = res.errors.prefix(3).joined(separator: "\n")
                    }
                    self.library.reloadLibrary()
                }
            } catch {
                await MainActor.run {
                    self.isRunning = false
                    self.errorBanner = error.localizedDescription
                }
            }
        }
    }
}

private struct MetadataPlanRowView: View {
    let row: MusicPlanRow
    @Binding var selectedCover: String

    private var statusColor: Color {
        switch row.status {
        case "ready": return ISyTheme.neonGreen
        case "cover_choice": return ISyTheme.electricPurple
        case "review": return .orange
        case "unmatched": return .red
        default: return ISyTheme.textSecondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.proposedName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ISyTheme.textPrimary)
                        .lineLimit(2)
                    if row.proposedName != row.fileName {
                        Text("Antes: \(row.fileName)")
                            .font(.caption2)
                            .foregroundStyle(ISyTheme.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Text(row.status)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(statusColor.opacity(0.18))
                    .foregroundStyle(statusColor)
                    .clipShape(Capsule())
            }

            HStack(spacing: 8) {
                if let album = row.album, !album.isEmpty {
                    Text(album)
                        .font(.caption2)
                        .foregroundStyle(ISyTheme.textSecondary)
                        .lineLimit(1)
                }
                if let year = row.year {
                    Text("\(year)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(ISyTheme.textSecondary)
                }
                if !row.providers.isEmpty {
                    Text(row.providers.joined(separator: ", "))
                        .font(.caption2)
                        .foregroundStyle(ISyTheme.electricPurple)
                }
            }

            if !row.covers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(row.covers) { cover in
                            let isChosen = selectedCover == cover.key
                            Button {
                                selectedCover = cover.key
                            } label: {
                                VStack(spacing: 3) {
                                    #if canImport(UIKit)
                                    if let img = ArtworkCache.shared.image(fromDataURL: cover.preview) {
                                        Image(uiImage: img)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 48, height: 48)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                    } else {
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(ISyTheme.surfaceElevated)
                                            .frame(width: 48, height: 48)
                                            .overlay(Image(systemName: "photo").foregroundStyle(ISyTheme.textSecondary))
                                    }
                                    #endif
                                    Text(cover.provider)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(isChosen ? ISyTheme.neonGreen : ISyTheme.textSecondary)
                                }
                                .padding(3)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(isChosen ? ISyTheme.neonGreen : Color.clear, lineWidth: 2)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}
