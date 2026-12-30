import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

/// Instalar en un paso: eliges el .ipa, ves qué app es y tocas un botón.
/// Exportar firmado, más memoria y los detalles técnicos quedan en «Más opciones».
struct InstallTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    @StateObject private var libraries = LibraryCatalog()
    @State private var showIpaPicker = false

    private var ipaContentTypes: [UTType] {
        var types: [UTType] = [.zip, .data]
        if let ipaType = UTType(filenameExtension: "ipa") {
            types.insert(ipaType, at: 0)
        }
        return types
    }

    private var containerCompat: ModalityCompatibility? {
        guard let report = vm.selectedIpaCompatibility else { return nil }
        if vm.isContainerRuntimeCompiled { return report.container }
        return ModalityCompatibility(
            supported: false,
            blockingReason: "Esta versión de AppLoader no incluye apps dentro de AppLoader."
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ALSpacing.xl) {
                    if let meta = vm.selectedIpaMeta {
                        selectedAppCard(meta)
                        actions(meta)
                        moreOptions
                    } else {
                        emptyState
                    }

                    CatalogSection()
                    librariesLink

                    Text("Instala solo apps propias o que tengas permiso de modificar. Las apps con DRM de la App Store no se pueden firmar.")
                        .font(.footnote)
                        .foregroundStyle(ALColor.textSecondary)
                        .padding(.horizontal, ALSpacing.xs)
                }
                .padding(.horizontal, ALSpacing.lg)
                .padding(.vertical, ALSpacing.md)
            }
            .background(ALColor.canvas)
            .navigationTitle("Instalar")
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

    // MARK: - Sin archivo

    private var emptyState: some View {
        VStack(spacing: ALSpacing.md) {
            Image(systemName: "arrow.down.app")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(ALColor.textSecondary)
                .accessibilityHidden(true)
            Text("Elige un archivo .ipa")
                .font(.title3.weight(.semibold))
            Text("Desde Archivos, iCloud o donde lo tengas guardado.")
                .font(.subheadline)
                .foregroundStyle(ALColor.textSecondary)
                .multilineTextAlignment(.center)
            Button {
                showIpaPicker = true
            } label: {
                ALWideButtonLabel(title: "Elegir archivo")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, ALSpacing.sm)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, ALSpacing.lg)
    }

    // MARK: - Bibliotecas de otros autores

    private var librariesLink: some View {
        NavigationLink {
            LibrariesView(libraries: libraries)
        } label: {
            HStack(spacing: ALSpacing.md) {
                Image(systemName: "books.vertical")
                    .font(.title3)
                    .foregroundStyle(ALColor.accent)
                    .frame(width: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                    Text("Más bibliotecas")
                        .foregroundStyle(ALColor.textPrimary)
                    Text(libraries.active.isEmpty
                         ? "De otros autores. Tú decides cuáles activar."
                         : libraries.active.map(\.name).joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(ALColor.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: ALSpacing.sm)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ALColor.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, ALSpacing.lg)
            .padding(.vertical, ALSpacing.md)
            .background(ALColor.surface, in: ALShape.card)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
    }

    // MARK: - App elegida

    private func selectedAppCard(_ meta: IpaMetadata) -> some View {
        HStack(spacing: ALSpacing.md) {
            AppIconView(name: meta.appName, bundleId: meta.bundleId, ipaPath: vm.selectedIpaURL?.path, size: 60)
            VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                Text(meta.appName)
                    .font(.headline)
                    .lineLimit(1)
                Text("Versión \(meta.displayVersion) · \(meta.formattedSize)")
                    .font(.subheadline)
                    .foregroundStyle(ALColor.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: ALSpacing.sm)
            Button("Cambiar") {
                showIpaPicker = true
            }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: ALSpacing.touchMin)
        }
        .padding(ALSpacing.lg)
        .background(ALColor.surface, in: ALShape.card)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func actions(_ meta: IpaMetadata) -> some View {
        let report = vm.selectedIpaCompatibility
        let hasFile = vm.selectedIpaURL != nil
        let nativeAllowed = (report?.native.supported ?? false) && hasFile && !vm.isBusy
        let containerAllowed = (containerCompat?.supported ?? false) && hasFile && !vm.isBusy

        VStack(alignment: .leading, spacing: ALSpacing.lg) {
            if meta.isEncryptedFairplay {
                Label("Esta app tiene DRM de la App Store y no se puede instalar con AppLoader.", systemImage: "lock.fill")
                    .font(.subheadline)
                    .foregroundStyle(ALColor.danger)
            }

            VStack(spacing: ALSpacing.sm) {
                Button {
                    guard let url = vm.selectedIpaURL else { return }
                    vm.installIPA(
                        ipaPath: url.path,
                        meta: vm.selectedIpaMeta,
                        increasedMemoryLimit: vm.settings.increasedMemoryLimit
                    )
                } label: {
                    ALWideButtonLabel(title: "Instalar en este iPhone")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!nativeAllowed)

                caption(
                    for: report?.native,
                    fallback: "Queda instalada como cualquier app. AppLoader puede renovarla antes de que venza."
                )
            }

            if vm.isContainerRuntimeCompiled {
                VStack(spacing: ALSpacing.sm) {
                    Button {
                        vm.importSelectedIPAToContainer()
                    } label: {
                        ALWideButtonLabel(title: "Abrir dentro de AppLoader")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!containerAllowed)

                    caption(
                        for: containerCompat,
                        fallback: "No se instala en tu iPhone ni ocupa uno de tus 3 lugares para apps."
                    )
                }
            }

            if let signedURL = vm.lastSignedIpaURL {
                ShareLink(item: signedURL) {
                    ALWideButtonLabel(title: "Compartir .ipa firmado", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
            }
        }
    }

    /// Texto bajo cada botón: el motivo si está bloqueado, o qué hace si se puede.
    private func caption(for compat: ModalityCompatibility?, fallback: String) -> some View {
        let blocked = compat.map { !$0.supported } ?? false
        let text = blocked ? (compat?.blockingReason ?? "No disponible para esta app.") : fallback
        return Text(text)
            .font(.footnote)
            .foregroundStyle(blocked ? ALColor.danger : ALColor.textSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    // MARK: - Más opciones

    private var moreOptions: some View {
        let exportAllowed = (vm.selectedIpaCompatibility?.exportSigned.supported ?? false)
            && vm.selectedIpaURL != nil
            && !vm.isBusy

        return VStack(alignment: .leading, spacing: ALSpacing.sm) {
            Text("Más opciones")
                .font(.footnote.weight(.medium))
                .foregroundStyle(ALColor.textSecondary)
                .textCase(.uppercase)
                .padding(.horizontal, ALSpacing.lg)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                Button {
                    vm.signSelectedIPAOnly()
                } label: {
                    optionRow(title: "Solo firmar y exportar .ipa")
                }
                .buttonStyle(.plain)
                .disabled(!exportAllowed)
                .opacity(exportAllowed ? 1 : 0.4)

                Divider()

                Toggle(isOn: $vm.settings.increasedMemoryLimit) {
                    VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                        Text("Más memoria para la app")
                        Text("Solo al instalar en el iPhone")
                            .font(.caption)
                            .foregroundStyle(ALColor.textSecondary)
                    }
                }
                .onChange(of: vm.settings.increasedMemoryLimit) { _ in
                    vm.persistState()
                }
                .padding(.vertical, ALSpacing.sm)

                Divider()

                NavigationLink {
                    IpaTechnicalDetailsView()
                } label: {
                    optionRow(title: "Detalles técnicos")
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, ALSpacing.lg)
            .background(ALColor.surface, in: ALShape.card)
        }
    }

    private func optionRow(title: String) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(ALColor.textPrimary)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ALColor.textSecondary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: ALSpacing.touchMin)
        .contentShape(Rectangle())
    }
}

// MARK: - Detalles técnicos del .ipa

private struct IpaTechnicalDetailsView: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        List {
            if let meta = vm.selectedIpaMeta {
                Section("Paquete") {
                    LabeledContent("Bundle ID", value: meta.bundleId)
                        .font(.caption)
                    LabeledContent("Versión", value: meta.displayVersion)
                    LabeledContent("iOS mínimo", value: meta.minOs.isEmpty ? "—" : meta.minOs)
                    LabeledContent("Tamaño", value: meta.formattedSize)
                    if meta.hasExtensions {
                        LabeledContent(
                            "Extensiones (.appex)",
                            value: "\(meta.extensionNames.count) (\(meta.extensionNames.joined(separator: ", ")))"
                        )
                        .font(.caption)
                    }
                    LabeledContent("Cifrado FairPlay (DRM)", value: meta.isEncryptedFairplay ? "Sí (bloqueado)" : "No")
                        .foregroundStyle(meta.isEncryptedFairplay ? ALColor.danger : ALColor.textPrimary)
                }
            }

            if let report = vm.selectedIpaCompatibility {
                Section("Compatibilidad") {
                    ModalityCompatibilityRow(title: "Instalar en el iPhone", compat: report.native)
                    if vm.isContainerRuntimeCompiled {
                        ModalityCompatibilityRow(title: "Dentro de AppLoader (LiveContainer)", compat: report.container)
                    }
                    ModalityCompatibilityRow(title: "Exportar firmado", compat: report.exportSigned)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Detalles técnicos")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ModalityCompatibilityRow: View {
    let title: String
    let compat: ModalityCompatibility

    var body: some View {
        VStack(alignment: .leading, spacing: ALSpacing.xs) {
            HStack(spacing: ALSpacing.sm) {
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
