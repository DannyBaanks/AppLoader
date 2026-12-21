import SwiftUI
import iLoaderIOSCore

/// Cuenta Apple, ahora dentro de Ajustes. Al iniciar sesión solo se piden correo y contraseña;
/// guardar en Keychain, revocar certificados viejos y el servidor de verificación quedan en
/// «Opciones avanzadas».
struct AccountSettingsView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var email: String = ""
    @State private var password: String = ""
    @State private var saveToKeychain: Bool = true
    @State private var showAdvanced = false
    @State private var confirmResetAnisette = false

    var body: some View {
        List {
            if let login = vm.loginInfo {
                Section {
                    LabeledContent("Apple ID", value: login.email)
                    LabeledContent("Equipo", value: login.teamName)
                } footer: {
                    Text(vm.hasKeychainCredentials
                         ? "Tu contraseña está guardada en el Keychain del iPhone para poder renovar sin preguntarte."
                         : "Tu contraseña no está guardada; para renovar te la volverá a pedir.")
                }

                Section {
                    NavigationLink {
                        DeveloperAssetsView()
                    } label: {
                        LabeledContent("Certificados y App IDs", value: "\(vm.certificates.count)")
                    }

                    if vm.hasKeychainCredentials {
                        Button(role: .destructive) {
                            vm.clearKeychainCredentials()
                        } label: {
                            Text("Olvidar contraseña guardada")
                        }
                    }

                    Button(role: .destructive) {
                        vm.logout(clearKeychain: false)
                    } label: {
                        Text("Cerrar sesión")
                    }
                }
            } else {
                Section {
                    TextField("correo@icloud.com", text: $email)
                        .keyboardType(.emailAddress)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Contraseña", text: $password)
                        .textContentType(.password)
                } header: {
                    Text("Apple ID")
                } footer: {
                    Text("Tu contraseña se guarda cifrada en el Keychain del iPhone y nunca aparece en registros.")
                }

                Section {
                    Button {
                        vm.login(email: email, password: password, saveToKeychain: saveToKeychain)
                    } label: {
                        ALWideButtonLabel(title: "Iniciar sesión")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.isBusy || email.isEmpty || password.isEmpty)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }

                Section {
                    DisclosureGroup("Opciones avanzadas", isExpanded: $showAdvanced) {
                        Toggle("Guardar contraseña para renovar", isOn: $saveToKeychain)

                        Toggle("Revocar el certificado más viejo si ya no hay lugar", isOn: $vm.settings.autoRevokeMaxCerts)
                            .onChange(of: vm.settings.autoRevokeMaxCerts) { _ in
                                vm.persistState()
                            }

                        VStack(alignment: .leading, spacing: ALSpacing.xs) {
                            Text("Servidor de verificación (Anisette)")
                                .font(.subheadline)
                            TextField("https://mac-ani.jkcoxson.com", text: $vm.settings.anisetteUrl)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.callout)
                                .foregroundStyle(ALColor.textSecondary)
                                .onChange(of: vm.settings.anisetteUrl) { _ in
                                    vm.persistState()
                                }
                        }

                        ForEach(AnisettePreset.defaults) { preset in
                            Button {
                                vm.settings.anisetteUrl = preset.url
                                vm.persistState()
                            } label: {
                                HStack {
                                    Text(preset.name)
                                        .foregroundStyle(ALColor.textPrimary)
                                    Spacer()
                                    if vm.settings.anisetteUrl == preset.url {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(ALColor.accent)
                                    }
                                }
                            }
                        }

                        Button(role: .destructive) {
                            confirmResetAnisette = true
                        } label: {
                            Text("Reiniciar datos de verificación")
                        }
                    }
                } footer: {
                    Text("Al renovar en automático, AppLoader nunca revoca certificados por su cuenta.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Cuenta Apple")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "¿Reiniciar datos de verificación?",
            isPresented: $confirmResetAnisette,
            titleVisibility: .visible
        ) {
            Button("Reiniciar", role: .destructive) {
                vm.resetAnisette()
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Puede que tengas que volver a iniciar sesión con tu Apple ID.")
        }
        .onAppear {
            if email.isEmpty {
                email = vm.settings.savedEmail
            }
        }
    }
}

/// Certificados y App IDs de la cuenta, separados de la pantalla principal de la cuenta.
private struct DeveloperAssetsView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var certPendingRevoke: CertInfo?
    @State private var appIdPendingDelete: AppIdItem?

    var body: some View {
        List {
            Section {
                Button {
                    vm.refreshDeveloperAssets()
                } label: {
                    Label("Actualizar", systemImage: "arrow.clockwise")
                }
                .disabled(vm.isBusy)
            }

            Section("Certificados") {
                if vm.certificates.isEmpty {
                    Text("Toca Actualizar para verlos.")
                        .font(.footnote)
                        .foregroundStyle(ALColor.textSecondary)
                } else {
                    ForEach(vm.certificates) { cert in
                        HStack {
                            VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                                Text(cert.name.isEmpty ? "iOS Development" : cert.name)
                                    .font(.subheadline.weight(.semibold))
                                Text(cert.machineName)
                                    .font(.caption)
                                    .foregroundStyle(ALColor.textSecondary)
                            }
                            Spacer()
                            Menu {
                                Button(role: .destructive) {
                                    certPendingRevoke = cert
                                } label: {
                                    Label("Revocar", systemImage: "xmark.seal")
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .foregroundStyle(ALColor.textSecondary)
                                    .frame(minWidth: ALSpacing.touchMin, minHeight: ALSpacing.touchMin)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Opciones de \(cert.name.isEmpty ? "certificado" : cert.name)")
                        }
                    }
                }
            }

            Section {
                if let payload = vm.appIdsPayload {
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
                            Menu {
                                Button(role: .destructive) {
                                    appIdPendingDelete = item
                                } label: {
                                    Label("Eliminar", systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .foregroundStyle(ALColor.textSecondary)
                                    .frame(minWidth: ALSpacing.touchMin, minHeight: ALSpacing.touchMin)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Opciones de \(item.name)")
                        }
                    }
                } else {
                    Text("Toca Actualizar para verlos.")
                        .font(.footnote)
                        .foregroundStyle(ALColor.textSecondary)
                }
            } header: {
                Text("App IDs")
            } footer: {
                if let payload = vm.appIdsPayload {
                    Text("Te quedan \(payload.availableQuantity) de \(payload.maxQuantity) esta semana.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Certificados y App IDs")
        .navigationBarTitleDisplayMode(.inline)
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
            Text("Esto libera el lugar en tu cuenta de Apple Developer.")
        }
    }
}
