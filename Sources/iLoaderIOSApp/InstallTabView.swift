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
                        VStack(alignment: .leading, spacing: ALSpacing.xs) {
                            Text(meta.appName)
                                .font(.headline)
                            LabeledContent("Bundle ID", value: meta.bundleId)
                                .font(.caption)
                            LabeledContent("Versión", value: meta.displayVersion)
                                .font(.caption)
                            LabeledContent("iOS mínimo", value: meta.minOs.isEmpty ? "—" : meta.minOs)
                                .font(.caption)
                            LabeledContent("Tamaño IPA", value: meta.formattedSize)
                                .font(.caption)
                            if meta.hasExtensions {
                                LabeledContent(
                                    "Extensiones (.appex)",
                                    value: "\(meta.extensionNames.count) (\(meta.extensionNames.joined(separator: ", ")))"
                                )
                                .font(.caption)
                            }
                            LabeledContent(
                                "Cifrado FairPlay DRM",
                                value: meta.isEncryptedFairplay ? "Sí (bloqueado)" : "No"
                            )
                            .font(.caption)
                            .foregroundStyle(meta.isEncryptedFairplay ? ALColor.danger : ALColor.textSecondary)
                        }
                        .padding(.vertical, ALSpacing.xs)
                    }
                }

                if let report = vm.selectedIpaCompatibility {
                    Section("2. Evaluación de compatibilidad") {
                        ModalityCompatibilityRow(
                            title: "Nativa (iOS)",
                            icon: "iphone",
                            compat: report.native
                        )
                        ModalityCompatibilityRow(
                            title: "Contenedor (LiveContainer)",
                            icon: "shippingbox",
                            compat: vm.isContainerRuntimeCompiled
                                ? report.container
                                : ModalityCompatibility(
                                    supported: false,
                                    blockingReason: "Esta compilación corresponde a la variante nativa sin LiveContainer."
                                )
                        )
                    }
                }

                Section("3. Opciones de firmado nativo") {
                    Toggle("Increased Memory Limit (solo modo nativo)", isOn: $vm.settings.increasedMemoryLimit)
                        .onChange(of: vm.settings.increasedMemoryLimit) { _ in
                            vm.persistState()
                        }
                }

                Section {
                    let report = vm.selectedIpaCompatibility
                    let nativeAllowed = (report?.native.supported ?? false) && vm.selectedIpaURL != nil && !vm.isBusy
                    let containerAllowed = vm.isContainerRuntimeCompiled
                        && (report?.container.supported ?? false)
                        && vm.selectedIpaURL != nil
                        && !vm.isBusy
                    let exportAllowed = (report?.exportSigned.supported ?? false) && vm.selectedIpaURL != nil && !vm.isBusy

                    Button {
                        guard let url = vm.selectedIpaURL else { return }
                        vm.installIPA(
                            ipaPath: url.path,
                            meta: vm.selectedIpaMeta,
                            increasedMemoryLimit: vm.settings.increasedMemoryLimit
                        )
                    } label: {
                        Label("Firmar e instalar en este iPhone", systemImage: "iphone.and.arrow.forward")
                            .frame(maxWidth: .infinity, minHeight: ALSpacing.touchMin)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!nativeAllowed)

                    Button {
                        vm.importSelectedIPAToContainer()
                    } label: {
                        Label("Importar como aplicación contenida", systemImage: "shippingbox.and.arrow.backward")
                            .frame(maxWidth: .infinity, minHeight: ALSpacing.touchMin)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!containerAllowed)

                    Button {
                        vm.signSelectedIPAOnly()
                    } label: {
                        Label("Solo firmar y exportar .ipa", systemImage: "signature")
                            .frame(maxWidth: .infinity, minHeight: ALSpacing.touchMin)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!exportAllowed)

                    if let signedURL = vm.lastSignedIpaURL {
                        ShareLink(item: signedURL) {
                            Label("Compartir / Guardar IPA firmado", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity, minHeight: ALSpacing.touchMin)
                        }
                        .buttonStyle(.bordered)
                    }
                } header: {
                    Text("4. Seleccionar modalidad explícita")
                } footer: {
                    Text("AppLoader nunca cambia de modalidad automáticamente. Solo usa paquetes propios o cuya ejecución y modificación estén autorizadas; nunca elude FairPlay ni DRM.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Importar IPA")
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

private struct ModalityCompatibilityRow: View {
    let title: String
    let icon: String
    let compat: ModalityCompatibility

    var body: some View {
        VStack(alignment: .leading, spacing: ALSpacing.xs) {
            HStack(spacing: ALSpacing.sm) {
                Image(systemName: icon)
                    .foregroundStyle(compat.supported ? ALColor.textPrimary : ALColor.danger)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                ALTag(
                    text: compat.supported ? "Compatible" : "Bloqueada",
                    tone: compat.supported ? .neutral : .danger
                )
            }
            if let reason = compat.blockingReason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(ALColor.danger)
            }
            ForEach(compat.warnings, id: \.self) { warn in
                Text("• \(warn)")
                    .font(.caption2)
                    .foregroundStyle(ALColor.textSecondary)
            }
        }
        .padding(.vertical, ALSpacing.xxs)
    }
}
