import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

struct SettingsTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    @ObservedObject private var companion = CompanionLoopbackServer.shared
    @State private var showPairingPicker = false
    @State private var showConsentSheet = false
    @State private var showISyMusicHostSpike = false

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
                    LabeledContent(
                        "Runtime compilado",
                        value: vm.isContainerRuntimeCompiled ? "LiveContainer (JIT-less)" : "Variante nativa pura"
                    )
                    LabeledContent(
                        "Extensión LiveProcess",
                        value: vm.liveProcessBundleId ?? "No detectada"
                    )
                    .font(.caption)
                    LabeledContent(
                        "Inyección de tweaks externos",
                        value: "Desactivada por defecto"
                    )

                    Button {
                        vm.authorizeJITLessProfileViaMisagent()
                    } label: {
                        Label("Sincronizar perfil JIT-less (misagent)", systemImage: "person.badge.key.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!vm.isContainerRuntimeCompiled || vm.pairingSummary == nil || vm.isBusy)

                    Button {
                        vm.runJITLessDiagnostic()
                    } label: {
                        Label("Probar modo JIT-less (LC-04)", systemImage: "checkmark.shield.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .disabled(!vm.isContainerRuntimeCompiled || vm.isBusy)

                    if let diag = vm.jitlessDiagnostic {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(diag.passed ? "LC-04 PASS" : "LC-04 FAIL")
                                .font(.caption.weight(.bold))
                                .foregroundColor(diag.passed ? .green : .red)
                            Text(diag.detail)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .textSelection(.enabled)
                        }
                    }

                    Button {
                        vm.runSecurityIsolationAudit()
                    } label: {
                        Label("Auditar aislamiento de credenciales (LC-12)", systemImage: "lock.shield.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!vm.isContainerRuntimeCompiled || vm.isBusy)

                    if let audit = vm.securityAuditResult {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(audit.allSecurityBoundariesHold ? "LC-12 PASS (PID \(audit.childPid))" : "LC-12 REVISAR")
                                .font(.caption.weight(.bold))
                                .foregroundColor(audit.allSecurityBoundariesHold ? .green : .orange)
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
                                .foregroundColor(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                } header: {
                    Text("Runtime Contenedor (LiveContainer)")
                } footer: {
                    Text("Las apps contenidas se ejecutan en el proceso aislado LiveProcess.appex usando Security-Scoped Bookmarks limitados exclusivamente a su bundle y su carpeta de datos. AppLoader nunca expone Documents/iLoaderIOS ni el Keychain de Apple ID a invitados. LiveContainer ofrece separación lógica entre invitados (no es una máquina virtual).")
                }

                Section {
                    Toggle(
                        "Restaurar apps incluidas automáticamente",
                        isOn: Binding(
                            get: { vm.settings.autoRestoreBundledApps },
                            set: { newValue in
                                vm.settings.autoRestoreBundledApps = newValue
                                vm.persistState()
                            }
                        )
                    )
                    ForEach(vm.bundledApps) { def in
                        VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                            Text(def.displayName)
                                .font(.subheadline.weight(.medium))
                            Text(def.note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, ALSpacing.xxs)
                    }
                } header: {
                    Text("Apps incluidas en el IPA")
                } footer: {
                    Text("Estas apps viajan dentro del IPA de AppLoader. Si falta alguna en la biblioteca al abrir la app (y hay emparejamiento con sesión Apple ID), AppLoader la reinstala y firma on-device en segundos, y la deja con renovación automática activa. La primera instalación con un certificado nuevo puede pedir confianza en Ajustes → General → VPN y gestión de dispositivos.")
                }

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
                    Text("Renovación automática (modo nativo)")
                } footer: {
                    Text("Desactivada por defecto. iOS controla BGTaskScheduler de forma oportunista y no garantiza intervalos exactos. Las renovaciones nunca revocan certificados automáticamente.")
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

                Section("Conexión local (LocalDevVPN / StosVPN)") {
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

                Section {
                    Toggle(
                        "Activar servidor loopback (127.0.0.1:\(CompanionTunnelConstants.defaultPort))",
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
                        Label("Generar código efímero (5 min)", systemImage: "key.viewfinder")
                            .frame(maxWidth: .infinity, minHeight: ALSpacing.touchMin)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        showISyMusicHostSpike = true
                    } label: {
                        Label("Abrir ISyMusic embebido (Plan B · WKWebView)", systemImage: "music.note.house")
                            .frame(maxWidth: .infinity, minHeight: ALSpacing.touchMin)
                    }
                    .buttonStyle(.borderedProminent)

                    if companion.pairedOrigin != nil || companion.pairCode != nil {
                        Button(role: .destructive) {
                            companion.revokeSession()
                        } label: {
                            Label("Revocar sesión Companion", systemImage: "xmark.shield")
                                .frame(maxWidth: .infinity, minHeight: ALSpacing.touchMin)
                        }
                    }
                } header: {
                    Text("Túnel Companion M0b (ISyMusic)")
                } footer: {
                    Text("Apagado por defecto. Escucha únicamente en 127.0.0.1 (nunca en LAN) y responde solo a pings sintéticos con origen emparejado y token efímero. No expone credenciales ni biblioteca.")
                }

                Section("Acerca de y licencias") {
                    LabeledContent("Motor Rust", value: "iloader_ios_core \(vm.coreVersion)")
                    LabeledContent("Stack", value: "isideload + idevice + LiveContainer + SwiftUI")
                    LabeledContent("Upstream LiveContainer", value: "f7965ef8 (AGPL-3.0)")
                        .font(.caption)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Ajustes")
            .onAppear {
                vm.refreshLiveProcessDetection()
            }
            .sheet(isPresented: $showISyMusicHostSpike) {
                ISyMusicHostSpikeView()
            }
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
                    Label("Solo renovará las apps nativas que autorices individualmente en Apps (incluyendo AppLoader si así lo decides).", systemImage: "checkmark.shield")
                    Label("Comprueba vencimientos reales al abrir AppLoader y solicita ventanas oportunistas en segundo plano (BGTaskScheduler).", systemImage: "clock.arrow.circlepath")
                    Label("iOS decide cuándo ejecutar tareas en segundo plano: no se garantiza ejecución periódica exacta.", systemImage: "exclamationmark.triangle")
                    Label("Si falta LocalDevVPN, pairing o sesión, te enviará una notificación local y nunca marcará la renovación como completada.", systemImage: "bell.badge")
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
