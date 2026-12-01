import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

struct InstallTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    @State private var showIpaPicker = false

    private var ipaContentTypes: [UTType] {
        var types: [UTType] = [.zip, .data]
        if let ipaType = UTType(filenameExtension: "ipa") {
            types.insert(ipaType, at: 0)
        }
        return types
    }

    var body: some View {
        NavigationStack {
            List {
                Section("1. Seleccionar archivo .ipa") {
                    Button {
                        showIpaPicker = true
                    } label: {
                        Label(
                            vm.selectedIpaMeta == nil ? "Elegir archivo .ipa desde Archivos" : "Cambiar archivo .ipa",
                            systemImage: "doc.badge.plus"
                        )
                    }

                    if let meta = vm.selectedIpaMeta {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(meta.appName)
                                .font(.headline)
                            LabeledContent("Bundle ID", value: meta.bundleId)
                                .font(.caption)
                            LabeledContent("Versión", value: meta.displayVersion)
                                .font(.caption)
                            LabeledContent("iOS mínimo", value: meta.minOs.isEmpty ? "—" : meta.minOs)
                                .font(.caption)
                            LabeledContent("Tamaño", value: meta.formattedSize)
                                .font(.caption)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("2. Opciones de firmado") {
                    Toggle("Increased Memory Limit", isOn: $vm.settings.increasedMemoryLimit)
                        .onChange(of: vm.settings.increasedMemoryLimit) { _ in
                            vm.persistState()
                        }
                }

                Section("3. Acción") {
                    Button {
                        guard let url = vm.selectedIpaURL else { return }
                        vm.installIPA(
                            ipaPath: url.path,
                            meta: vm.selectedIpaMeta,
                            increasedMemoryLimit: vm.settings.increasedMemoryLimit
                        )
                    } label: {
                        Label("Firmar e instalar en este iPhone", systemImage: "iphone.and.arrow.forward")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.selectedIpaURL == nil || vm.isBusy)

                    Button {
                        vm.signSelectedIPAOnly()
                    } label: {
                        Label("Solo firmar y exportar .ipa", systemImage: "signature")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.selectedIpaURL == nil || vm.isBusy)

                    if let signedURL = vm.lastSignedIpaURL {
                        ShareLink(item: signedURL) {
                            Label("Compartir / Guardar IPA firmado", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                    }
                }

                Section {
                    Text("Para instalar directamente desde el iPhone, importa tu archivo .mobiledevicepairing en Ajustes y mantén activo tu túnel local (StosVPN o WireGuard en 10.7.0.1).")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Instalar IPA")
            .fileImporter(
                isPresented: $showIpaPicker,
                allowedContentTypes: ipaContentTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let first = urls.first {
                        vm.importIPA(from: first)
                    }
                case .failure(let err):
                    vm.errorMessage = err.localizedDescription
                }
            }
        }
    }
}
