import SwiftUI
import iLoaderIOSCore

/// «Más bibliotecas»: qué catálogos de otros autores puede consultar AppLoader.
struct LibrariesView: View {
    @ObservedObject var libraries: LibraryCatalog

    @State private var pending: LibrarySource?
    @State private var isAdding = false
    @State private var link = ""
    @State private var linkFailed = false

    var body: some View {
        List {
            if !libraries.active.isEmpty {
                Section("Activas") {
                    ForEach(libraries.active) { source in
                        NavigationLink {
                            LibraryView(libraries: libraries, source: source)
                        } label: {
                            label(source)
                        }
                        .swipeActions {
                            Button("Desactivar") { libraries.disable(source) }
                                .tint(ALColor.danger)
                        }
                    }
                }
            }

            Section {
                ForEach(libraries.available) { source in
                    HStack(spacing: ALSpacing.md) {
                        label(source)
                        Spacer(minLength: ALSpacing.sm)
                        Button("Activar") { pending = source }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .font(.subheadline.weight(.semibold))
                            .accessibilityLabel("Activar \(source.name)")
                    }
                    .swipeActions {
                        if libraries.isCustom(source) {
                            Button("Quitar") { libraries.remove(source) }
                                .tint(ALColor.danger)
                        }
                    }
                }
                Button {
                    link = ""
                    isAdding = true
                } label: {
                    Label("Agregar por enlace", systemImage: "link")
                }
            } header: {
                Text("Disponibles")
            } footer: {
                Text("Son de otros autores: ISyCo no las hace ni las revisa. Mientras estén apagadas, AppLoader no las consulta.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Más bibliotecas")
        .navigationBarTitleDisplayMode(.inline)
        .alert("¿Activar \(pending?.name ?? "")?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { source in
            Button("Activar") { libraries.enable(source) }
            Button("Cancelar", role: .cancel) {}
        } message: { source in
            Text("No es nuestra ni la revisamos. AppLoader consultará \(source.host) y los sitios donde guarda sus iconos. No se instala nada por sí solo.")
        }
        .alert("Agregar por enlace", isPresented: $isAdding) {
            TextField("https://…", text: $link)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Agregar y activar") { linkFailed = libraries.add(link: link) == nil }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Una biblioteca de AltStore o SideStore. No la revisamos: agrégala solo si confías en su autor. AppLoader consultará ese sitio y el de sus iconos.")
        }
        .alert("Ese enlace no sirve", isPresented: $linkFailed) {
            Button("Entendido", role: .cancel) {}
        } message: {
            Text("Debe ser una dirección completa que empiece con https.")
        }
    }

    private func label(_ source: LibrarySource) -> some View {
        VStack(alignment: .leading, spacing: ALSpacing.xxs) {
            Text(source.name)
            Text("\(source.summary) · \(source.host)")
                .font(.caption)
                .foregroundStyle(ALColor.textSecondary)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }
}
