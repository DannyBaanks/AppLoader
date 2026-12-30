import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

// MARK: - Ajustes (pantalla principal)
// Lo de todos los días arriba (cuenta, renovación, conexión). Diagnóstico, contenedor y túnel
// de ISyMusic viven en «Avanzado» para que la pantalla no parezca un banco de pruebas.

struct SettingsTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var showConsentSheet = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        AccountSettingsView()
                    } label: {
                        accountRow
                    }
                }

                Section {
                    Toggle(
                        "Renovar automáticamente",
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
                        "Renovar antes de que venza",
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
                        "Avisarme si algo vence o falla",
                        isOn: Binding(
                            get: { vm.renewalSettings.notificationsEnabled },
                            set: { vm.updateNotificationsEnabled($0) }
                        )
                    )
                } header: {
                    Text("Renovación")
                } footer: {
                    Text("Solo renueva las apps que autorices. iOS decide el momento exacto y AppLoader nunca revoca certificados por su cuenta.")
                }

                Section("Conexión") {
                    NavigationLink {
                        PairingSettingsView()
                    } label: {
                        LabeledContent("Emparejamiento", value: vm.pairingSummary == nil ? "Falta" : "Listo")
                    }

                    NavigationLink {
                        LocalVPNSettingsView()
                    } label: {
                        LabeledContent("VPN local", value: vm.deviceProbe == nil ? "Sin probar" : "Conectada")
                    }
                }

                Section {
                    NavigationLink {
                        BundledAppsSettingsView()
                    } label: {
                        LabeledContent("Apps incluidas", value: "\(vm.bundledApps.count)")
                    }

                    if vm.isContainerRuntimeCompiled {
                        NavigationLink {
                            CompanionSettingsView()
                        } label: {
                            LabeledContent(Companion.name, value: vm.companionStatus)
                        }
                    }

                    NavigationLink {
                        AdvancedSettingsView()
                    } label: {
                        Text("Avanzado")
                    }

                    NavigationLink {
                        AboutSettingsView()
                    } label: {
                        Text("Acerca de AppLoader")
                    }
                } footer: {
                    Text("Diagnóstico, apps dentro de AppLoader y el túnel de ISyMusic están en Avanzado.")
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
        }
    }

    private var accountRow: some View {
        HStack(spacing: ALSpacing.md) {
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(ALColor.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                if let login = vm.loginInfo {
                    Text(login.email)
                        .font(.headline)
                        .lineLimit(1)
                    Text(login.teamName.isEmpty ? "Apple ID" : login.teamName)
                        .font(.subheadline)
                        .foregroundStyle(ALColor.textSecondary)
                        .lineLimit(1)
                } else if let saved = vm.loginEmail {
                    Text(saved)
                        .font(.headline)
                        .lineLimit(1)
                    Text("Cuenta guardada; se conecta sola al renovar")
                        .font(.subheadline)
                        .foregroundStyle(ALColor.textSecondary)
                } else {
                    Text("Inicia sesión")
                        .font(.headline)
                    Text("Usa tu Apple ID para instalar y renovar apps")
                        .font(.subheadline)
                        .foregroundStyle(ALColor.textSecondary)
                }
            }
        }
        .padding(.vertical, ALSpacing.xs)
    }
}

// MARK: - Emparejamiento

struct PairingSettingsView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var showPairingPicker = false

    var body: some View {
        List {
            Section {
                Button {
                    showPairingPicker = true
                } label: {
                    Label(
                        vm.pairingSummary == nil ? "Agregar archivo de emparejamiento" : "Reemplazar archivo",
                        systemImage: "doc.badge.plus"
                    )
                }
            } footer: {
                Text("Es un archivo .mobiledevicepairing que generas una vez desde tu PC (por ejemplo con idevicepair o JitterbugPair).")
            }

            if let p = vm.pairingSummary {
                Section("Detalles") {
                    LabeledContent("UDID", value: p.udid)
                        .font(.caption)
                    LabeledContent("Host ID", value: p.hostId)
                        .font(.caption)
                    LabeledContent("Escrow Bag", value: p.hasEscrowBag ? "Presente" : "No")
                        .font(.caption)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Emparejamiento")
        .navigationBarTitleDisplayMode(.inline)
        .pairingFileImporter(isPresented: $showPairingPicker)
    }
}

extension View {
    /// Selector del archivo .mobiledevicepairing, compartido entre Ajustes y Primeros pasos.
    func pairingFileImporter(isPresented: Binding<Bool>) -> some View {
        modifier(PairingFileImporterModifier(isPresented: isPresented))
    }
}

private struct PairingFileImporterModifier: ViewModifier {
    @EnvironmentObject private var vm: AppViewModel
    @Binding var isPresented: Bool

    private var pairingContentTypes: [UTType] {
        var types: [UTType] = [.propertyList, .xml, .data]
        if let pairingType = UTType(filenameExtension: "mobiledevicepairing") {
            types.insert(pairingType, at: 0)
        }
        return types
    }

    func body(content: Content) -> some View {
        content.fileImporter(
            isPresented: $isPresented,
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

// MARK: - VPN local

struct LocalVPNSettingsView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        List {
            Section {
                Button {
                    vm.probeDevice()
                } label: {
                    Label("Probar conexión", systemImage: "antenna.radiowaves.left.and.right")
                }
                .disabled(vm.pairingSummary == nil || vm.isBusy)

                if let dev = vm.deviceProbe {
                    LabeledContent("Dispositivo", value: dev.name)
                    LabeledContent("Modelo", value: dev.productType)
                    LabeledContent("iOS", value: dev.iosVersion)
                }
            } footer: {
                Text(vm.pairingSummary == nil
                     ? "Primero agrega el archivo de emparejamiento."
                     : "Abre LocalDevVPN (o StosVPN), actívala y vuelve para probar.")
            }

            Section {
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
            } footer: {
                Text("Cámbiala solo si tu VPN usa otra dirección.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("VPN local")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Apps incluidas

struct BundledAppsSettingsView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        List {
            Section {
                Toggle(
                    "Reinstalarlas si faltan",
                    isOn: Binding(
                        get: { vm.settings.autoRestoreBundledApps },
                        set: { newValue in
                            vm.settings.autoRestoreBundledApps = newValue
                            vm.persistState()
                        }
                    )
                )
            } footer: {
                Text("Si falta alguna al abrir AppLoader y ya iniciaste sesión, se instala sola con renovación automática. La primera vez con un certificado nuevo puede pedir confianza en Ajustes del iPhone → General → VPN y gestión de dispositivos.")
            }

            Section("Incluidas en AppLoader") {
                ForEach(vm.bundledApps) { def in
                    VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                        Text(def.displayName)
                            .font(.subheadline.weight(.medium))
                        Text(def.note)
                            .font(.caption)
                            .foregroundStyle(ALColor.textSecondary)
                    }
                    .padding(.vertical, ALSpacing.xxs)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Apps incluidas")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Avanzado (diagnóstico, contenedor y túnel de ISyMusic)

struct AdvancedSettingsView: View {
    @EnvironmentObject private var vm: AppViewModel
    @ObservedObject private var companion = CompanionLoopbackServer.shared
    @State private var showISyMusicHostSpike = false

    var body: some View {
        List {
            Section {
                LabeledContent(
                    "Apps dentro de AppLoader",
                    value: vm.isContainerRuntimeCompiled ? "Disponible" : "No incluido en esta versión"
                )
                LabeledContent(
                    "Extensión LiveProcess",
                    value: vm.liveProcessBundleId ?? "No detectada"
                )
                .font(.caption)
                LabeledContent(
                    "Inyección de tweaks externos",
                    value: "Desactivada"
                )

                Button {
                    vm.authorizeJITLessProfileViaMisagent()
                } label: {
                    Label("Sincronizar perfil JIT-less (misagent)", systemImage: "person.badge.key")
                }
                .disabled(!vm.isContainerRuntimeCompiled || vm.pairingSummary == nil || vm.isBusy)

                Button {
                    vm.runJITLessDiagnostic()
                } label: {
                    Label("Probar modo JIT-less (LC-04)", systemImage: "checkmark.shield")
                }
                .disabled(!vm.isContainerRuntimeCompiled || vm.isBusy)

                if let diag = vm.jitlessDiagnostic {
                    VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                        Text(diag.passed ? "LC-04 PASS" : "LC-04 FAIL")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(diag.passed ? ALColor.textPrimary : ALColor.danger)
                        Text(diag.detail)
                            .font(.caption2)
                            .foregroundStyle(ALColor.textSecondary)
                            .textSelection(.enabled)
                    }
                }

                Button {
                    vm.runSecurityIsolationAudit()
                } label: {
                    Label("Auditar aislamiento de credenciales (LC-12)", systemImage: "lock.shield")
                }
                .disabled(!vm.isContainerRuntimeCompiled || vm.isBusy)

                if let audit = vm.securityAuditResult {
                    VStack(alignment: .leading, spacing: ALSpacing.xs) {
                        Text(audit.allSecurityBoundariesHold ? "LC-12 PASS (PID \(String(audit.childPid)))" : "LC-12 REVISAR")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(audit.allSecurityBoundariesHold ? ALColor.textPrimary : ALColor.attention)
                        LabeledContent("Extensión disponible", value: audit.extensionAvailable ? "Sí" : "No")
                            .font(.caption2)
                        LabeledContent("Admin FS bloqueado", value: audit.sandboxBlocked ? "Bloqueado ✓" : "EXPUESTO ✗")
                            .font(.caption2)
                        LabeledContent("Keychain Apple ID bloqueado", value: audit.keychainBlocked ? "Bloqueado ✓" : "EXPUESTO ✗")
                            .font(.caption2)
                        LabeledContent("JIT-less en LiveProcess", value: audit.jitlessInExtensionOK ? "PASS ✓" : "Omitido/Fallo")
                            .font(.caption2)
                        Text(audit.reportJSON)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(ALColor.textSecondary)
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Text("Apps dentro de AppLoader (LiveContainer)")
            } footer: {
                Text("Las apps de adentro corren en el proceso aislado LiveProcess.appex, con acceso solo a su propio paquete y su carpeta de datos. Nunca ven Documents/iLoaderIOS ni el Keychain de tu Apple ID. Es separación lógica, no una máquina virtual.")
            }

            Section {
                Toggle(
                    "Servidor local (127.0.0.1:\(CompanionTunnelConstants.defaultPort))",
                    isOn: Binding(
                        get: { companion.isRunning },
                        set: { enabled in
                            if enabled { companion.start() } else { companion.stop() }
                        }
                    )
                )

                LabeledContent("Estado", value: companion.lastStatusNote)
                    .font(.caption)

                if let code = companion.pairCode {
                    LabeledContent("Código de emparejamiento", value: code)
                        .font(.body.monospaced().weight(.semibold))
                }

                if let origin = companion.pairedOrigin {
                    LabeledContent("Origen emparejado", value: origin)
                        .font(.caption)
                }

                LabeledContent("Aceptadas / Rechazadas", value: "\(companion.acceptedCount) / \(companion.rejectedCount)")
                    .font(.caption)

                if let lastRej = companion.lastRejectCode {
                    LabeledContent("Último rechazo", value: lastRej)
                        .font(.caption)
                        .foregroundStyle(ALColor.attention)
                }

                Button {
                    companion.generatePairCode()
                } label: {
                    Label("Generar código temporal (5 min)", systemImage: "key.viewfinder")
                }

                Button {
                    showISyMusicHostSpike = true
                } label: {
                    Label("Abrir ISyMusic embebido (prueba)", systemImage: "music.note.house")
                }

                if companion.pairedOrigin != nil || companion.pairCode != nil {
                    Button(role: .destructive) {
                        companion.revokeSession()
                    } label: {
                        Label("Cerrar sesión del túnel", systemImage: "xmark.shield")
                    }
                }
            } header: {
                Text("Túnel con ISyMusic")
            } footer: {
                Text("Apagado por defecto. Solo escucha en 127.0.0.1 (nunca en tu red) y responde a un origen emparejado con código temporal. No expone credenciales ni tu biblioteca.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Avanzado")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            vm.refreshLiveProcessDetection()
        }
        .sheet(isPresented: $showISyMusicHostSpike) {
            ISyMusicHostSpikeView()
        }
    }
}

// MARK: - Acerca de

struct AboutSettingsView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        List {
            Section {
                LabeledContent("Motor Rust", value: "iloader_ios_core \(vm.coreVersion)")
                LabeledContent("Componentes", value: "isideload + idevice + LiveContainer + SwiftUI")
                LabeledContent("LiveContainer", value: "f7965ef8 (AGPL-3.0)")
                    .font(.caption)
            } footer: {
                Text("AppLoader es software libre bajo AGPL-3.0.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Acerca de")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Consentimiento de renovación automática

private struct AutoRenewalConsentSheet: View {
    let onAccept: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Solo renueva las apps que autorices una por una en Apps.", systemImage: "checkmark.shield")
                    Label("Revisa vencimientos al abrir AppLoader y en segundo plano cuando iOS lo permite; no hay horario exacto.", systemImage: "clock.arrow.circlepath")
                    Label("Si falta la VPN, el emparejamiento o la sesión, te avisa y no da la renovación por hecha.", systemImage: "bell.badge")
                    Label("Conserva tus datos y nunca revoca certificados por su cuenta.", systemImage: "lock.shield")
                }
                .font(.subheadline)
            }
            .navigationTitle("Renovación automática")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Activar", action: onAccept)
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
