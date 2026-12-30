import SwiftUI
import iLoaderIOSCore

/// Las apps que ofrece una biblioteca activa.
struct LibraryView: View {
    @ObservedObject var libraries: LibraryCatalog
    let source: LibrarySource

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var listing: SourceListing? { libraries.listings[source.id] }
    private var error: String? { libraries.errors[source.id] }

    var body: some View {
        content
            .navigationTitle(source.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button("Desactivar biblioteca") {
                            dismiss()
                            libraries.disable(source)
                        }
                        if libraries.isCustom(source) {
                            Button("Quitar de la lista", role: .destructive) {
                                dismiss()
                                libraries.remove(source)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Opciones de la biblioteca")
                }
            }
            .task { await libraries.loadIfStale(source) }
    }

    @ViewBuilder
    private var content: some View {
        if let listing {
            if listing.apps.count > 8 {
                list(listing).searchable(text: $search, prompt: "Buscar app")
            } else {
                list(listing)
            }
        } else if let error {
            VStack(spacing: ALSpacing.md) {
                Text(error)
                    .foregroundStyle(ALColor.textSecondary)
                    .multilineTextAlignment(.center)
                Button("Reintentar") { Task { await libraries.load(source) } }
                    .buttonStyle(.bordered)
            }
            .padding(ALSpacing.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ALColor.canvas)
        } else {
            ProgressView("Consultando \(source.host)…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ALColor.canvas)
        }
    }

    private func list(_ listing: SourceListing) -> some View {
        let apps = search.isEmpty ? listing.apps : listing.apps.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.developer.localizedCaseInsensitiveContains(search)
        }
        return List {
            if let error {
                Section { Text(error).font(.footnote).foregroundStyle(ALColor.danger) }
            }
            Section {
                ForEach(apps) { LibraryAppRow(app: $0, source: source) }
                if apps.isEmpty {
                    Text(search.isEmpty ? "No ofrece apps para este iPhone." : "Sin resultados.")
                        .foregroundStyle(ALColor.textSecondary)
                }
            } footer: {
                Text(note(listing))
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await libraries.load(source) }
    }

    private func note(_ listing: SourceListing) -> String {
        var lines = ["Las publica \(source.host), no ISyCo. Cada app se firma con tu cuenta de Apple."]
        if listing.omitted > 0 {
            lines.append(listing.omitted == 1
                ? "1 app no se muestra: es de pago, no sirve en este iPhone o le faltan datos."
                : "\(listing.omitted) apps no se muestran: son de pago, no sirven en este iPhone o les faltan datos.")
        }
        return lines.joined(separator: "\n")
    }
}
