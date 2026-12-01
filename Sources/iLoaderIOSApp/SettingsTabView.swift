import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

struct SettingsTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var showPairingPicker = false

    private var pairingContentTypes: [UTType] {
        var types: [UTType] = [.propertyList, .xml, .data]
        if let pairingType = UTType(filenameExtension: "mobiledevicepairing") {
            types.insert(pairingType, at: 0)
        }
        return types
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Archivo de emparejamiento (.mobiledevicepairing)") {
                    Button {
                        showPairingPicker = true
                    } label: {
                        Label(
                            vm.pairingSummary == nil ? "Importar archivo pairing" : "Reemplazar archivo pairing",
                            systemImage: "doc.badge.gearshape"
                        )
                    }

                    if let p = vm.pairingSummary {
                        LabeledContent("UDID", value: p.udid)
                            .font(.caption)
                        LabeledContent("Host ID", value: p.hostId)
                            .font(.caption)
                        LabeledContent("Escrow Bag", value: p.hasEscrowBag ? "Presente" : "No")
                            .font(.caption)
                    }
                }

                Section("Conexión local (StosVPN / WireGuard)") {
                    HStack {
                        Text("IP del iPhone")
                        Spacer()
                        TextField("10.7.0.1", text: $vm.settings.hostIp)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                            .onChange(of: vm.settings.hostIp) { _ in
                                vm.persistState()
                            }
                    }

                    Button {
                        vm.probeDevice()
                    } label: {
                        Label("Probar conexión con lockdownd", systemImage: "antenna.radiowaves.left.and.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.pairingSummary == nil || vm.isBusy)

                    if let dev = vm.deviceProbe {
                        LabeledContent("Dispositivo", value: dev.name)
                        LabeledContent("Modelo", value: dev.productType)
                        LabeledContent("iOS", value: dev.iosVersion)
                    }
                }

                Section("Guía rápida sin PC (estilo SideStore)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Genera tu archivo .mobiledevicepairing una sola vez en tu PC (con idevice_pair o iLoader desktop).")
                        Text("2. Impórtalo arriba en esta pantalla.")
                        Text("3. Activa StosVPN o tu perfil WireGuard loopback (10.7.0.1).")
                        Text("4. Inicia sesión con tu Apple ID en Cuenta y firma/refresca tus IPAs desde el iPhone.")
                    }
                    .font(.footnote)
                    .foregroundColor(.secondary)
                }

                Section("Acerca de") {
                    LabeledContent("Motor Rust", value: "iloader_ios_core \(vm.coreVersion)")
                    LabeledContent("Stack", value: "isideload + idevice + SwiftUI")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Ajustes")
            .fileImporter(
                isPresented: $showPairingPicker,
                allowedContentTypes: pairingContentTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let first = urls.first {
                        vm.importPairingFile(from: first)
                    }
                case .failure(let err):
                    vm.errorMessage = err.localizedDescription
                }
            }
        }
    }
}
