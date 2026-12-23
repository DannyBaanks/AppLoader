import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

struct MusicSettingsView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var audio: AudioEngine
    let openMetadata: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showFileImporter = false
    @State private var showFolderImporter = false

    var body: some View {
        NavigationStack {
            List {
                Section("Biblioteca offline") {
                    HStack {
                        Text("Canciones locales")
                        Spacer()
                        Text("\(library.tracks.count)")
                            .foregroundStyle(ISyTheme.neonGreen)
                    }
                    HStack {
                        Text("Espacio usado")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: library.totalLibraryBytes, countStyle: .file))
                            .foregroundStyle(ISyTheme.textSecondary)
                    }
                    HStack {
                        Text("Espacio libre en iPhone")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: library.availableDeviceBytes, countStyle: .file))
                            .foregroundStyle(ISyTheme.textSecondary)
                    }
                    Button(action: { library.reloadLibrary() }) {
                        Label("Reescanear Documents/Music y Música", systemImage: "arrow.clockwise")
                            .foregroundStyle(ISyTheme.neonGreen)
                    }
                    Button(action: {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            openMetadata()
                        }
                    }) {
                        Label("Preparar metadatos y portadas (Rust)", systemImage: "wand.and.stars")
                            .foregroundStyle(ISyTheme.electricPurple)
                    }
                }
                .listRowBackground(ISyTheme.surface)

                Section("Archivos de iOS y sync AFC") {
                    Button(action: { showFileImporter = true }) {
                        Label("Importar archivos de audio", systemImage: "doc.badge.plus")
                    }
                    Button(action: { showFolderImporter = true }) {
                        Label("Importar carpeta Música desde Archivos", systemImage: "folder.badge.plus")
                    }
                    if let summary = library.lastImportSummary {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(ISyTheme.neonGreen)
                    }
                    Text("Compatible con Documents/Music y Documents/Música (destino por defecto de iLoader Music Desktop por AFC) y con la app Archivos de iOS.")
                        .font(.caption)
                        .foregroundStyle(ISyTheme.textSecondary)
                }
                .listRowBackground(ISyTheme.surface)

                Section("Reproducción continua (Gapless / Crossfade)") {
                    Toggle("Crossfade opcional", isOn: Binding(
                        get: { library.state.crossfadeEnabled },
                        set: { val in
                            library.state.crossfadeEnabled = val
                            library.savePersistedState()
                        }
                    ))
                    .tint(ISyTheme.electricPurple)

                    if library.state.crossfadeEnabled {
                        HStack {
                            Text("Duración crossfade")
                            Spacer()
                            Text("\(Int(library.state.crossfadeSeconds)) s")
                                .foregroundStyle(ISyTheme.neonGreen)
                        }
                        Slider(
                            value: Binding(
                                get: { library.state.crossfadeSeconds },
                                set: { val in
                                    library.state.crossfadeSeconds = val
                                    library.savePersistedState()
                                }
                            ),
                            in: 1...10,
                            step: 1
                        )
                        .tint(ISyTheme.electricPurple)
                    } else {
                        Text("Modo Gapless activo: precarga el siguiente archivo y encadena sin alterar el audio original.")
                            .font(.caption)
                            .foregroundStyle(ISyTheme.textSecondary)
                    }
                }
                .listRowBackground(ISyTheme.surface)

                Section("Identidad visual") {
                    Toggle("Mostrar mascota Malbolgato", isOn: Binding(
                        get: { library.state.showMalbolgato },
                        set: { val in
                            library.state.showMalbolgato = val
                            library.savePersistedState()
                        }
                    ))
                    .tint(ISyTheme.neonGreen)
                }
                .listRowBackground(ISyTheme.surface)

                if !audio.transitionMeasurements.isEmpty {
                    Section("Medición de transiciones (M16)") {
                        ForEach(audio.transitionMeasurements.prefix(10)) { m in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(m.fromTitle) → \(m.toTitle)")
                                    .font(.caption.weight(.semibold))
                                Text(String(format: "Gap medido: %.2f ms (%@)", m.measuredGapMs, m.mode))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(ISyTheme.neonGreen)
                            }
                        }
                    }
                    .listRowBackground(ISyTheme.surface)
                }

                Section("Acerca de") {
                    Text("iLoader Music integrado en AppLoader — Reproductor nativo 100% offline + motor Rust de metadatos/etiquetado (iTunes, Deezer, MusicBrainz, lofty).")
                        .font(.caption)
                        .foregroundStyle(ISyTheme.textSecondary)
                }
                .listRowBackground(ISyTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(ISyTheme.background)
            .navigationTitle("Ajustes de Música")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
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
            // Un solo `.fileImporter` por vista: el de carpetas va aparte para no anular al de archivos.
            .background {
                Color.clear
                    .fileImporter(
                        isPresented: $showFolderImporter,
                        allowedContentTypes: [.folder],
                        allowsMultipleSelection: false
                    ) { result in
                        if case .success(let urls) = result {
                            library.importFromFiles(urls: urls)
                        }
                    }
            }
        }
    }
}
