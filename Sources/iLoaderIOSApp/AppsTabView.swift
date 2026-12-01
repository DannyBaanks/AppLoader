import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

struct AppsTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    let switchToInstall: () -> Void
    @State private var selectedFilter: UnifiedLibraryFilter = .all
    @State private var showSelfIpaPicker = false
    @State private var selectedContainerForDetails: ContainerAppRecord?
    @State private var containerPendingUpdate: ContainerAppRecord?
    @State private var containerPendingDelete: ContainerAppRecord?

    private var ipaContentTypes: [UTType] {
        var types: [UTType] = [.zip, .data]
        if let ipaType = UTType(filenameExtension: "ipa") {
            types.insert(ipaType, at: 0)
        }
        return types
    }

    private var filteredNativeApps: [InstalledAppRecord] {
        switch selectedFilter {
        case .all, .native:
            return vm.installedApps
        case .container:
            return []
        case .needsRenewal:
            let now = Date()
            return vm.installedApps.filter {
                $0.expiresAt.timeIntervalSince(now) <= vm.renewalSettings.thresholdHours.timeInterval
            }
        case .hasErrors:
            return vm.installedApps.filter { $0.lastAttemptResult.isFailure }
        }
    }

    private var filteredContainerApps: [ContainerAppRecord] {
        switch selectedFilter {
        case .all, .container:
            return vm.containerApps
        case .native:
            return []
        case .needsRenewal:
            return vm.containerApps.filter { $0.needsResign(activeCertSerial: vm.lastKnownCertSerial) }
        case .hasErrors:
            return vm.containerApps.filter { $0.status.isError || ($0.lastError != nil && !($0.lastError ?? "").isEmpty) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        StatusPill(
                            title: vm.loginInfo == nil ? "Sin sesión" : "Apple ID",
                            icon: vm.loginInfo == nil ? "person.crop.circle.badge.xmark" : "checkmark.seal.fill",
                            tint: vm.loginInfo == nil ? .orange : .green
                        )
                        StatusPill(
                            title: vm.pairingSummary == nil ? "Sin pairing" : "Pairing",
                            icon: vm.pairingSummary == nil ? "cable.connector.slash" : "iphone.radiowaves.left.and.right",
                            tint: vm.pairingSummary == nil ? .orange : .blue
                        )
                        StatusPill(
                            title: vm.liveProcessBundleId != nil ? "Contenedor" : "Solo nativo",
                            icon: vm.liveProcessBundleId != nil ? "shippingbox.fill" : "shippingbox",
                            tint: vm.liveProcessBundleId != nil ? .purple : .secondary
                        )
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))

                    Picker("Filtro de biblioteca", selection: $selectedFilter) {
                        ForEach(UnifiedLibraryFilter.allCases) { f in
                            Text(f.rawValue).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)

                    Button {
                        vm.renewAllNow()
                    } label: {
                        Label("Renovar apps nativas ahora", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.installedApps.isEmpty || vm.isBusy)
                } footer: {
                    if vm.renewalSettings.enabled {
                        Text("Renovación automática nativa activa (umbral: \(vm.renewalSettings.thresholdHours.rawValue) h). Renovar AppLoader no refirma automáticamente los contenedores; su vigencia depende del certificado activo del equipo.")
                    } else {
                        Text("Renovación automática desactivada (opt-in en Ajustes). Las apps nativas y contenidas se gestionan por separado.")
                    }
                }

                if !filteredContainerApps.isEmpty || selectedFilter == .container {
                    Section {
                        if filteredContainerApps.isEmpty {
                            Text("No hay aplicaciones importadas en Contenedor. Selecciona un .ipa en la pestaña Instalar y elige «Importar como aplicación contenida».")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(filteredContainerApps) { app in
                                ContainerAppRow(
                                    app: app,
                                    activeCertSerial: vm.lastKnownCertSerial,
                                    isBusy: vm.isBusy,
                                    canLaunch: vm.liveProcessBundleId != nil,
                                    onLaunch: { vm.launchContainerApp(app) },
                                    onInspect: { selectedContainerForDetails = app },
                                    onResign: { vm.resignContainerApp(app) }
                                )
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        containerPendingDelete = app
                                    } label: {
                                        Label("Eliminar", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("Aplicaciones en Contenedor — LiveContainer (\(filteredContainerApps.count))")
                    } footer: {
                        Text("Ejecutadas dentro de LiveProcess sin instalarse en SpringBoard. Separación lógica de datos por contenedor; no equivale a un sandbox de sistema independiente entre invitados.")
                    }
                }

                if !filteredNativeApps.isEmpty || selectedFilter == .native || selectedFilter == .all {
                    Section("Aplicaciones Nativas — iOS (\(filteredNativeApps.count))") {
                        if filteredNativeApps.isEmpty {
                            Text("Sin aplicaciones nativas en este filtro.")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(filteredNativeApps) { app in
                                InstalledAppRow(
                                    app: app,
                                    autoRenewalGlobalEnabled: vm.renewalSettings.enabled,
                                    isBusy: vm.isBusy,
                                    onRefresh: { vm.refreshInstalledApp(app) },
                                    onToggleAutoRenew: { authorized in
                                        vm.setAppAutoRenewAuthorized(bundleId: app.bundleId, authorized: authorized)
                                    },
                                    onAttachSelfIpa: { showSelfIpaPicker = true }
                                )
                                .swipeActions(edge: .trailing) {
                                    if !app.isSelfApp {
                                        Button(role: .destructive) {
                                            vm.removeInstalledRecord(app)
                                        } label: {
                                            Label("Quitar", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("AppLoader")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        switchToInstall()
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .onAppear {
                vm.refreshLiveProcessDetection()
            }
            .sheet(item: $selectedContainerForDetails) { app in
                ContainerAppDetailSheet(
                    app: vm.containerApps.first(where: { $0.bundleFolderName == app.bundleFolderName }) ?? app,
                    activeCertSerial: vm.lastKnownCertSerial,
                    backupURL: vm.lastExportedContainerBackupURL,
                    isBusy: vm.isBusy,
                    canLaunch: vm.liveProcessBundleId != nil,
                    onLaunch: {
                        selectedContainerForDetails = nil
                        vm.launchContainerApp(app)
                    },
                    onResign: {
                        vm.resignContainerApp(app)
                    },
                    onUpdateIpa: {
                        selectedContainerForDetails = nil
                        containerPendingUpdate = app
                    },
                    onBackupData: {
                        vm.exportContainerDataBackup(app)
                    },
                    onDelete: {
                        selectedContainerForDetails = nil
                        containerPendingDelete = app
                    }
                )
            }
            .confirmationDialog(
                "Eliminar \(containerPendingDelete?.appName ?? "aplicación")",
                isPresented: Binding(
                    get: { containerPendingDelete != nil },
                    set: { if !$0 { containerPendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = containerPendingDelete {
                    Button("Eliminar app y borrar sus datos", role: .destructive) {
                        vm.deleteContainerApp(target, deleteData: true)
                        containerPendingDelete = nil
                    }
                    Button("Eliminar solo el bundle (conservar datos)") {
                        vm.deleteContainerApp(target, deleteData: false)
                        containerPendingDelete = nil
                    }
                }
                Button("Cancelar", role: .cancel) {
                    containerPendingDelete = nil
                }
            } message: {
                Text("Puedes eliminar por completo el contenedor o conservar su carpeta de datos para una reimportación posterior.")
            }
            .fileImporter(
                isPresented: $showSelfIpaPicker,
                allowedContentTypes: ipaContentTypes,
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    vm.attachSelfIPA(from: first)
                } else if case .failure(let err) = result {
                    vm.errorMessage = err.localizedDescription
                }
            }
            .fileImporter(
                isPresented: Binding(
                    get: { containerPendingUpdate != nil },
                    set: { if !$0 { containerPendingUpdate = nil } }
                ),
                allowedContentTypes: ipaContentTypes,
                allowsMultipleSelection: false
            ) { result in
                guard let target = containerPendingUpdate else { return }
                containerPendingUpdate = nil
                if case .success(let urls) = result, let first = urls.first {
                    vm.updateContainerApp(target, from: first)
                } else if case .failure(let err) = result {
                    vm.errorMessage = err.localizedDescription
                }
            }
        }
    }
}

private struct StatusPill: View {
    let title: String
    let icon: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundColor(tint)
            Text(title)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(tint.opacity(0.12), in: Capsule())
    }
}

private struct ModalityBadge: View {
    let modality: ExecutionModality

    var body: some View {
        Text(modality.shortBadge)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                (modality == .container ? Color.purple : Color.blue).opacity(0.15),
                in: Capsule()
            )
            .foregroundColor(modality == .container ? .purple : .blue)
    }
}

private struct ContainerAppRow: View {
    let app: ContainerAppRecord
    let activeCertSerial: String?
    let isBusy: Bool
    let canLaunch: Bool
    let onLaunch: () -> Void
    let onInspect: () -> Void
    let onResign: () -> Void

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private var needsResign: Bool {
        app.needsResign(activeCertSerial: activeCertSerial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.purple.opacity(0.16))
                    .frame(width: 44, height: 44)
                    .overlay(
                        Image(systemName: "shippingbox.fill")
                            .font(.title3)
                            .foregroundColor(.purple)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(app.appName)
                            .font(.headline)
                            .lineLimit(1)
                        ModalityBadge(modality: .container)
                    }
                    Text("\(app.bundleId) · v\(app.version) · \(app.formattedSize)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(app.status.isError ? Color.red : (needsResign ? Color.orange : Color.green))
                            .frame(width: 7, height: 7)
                        Text(needsResign ? "Requiere refirmado JIT-less" : app.status.displayLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(app.status.isError ? .red : .primary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if needsResign {
                    Button("Refirmar") {
                        onResign()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .disabled(isBusy)
                } else {
                    Button("Abrir") {
                        onLaunch()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .controlSize(.small)
                    .disabled(isBusy || !canLaunch)
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Importada: \(Self.dateFormatter.string(from: app.importedAt))")
                    if let serial = app.signedCertSerial, !serial.isEmpty {
                        Text("Firma JIT-less · Cert \(serial.prefix(10))… · Slot Keychain #\(app.keychainGroupId)")
                    }
                    if let err = app.lastError, !err.isEmpty {
                        Text("Último error: \(err)")
                            .foregroundColor(.red)
                            .lineLimit(2)
                    }
                }
                .font(.caption2)
                .foregroundColor(.secondary)

                Spacer()

                Button {
                    onInspect()
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct ContainerAppDetailSheet: View {
    let app: ContainerAppRecord
    let activeCertSerial: String?
    let backupURL: URL?
    let isBusy: Bool
    let canLaunch: Bool
    let onLaunch: () -> Void
    let onResign: () -> Void
    let onUpdateIpa: () -> Void
    let onBackupData: () -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Identidad y estado") {
                    LabeledContent("Nombre", value: app.appName)
                    LabeledContent("Bundle ID", value: app.bundleId)
                    LabeledContent("Versión", value: app.version)
                    LabeledContent("Modalidad", value: ExecutionModality.container.label)
                    LabeledContent("Estado", value: app.status.displayLabel)
                    LabeledContent("Tamaño descomprimido", value: app.formattedSize)
                    LabeledContent("Contenedor de datos", value: app.dataUUID)
                        .font(.caption)
                    LabeledContent("Slot Keychain lógico", value: "#\(app.keychainGroupId)")
                }

                Section("Firma JIT-less") {
                    LabeledContent("Team ID", value: app.signedTeamId ?? "—")
                    LabeledContent("Certificado", value: app.signedCertSerial ?? "Sin firma")
                        .font(.caption)
                    LabeledContent(
                        "Coincide con cert. activo",
                        value: app.needsResign(activeCertSerial: activeCertSerial) ? "No (refirmar)" : "Sí"
                    )
                }

                if let err = app.lastError, !err.isEmpty {
                    Section("Último error registrado") {
                        Text(err)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                if !app.compatibilityNotes.isEmpty {
                    Section("Diagnóstico y límites conocidos") {
                        ForEach(app.compatibilityNotes, id: \.self) { note in
                            Text(note)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Section("Acciones") {
                    Button {
                        onLaunch()
                    } label: {
                        Label("Lanzar en LiveProcess", systemImage: "play.fill")
                    }
                    .disabled(isBusy || !canLaunch)

                    Button {
                        onResign()
                    } label: {
                        Label("Refirmar binarios (conservar datos)", systemImage: "signature")
                    }
                    .disabled(isBusy)

                    Button {
                        onUpdateIpa()
                    } label: {
                        Label("Actualizar IPA conservando datos", systemImage: "arrow.up.doc")
                    }
                    .disabled(isBusy)

                    Button {
                        onBackupData()
                    } label: {
                        Label("Exportar respaldo de datos (.zip)", systemImage: "externaldrive.badge.plus")
                    }
                    .disabled(isBusy)

                    if let backupURL {
                        ShareLink(item: backupURL) {
                            Label("Compartir último respaldo", systemImage: "square.and.arrow.up")
                        }
                    }

                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label("Eliminar del contenedor", systemImage: "trash")
                    }
                }
            }
            .navigationTitle(app.appName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
    }
}

private struct InstalledAppRow: View {
    let app: InstalledAppRecord
    let autoRenewalGlobalEnabled: Bool
    let isBusy: Bool
    let onRefresh: () -> Void
    let onToggleAutoRenew: (Bool) -> Void
    let onAttachSelfIpa: () -> Void

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(app.isSelfApp ? Color.indigo.opacity(0.18) : Color.accentColor.opacity(0.15))
                    .frame(width: 44, height: 44)
                    .overlay(
                        Image(systemName: app.isSelfApp ? "arrow.triangle.2.circlepath.circle.fill" : "app.fill")
                            .font(.title3)
                            .foregroundColor(app.isSelfApp ? .indigo : .accentColor)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(app.appName)
                            .font(.headline)
                            .lineLimit(1)
                        ModalityBadge(modality: .native)
                        if app.isSelfApp {
                            Text("Host")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.indigo.opacity(0.15), in: Capsule())
                                .foregroundColor(.indigo)
                        }
                    }
                    Text("\(app.bundleId) · v\(app.version)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(app.isExpired() ? Color.red : (app.remainingDays() <= 2 ? Color.orange : Color.green))
                            .frame(width: 7, height: 7)
                        Text(app.expiryLabel())
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(app.isExpired() ? .red : .primary)
                        if app.expiryIsFromProfile {
                            Text("· Perfil real")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Spacer()

                Button("Renovar") {
                    onRefresh()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isBusy)
            }

            if app.isSelfApp && app.ipaLocalPath.isEmpty {
                Button {
                    onAttachSelfIpa()
                } label: {
                    Label("Adjuntar IPA (opcional, respaldo si caduca certificado)", systemImage: "doc.badge.plus")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Toggle(isOn: Binding(
                get: { app.autoRenewAuthorized },
                set: { onToggleAutoRenew($0) }
            )) {
                Text("Autorizar renovación automática")
                    .font(.caption.weight(.medium))
            }
            .tint(.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text("Vence: \(Self.dateFormatter.string(from: app.expiresAt))")
                if let last = app.lastAttemptAt {
                    Text("Último intento: \(Self.dateFormatter.string(from: last)) — \(app.lastAttemptResult.displayLabel)")
                        .foregroundColor(app.lastAttemptResult.isFailure ? .red : .secondary)
                } else {
                    Text("Último intento: \(app.lastAttemptResult.displayLabel)")
                }
                if autoRenewalGlobalEnabled && app.autoRenewAuthorized, let next = app.nextCheckAt {
                    Text("Siguiente comprobación: \(Self.dateFormatter.string(from: next))")
                }
            }
            .font(.caption2)
            .foregroundColor(.secondary)
        }
        .padding(.vertical, 6)
    }
}
