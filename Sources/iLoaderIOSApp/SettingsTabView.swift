import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

struct SettingsTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var showPairingPicker = false
    @State private var showConsentSheet = false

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
                Section {
                    Toggle(
                        "Activar renovación automática",
                        isOn: Binding(
                            get: { vm.renewalSettings.enabled },
                            set: { newValue in
                                if newValue {
                                    showConsentSheet = true
                                } else {
                                    vm.disableAutoRenewal()
                                }
                            }
                        )
                    )

                    Picker(
                        "Umbral antes del vencimiento",
                        selection: Binding(
                            get: { vm.renewalSettings.thresholdHours },
                            set: { vm.updateThreshold($0) }
                        )
                    ) {
                        ForEach(RenewalThresholdHours.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }

                    Toggle(
                        "Notificaciones de vencimiento y fallos",
                        isOn: Binding(
                            get: { vm.renewalSettings.notificationsEnabled },
                            set: { vm.updateNotificationsEnabled($0) }
                        )
                    )

                    LabeledContent(
                        "Credenciales en Keychain",
                        value: vm.hasKeychainCredentials ? "Guardadas" : "No guardadas"
                    )

                    if vm.hasKeychainCredentials {
                        Button(role: .destructive) {
                            vm.clearKeychainCredentials()
                        } label: {
                            Label("Eliminar credenciales del Keychain", systemImage: "key.slash")
                        }
                    }
                } header: {
                    Text("Renovación automática")
                } footer: {
                    Text("Desactivada por defecto. iOS controla la ejecución en segundo plano (BGTaskScheduler) de forma oportunista y no garantiza intervalos exactos. Las renovaciones nunca revocan certificados automáticamente.")
                }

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

                Section("Acerca de") {
                    LabeledContent("Motor Rust", value: "iloader_ios_core \(vm.coreVersion)")
                    LabeledContent("Stack", value: "isideload + idevice + SwiftUI")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Ajustes")
            .sheet(isPresented: $showConsentSheet) {
                AutoRenewalConsentSheet(
                    onAccept: {
                        vm.grantAutoRenewalConsent()
                        showConsentSheet = false
                    },
                    onCancel: {
                        showConsentSheet = false
                    }
                )
            }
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

private struct AutoRenewalConsentSheet: View {
    let onAccept: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("Cómo funciona la renovación automática") {
                    Label("Solo renovará las apps que autorices individualmente en la pestaña Apps (incluyendo iLoader si así lo decides).", systemImage: "checkmark.shield")
                    Label("Comprueba vencimientos reales al abrir iLoader y solicita ventanas oportunistas en segundo plano (BGTaskScheduler).", systemImage: "clock.arrow.circlepath")
                    Label("iOS decide cuándo ejecutar tareas en segundo plano: no se garantiza ejecución periódica exacta.", systemImage: "exclamationmark.triangle")
                    Label("Si falta StosVPN, pairing o sesión, te enviará una notificación local y nunca marcará la renovación como completada.", systemImage: "bell.badge")
                    Label("Conserva tus datos, contenedores y configuración; nunca revoca certificados automáticamente.", systemImage: "lock.shield")
                }
                .font(.subheadline)
            }
            .navigationTitle("Consentimiento explícito")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Autorizar y activar", action: onAccept)
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
