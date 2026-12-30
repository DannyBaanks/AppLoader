import SwiftUI
import UIKit
import iLoaderIOSCore

/// Lo que se ve al abrir AppLoader 2 por su propio icono, sin ninguna app al frente.
struct CompanionHomeView: View {
    @ObservedObject var model: CompanionModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.sorted, id: \.id) { grant in
                        Button { model.open(grant.id) } label: {
                            HStack(spacing: ALSpacing.md) {
                                if let icon = grant.icon.flatMap(UIImage.init(data:)) {
                                    IconImage(image: icon, size: 48)
                                } else {
                                    ALAppInitialsIcon(name: grant.name, size: 48)
                                }
                                VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                                    Text(grant.name).foregroundStyle(ALColor.textPrimary)
                                    if model.isOpen(grant.id) {
                                        Text("Abierta").font(.caption).foregroundStyle(ALColor.textSecondary)
                                    }
                                }
                            }
                            .padding(.vertical, ALSpacing.xs)
                        }
                    }
                } footer: {
                    Text(model.sorted.isEmpty
                         ? "Aquí se abren las apps que agregues a Inicio desde AppLoader."
                         : "Para firmarlas, actualizarlas o eliminarlas, usa AppLoader.")
                }
                if let error = model.error {
                    Text(error).font(.footnote).foregroundStyle(ALColor.danger)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Companion.name)
        }
    }
}
