import SwiftUI
import iLoaderIOSCore

/// Crear o actualizar AppLoader 2.
struct CompanionSettingsView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var isConfirming = false

    var body: some View {
        List {
            Section {
                LabeledContent("Estado", value: vm.companionStatus)
                if !vm.isCompanionInstalled || vm.companionNeedsUpdate {
                    Button(vm.isCompanionInstalled ? "Actualizar \(Companion.name)" : "Crear \(Companion.name)") {
                        if vm.isCompanionInstalled { vm.installCompanion() } else { isConfirming = true }
                    }
                    .disabled(vm.isBusy)
                }
            } footer: {
                Text("Es una copia de AppLoader que solo muestra las apps que abres desde su icono de Inicio. Así tienen su propia tarjeta en el selector y AppLoader queda libre.")
            }
            Section("Antes de crearla") {
                Text("Ocupa uno de los 3 lugares de una cuenta Apple gratuita y se renueva como las demás.")
                Text("Las apps con icono comparten esa tarjeta: se ve una a la vez y las otras siguen abiertas detrás.")
                Text("Los iconos que ya tienes funcionan, pero pasan un momento por AppLoader. Agrégalos otra vez para que abran directo.")
            }
            .font(.subheadline)
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Companion.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("¿Crear \(Companion.name)?", isPresented: $isConfirming, titleVisibility: .visible) {
            Button("Crear") { vm.installCompanion() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se firma con tu cuenta y ocupa uno de tus 3 lugares para apps.")
        }
    }
}
