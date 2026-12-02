import SwiftUI
import iLoaderIOSCore

struct AccountTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var email: String = ""
    @State private var password: String = ""
    @State private var saveToKeychain: Bool = true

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
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(cert.name.isEmpty ? "iOS Development" : cert.name)
                                            .font(.subheadline.weight(.semibold))
                                        Text("\(cert.machineName) · \(cert.serialNumber)")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Button("Revocar", role: .destructive) {
                                        vm.revokeCertificate(cert)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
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
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.subheadline.weight(.semibold))
                                        Text(item.identifier)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        vm.deleteAppId(item)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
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
                        vm.resetAnisette()
                    } label: {
                        Label("Reiniciar datos de Anisette", systemImage: "arrow.counterclockwise")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Cuenta Apple")
            .onAppear {
                if email.isEmpty {
                    email = vm.settings.savedEmail
                }
            }
        }
    }
}
