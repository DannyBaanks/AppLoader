import SwiftUI
import iLoaderIOSCore

struct AccountTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var email: String = ""
    @State private var password: String = ""
    @State private var saveToKeychain: Bool = true
    @State private var certPendingRevoke: DeveloperCertificate?
    @State private var appIdPendingDelete: AppIdEntry?
    @State private var confirmResetAnisette = false

    var body: some View {
        NavigationStack {
            List {
                if let login = vm.loginInfo {
                    Section("Sesión activa") {
                        LabeledContent("Apple ID", value: login.email)
                        LabeledContent("Equipo", value: login.teamName)
                        LabeledContent("Team ID", value: login.teamId)
                        LabeledContent("Keychain", value: vm.hasKeychainCredentials ? "Guardado" : "Solo memoria")

                        Button {
                            vm.refreshDeveloperAssets()
                        } label: {
                            Label("Actualizar certificados y App IDs", systemImage: "arrow.clockwise")
                        }
                        .disabled(vm.isBusy)

                        Button(role: .destructive) {
                            vm.logout(clearKeychain: false)
                        } label: {
                            Label("Cerrar sesión", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }

                    Section("Certificados (\(vm.certificates.count))") {
                        if vm.certificates.isEmpty {
                            Text("Sin certificados cargados. Pulsa Actualizar.")
                                .foregroundColor(.secondary)
                                .font(.footnote)
                        } else {
                            ForEach(vm.certificates) { cert in
                                HStack {
                                    VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                                        Text(cert.name.isEmpty ? "iOS Development" : cert.name)
                                            .font(.subheadline.weight(.semibold))
                                        Text("\(cert.machineName) · \(cert.serialNumber)")
                                            .font(.caption)
                                            .foregroundStyle(ALColor.textSecondary)
                                    }
                                    Spacer()
                                    Button("Revocar", role: .destructive) {
                                        certPendingRevoke = cert
                                    }
                                    .buttonStyle(.bordered)
                                    .frame(minHeight: ALSpacing.touchMin)
                                }
                            }
                        }
                    }

                    Section("App IDs") {
                        if let payload = vm.appIdsPayload {
                            LabeledContent(
                                "Cupo semanal disponible",
                                value: "\(payload.availableQuantity) / \(payload.maxQuantity)"
                            )
                            ForEach(payload.appIds) { item in
                                HStack {
                                    VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                                        Text(item.name)
                                            .font(.subheadline.weight(.semibold))
                                        Text(item.identifier)
                                            .font(.caption)
                                            .foregroundStyle(ALColor.textSecondary)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        appIdPendingDelete = item
                                    } label: {
                                        Image(systemName: "trash")
                                            .frame(minWidth: ALSpacing.touchMin, minHeight: ALSpacing.touchMin)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Eliminar App ID \(item.name)")
                                }
                            }
                        } else {
                            Text("Pulsa Actualizar para ver tus App IDs.")
                                .foregroundColor(.secondary)
                                .font(.footnote)
                        }
                    }
                } else {
                    Section {
                        TextField("correo@icloud.com", text: $email)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Contraseña", text: $password)

                        Toggle("Guardar en Keychain (para renovación)", isOn: $saveToKeychain)

                        Toggle("Revocar certificado viejo al iniciar sesión", isOn: $vm.settings.autoRevokeMaxCerts)
                            .onChange(of: vm.settings.autoRevokeMaxCerts) { _ in
                                vm.persistState()
                            }

                        Button {
                            vm.login(email: email, password: password, saveToKeychain: saveToKeychain)
                        } label: {
                            Label("Iniciar sesión", systemImage: "key.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(vm.isBusy)
                    } header: {
                        Text("Iniciar sesión con Apple ID")
                    } footer: {
                        Text("Las credenciales guardadas se almacenan cifradas en el Keychain de iOS y nunca se registran en logs. Las renovaciones automáticas nunca revocan certificados por su cuenta.")
                    }

                    Section("Servidor Anisette v3") {
                        TextField("https://mac-ani.jkcoxson.com", text: $vm.settings.anisetteUrl)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: vm.settings.anisetteUrl) { _ in
                                vm.persistState()
                            }

                        ForEach(AnisettePreset.defaults) { preset in
                            Button {
                                vm.settings.anisetteUrl = preset.url
                                vm.persistState()
                            } label: {
                                HStack {
                                    Text(preset.name)
                                    Spacer()
                                    if vm.settings.anisetteUrl == preset.url {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(.accentColor)
                                    }
                                }
                            }
                        }
                    }
                }

                Section("Mantenimiento") {
                    Button(role: .destructive) {
                        confirmResetAnisette = true
                    } label: {
                        Label("Reiniciar datos de Anisette", systemImage: "arrow.counterclockwise")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Cuenta Apple")
            .confirmationDialog(
                "¿Revocar certificado?",
                isPresented: Binding(
                    get: { certPendingRevoke != nil },
                    set: { if !$0 { certPendingRevoke = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let cert = certPendingRevoke {
                    Button("Revocar certificado", role: .destructive) {
                        vm.revokeCertificate(cert)
                        certPendingRevoke = nil
                    }
                }
                Button("Cancelar", role: .cancel) { certPendingRevoke = nil }
            } message: {
                Text("Las apps firmadas con este certificado dejarán de abrir hasta volver a firmarlas.")
            }
            .confirmationDialog(
                "¿Eliminar App ID?",
                isPresented: Binding(
                    get: { appIdPendingDelete != nil },
                    set: { if !$0 { appIdPendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let item = appIdPendingDelete {
                    Button("Eliminar \(item.name)", role: .destructive) {
                        vm.deleteAppId(item)
                        appIdPendingDelete = nil
                    }
                }
                Button("Cancelar", role: .cancel) { appIdPendingDelete = nil }
            } message: {
                Text("Esta acción libera el registro en tu cuenta Apple Developer.")
            }
            .confirmationDialog(
                "¿Reiniciar datos de Anisette?",
                isPresented: $confirmResetAnisette,
                titleVisibility: .visible
            ) {
                Button("Reiniciar Anisette", role: .destructive) {
                    vm.resetAnisette()
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Tendrás que volver a autenticar tu sesión Apple ID si el servidor lo solicita.")
            }
            .onAppear {
                if email.isEmpty {
                    email = vm.settings.savedEmail
                }
            }
        }
    }
}
