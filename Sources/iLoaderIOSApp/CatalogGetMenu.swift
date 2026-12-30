import SwiftUI
import iLoaderIOSCore

/// Elegir dónde poner una app de un catálogo: dentro de AppLoader o en el iPhone.
struct CatalogGetMenu: View {
    @EnvironmentObject private var vm: AppViewModel
    let name: String
    let container: CatalogStatus
    let iPhone: CatalogStatus
    let onGet: (CatalogPlace) -> Void

    private var isNew: Bool { container == .notInstalled && iPhone == .notInstalled }
    private var offersContainer: Bool { vm.isContainerRuntimeCompiled && container != .current }

    var body: some View {
        if offersContainer || iPhone != .current {
            Menu {
                if offersContainer {
                    Button(container == .custom ? "Cambiar por la publicada en AppLoader" : "Abrir dentro de AppLoader") {
                        onGet(.container)
                    }
                }
                if iPhone != .current {
                    Button(iPhone == .custom ? "Cambiar por la publicada en tu iPhone" : "Instalar en este iPhone") {
                        onGet(.iPhone)
                    }
                }
            } label: {
                if isNew {
                    Text("Obtener")
                } else {
                    Image(systemName: "ellipsis")
                }
            }
            .accessibilityLabel(isNew ? "Obtener \(name)" : "Más opciones de \(name)")
        }
    }
}
