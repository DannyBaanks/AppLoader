import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

struct AppsTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let switchToInstall: () -> Void

    @State private var selectedFilter: UnifiedLibraryFilter = .all
    @State private var showSelfIpaPicker = false
    @State private var selectedContainerForDetails: ContainerAppRecord?
    @State private var containerPendingUpdate: ContainerAppRecord?
    @State private var containerPendingDelete: ContainerAppRecord?
    @State private var nativePendingRemove: InstalledAppRecord?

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

    private var isCompletelyEmpty: Bool {
        vm.installedApps.isEmpty && vm.containerApps.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: ALSpacing.lg) {
                    statusCard

                    filterStrip

                    if isCompletelyEmpty {
                        emptyLibraryCard
                    } else {
                        if !filteredContainerApps.isEmpty || selectedFilter == .container {
                            containerSection
                        }

                        if !filteredNativeApps.isEmpty || selectedFilter == .native || selectedFilter == .all {
                            nativeSection
                        }
                    }

                    renewalFootnote
                }
                .padding(.horizontal, ALSpacing.lg)
                .padding(.vertical, ALSpacing.md)
            }
            .background(ALColor.canvas)
            .navigationTitle("AppLoader")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        switchToInstall()
                    } label: {
                        Image(systemName: "plus")
                            .frame(minWidth: ALSpacing.touchMin, minHeight: ALSpacing.touchMin)
                    }
                    .accessibilityLabel("Importar IPA")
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
            .confirmationDialog(
                "Quitar \(nativePendingRemove?.appName ?? "aplicación") de la lista",
                isPresented: Binding(
                    get: { nativePendingRemove != nil },
                    set: { if !$0 { nativePendingRemove = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = nativePendingRemove {
                    Button("Quitar registro", role: .destructive) {
                        vm.removeInstalledRecord(target)
                        nativePendingRemove = nil
                    }
                }
                Button("Cancelar", role: .cancel) {
                    nativePendingRemove = nil
                }
            } message: {
                Text("Esto solo quita el registro de AppLoader; no desinstala la app de tu iPhone.")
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

    // MARK: - Subvistas de pantalla producto

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: ALSpacing.md) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: ALSpacing.sm) {
                    statusItems
                }
            } else {
                HStack(spacing: ALSpacing.sm) {
                    statusItems
                }
            }

            Divider()

            Button {
                vm.renewAllNow()
            } label: {
                Label("Renovar apps nativas ahora", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: ALSpacing.touchMin)
            }
            .buttonStyle(.borderedProminent)
            .disabled(vm.installedApps.isEmpty || vm.isBusy)
        }
        .padding(ALSpacing.lg)
        .background(ALColor.surface, in: ALShape.card)
    }

    @ViewBuilder
    private var statusItems: some View {
        ALStatusRowItem(
            title: "Cuenta",
            value: vm.loginInfo == nil ? "Sin sesión" : "Apple ID",
            icon: vm.loginInfo == nil ? "person.crop.circle.badge.xmark" : "checkmark.seal",
            needsAttention: vm.loginInfo == nil
        )
        ALStatusRowItem(
            title: "Dispositivo",
            value: vm.pairingSummary == nil ? "Sin pairing" : "Vinculado",
            icon: vm.pairingSummary == nil ? "cable.connector.slash" : "iphone.radiowaves.left.and.right",
            needsAttention: vm.pairingSummary == nil
        )
        ALStatusRowItem(
            title: "Runtime",
            value: vm.liveProcessBundleId != nil ? "Contenedor" : "Solo nativo",
            icon: "shippingbox",
            needsAttention: false
        )
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ALSpacing.sm) {
                ForEach(UnifiedLibraryFilter.allCases) { filter in
                    let active = selectedFilter == filter
                    Button {
                        withAnimation(ALMotion.easeOut(reduceMotion: reduceMotion)) {
                            selectedFilter = filter
                        }
                    } label: {
                        Text(filter.rawValue)
                            .font(.subheadline.weight(active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.white : ALColor.textPrimary)
                            .padding(.horizontal, ALSpacing.md)
                            .frame(minHeight: ALSpacing.touchMin)
                            .background(active ? ALColor.accent : ALColor.surface, in: ALShape.control)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? [.isSelected] : [])
                }
            }
        }
    }

    private var emptyLibraryCard: some View {
        VStack(alignment: .leading, spacing: ALSpacing.sm) {
            Text("Aún no hay aplicaciones")
                .font(.headline)
                .foregroundStyle(ALColor.textPrimary)
            Text("Importa un archivo .ipa para instalarlo de forma nativa o ejecutarlo dentro de LiveContainer.")
                .font(.subheadline)
                .foregroundStyle(ALColor.textSecondary)
            Button {
                switchToInstall()
            } label: {
                Label("Ir a Instalar", systemImage: "arrow.down.app")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: ALSpacing.touchMin)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, ALSpacing.xs)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(ALSpacing.lg)
        .background(ALColor.surface, in: ALShape.card)
    }

    private var containerSection: some View {
        VStack(alignment: .leading, spacing: ALSpacing.sm) {
            ALSectionHeader(
                title: "En Contenedor (LiveContainer)",
                count: filteredContainerApps.count,
                subtitle: "Ejecutadas en LiveProcess sin instalarse en SpringBoard. Separación lógica de datos por contenedor."
            )

            if filteredContainerApps.isEmpty {
                Text("No hay aplicaciones en Contenedor para este filtro. Selecciona un .ipa en Instalar y elige «Importar como aplicación contenida».")
                    .font(.footnote)
                    .foregroundStyle(ALColor.textSecondary)
                    .padding(ALSpacing.lg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ALColor.surface, in: ALShape.card)
            } else {
                VStack(spacing: ALSpacing.sm) {
                    ForEach(filteredContainerApps) { app in
                        ContainerAppCard(
                            app: app,
                            activeCertSerial: vm.lastKnownCertSerial,
                            isBusy: vm.isBusy,
                            canLaunch: vm.liveProcessBundleId != nil,
                            onLaunch: { vm.launchContainerApp(app) },
                            onInspect: { selectedContainerForDetails = app },
                            onResign: { vm.resignContainerApp(app) },
                            onDelete: { containerPendingDelete = app }
                        )
                    }
                }
            }
        }
    }

    private var nativeSection: some View {
        VStack(alignment: .leading, spacing: ALSpacing.sm) {
            ALSectionHeader(
                title: "Nativas (iOS)",
                count: filteredNativeApps.count
            )

            if filteredNativeApps.isEmpty {
                Text("Sin aplicaciones nativas en este filtro.")
                    .font(.footnote)
                    .foregroundStyle(ALColor.textSecondary)
                    .padding(ALSpacing.lg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ALColor.surface, in: ALShape.card)
            } else {
                VStack(spacing: ALSpacing.sm) {
                    ForEach(filteredNativeApps) { app in
                        let bundledDef = BundledAppCatalog.def(forRecord: app)
                        InstalledAppCard(
                            app: app,
                            autoRenewalGlobalEnabled: vm.renewalSettings.enabled,
                            isBusy: vm.isBusy,
                            bundledDef: bundledDef,
                            onReinstallBundled: bundledDef == nil ? nil : {
                                if let def = bundledDef {
                                    Task { await vm.installBundledApp(def, interactive2FA: true) }
                                }
                            },
                            onRefresh: { vm.refreshInstalledApp(app) },
                            onToggleAutoRenew: { authorized in
                                vm.setAppAutoRenewAuthorized(bundleId: app.bundleId, authorized: authorized)
                            },
                            onAttachSelfIpa: { showSelfIpaPicker = true },
                            onRemove: app.isSelfApp ? nil : { nativePendingRemove = app }
                        )
                    }
                }
            }
        }
    }

    private var renewalFootnote: some View {
        Group {
            if vm.renewalSettings.enabled {
                Text("Renovación automática nativa activa (umbral: \(vm.renewalSettings.thresholdHours.rawValue) h). Renovar AppLoader no refirma automáticamente los contenedores; su vigencia depende del certificado activo del equipo.")
            } else {
                Text("Renovación automática desactivada (opt-in en Ajustes). Las apps nativas y contenidas se gestionan por separado.")
            }
        }
        .font(.footnote)
        .foregroundStyle(ALColor.textSecondary)
        .padding(.horizontal, ALSpacing.xs)
    }
}

// MARK: - Tarjetas de aplicación

private struct ContainerAppCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let app: ContainerAppRecord
    let activeCertSerial: String?
    let isBusy: Bool
    let canLaunch: Bool
    let onLaunch: () -> Void
    let onInspect: () -> Void
    let onResign: () -> Void
    let onDelete: () -> Void

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private var needsResign: Bool {
        app.needsResign(activeCertSerial: activeCertSerial)
    }

    private var statusColor: Color {
        if app.status.isError { return ALColor.danger }
        if needsResign { return ALColor.attention }
        return ALColor.textSecondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ALSpacing.md) {
            headerLayout

            VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                Text("Importada: \(Self.dateFormatter.string(from: app.importedAt))")
                if let serial = app.signedCertSerial, !serial.isEmpty {
                    Text("Firma JIT-less · Cert \(serial.prefix(10))… · Slot Keychain #\(app.keychainGroupId)")
                }
                if let err = app.lastError, !err.isEmpty {
                    Text("Último error: \(err)")
                        .foregroundStyle(ALColor.danger)
                }
            }
            .font(.caption)
            .foregroundStyle(ALColor.textSecondary)
        }
        .padding(ALSpacing.lg)
        .background(ALColor.surface, in: ALShape.card)
    }

    @ViewBuilder
    private var headerLayout: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: ALSpacing.sm) {
                titleBlock
                actionButtons
            }
        } else {
            HStack(alignment: .top, spacing: ALSpacing.md) {
                iconBadge
                titleBlock
                Spacer(minLength: ALSpacing.xs)
                actionButtons
            }
        }
    }

    private var iconBadge: some View {
        Image(systemName: "shippingbox")
            .font(.title3)
            .foregroundStyle(ALColor.textPrimary)
            .frame(width: ALSpacing.touchMin, height: ALSpacing.touchMin)
            .background(ALColor.surfaceMuted, in: ALShape.control)
            .accessibilityHidden(true)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: ALSpacing.xs) {
            HStack(spacing: ALSpacing.xs) {
                Text(app.appName)
                    .font(.headline)
                    .foregroundStyle(ALColor.textPrimary)
                ALTag(text: ExecutionModality.container.shortBadge)
            }
            Text("\(app.bundleId) · v\(app.version) · \(app.formattedSize)")
                .font(.caption)
                .foregroundStyle(ALColor.textSecondary)
                .truncationMode(.middle)
            Text(needsResign ? "Requiere refirmado JIT-less" : app.status.displayLabel)
                .font(.caption.weight(.semibold))
                .foregroundStyle(statusColor)
        }
    }

    private var actionButtons: some View {
        HStack(spacing: ALSpacing.xs) {
            if needsResign {
                Button("Refirmar") {
                    onResign()
                }
                .buttonStyle(.borderedProminent)
                .tint(ALColor.attention)
                .frame(minHeight: ALSpacing.touchMin)
                .disabled(isBusy)
            } else {
                Button("Abrir") {
                    onLaunch()
                }
                .buttonStyle(.bordered)
                .frame(minHeight: ALSpacing.touchMin)
                .disabled(isBusy || !canLaunch)
            }

            Menu {
                Button {
                    onInspect()
                } label: {
                    Label("Ver detalles y respaldo", systemImage: "info.circle")
                }
                Button {
                    onResign()
                } label: {
                    Label("Refirmar binarios", systemImage: "signature")
                }
                .disabled(isBusy)
                Divider()
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("Eliminar contenedor", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body)
                    .foregroundStyle(ALColor.textSecondary)
                    .frame(minWidth: ALSpacing.touchMin, minHeight: ALSpacing.touchMin)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Más opciones de \(app.appName)")
        }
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
                            .foregroundStyle(ALColor.danger)
                    }
                }

                if !app.compatibilityNotes.isEmpty {
                    Section("Diagnóstico y límites conocidos") {
                        ForEach(app.compatibilityNotes, id: \.self) { note in
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(ALColor.textSecondary)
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

private struct InstalledAppCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let app: InstalledAppRecord
    let autoRenewalGlobalEnabled: Bool
    let isBusy: Bool
    let bundledDef: BundledAppDef?
    let onReinstallBundled: (() -> Void)?
    let onRefresh: () -> Void
    let onToggleAutoRenew: (Bool) -> Void
    let onAttachSelfIpa: () -> Void
    let onRemove: (() -> Void)?

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private var expiryTone: Color {
        if app.isExpired() { return ALColor.danger }
        if app.remainingDays() <= 2 { return ALColor.attention }
        return ALColor.textSecondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ALSpacing.md) {
            headerLayout

            if app.isSelfApp && app.ipaLocalPath.isEmpty {
                Button {
                    onAttachSelfIpa()
                } label: {
                    Label("Adjuntar IPA (respaldo si caduca certificado)", systemImage: "doc.badge.plus")
                        .font(.caption.weight(.medium))
                        .frame(minHeight: ALSpacing.touchMin)
                }
                .buttonStyle(.bordered)
            }

            if let onReinstallBundled {
                Button {
                    onReinstallBundled()
                } label: {
                    Label("Reinstalar incluida (firma on-device)", systemImage: "arrow.down.app")
                        .font(.caption.weight(.medium))
                        .frame(minHeight: ALSpacing.touchMin)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)
            }

            Divider()

            Toggle(isOn: Binding(
                get: { app.autoRenewAuthorized },
                set: { onToggleAutoRenew($0) }
            )) {
                Text("Autorizar renovación automática")
                    .font(.subheadline)
            }

            VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                Text("Vence: \(Self.dateFormatter.string(from: app.expiresAt))")
                if let last = app.lastAttemptAt {
                    Text("Último intento: \(Self.dateFormatter.string(from: last)) — \(app.lastAttemptResult.displayLabel)")
                        .foregroundStyle(app.lastAttemptResult.isFailure ? ALColor.danger : ALColor.textSecondary)
                } else {
                    Text("Último intento: \(app.lastAttemptResult.displayLabel)")
                }
                if autoRenewalGlobalEnabled && app.autoRenewAuthorized, let next = app.nextCheckAt {
                    Text("Siguiente comprobación: \(Self.dateFormatter.string(from: next))")
                }
            }
            .font(.caption)
            .foregroundStyle(ALColor.textSecondary)
        }
        .padding(ALSpacing.lg)
        .background(ALColor.surface, in: ALShape.card)
    }

    @ViewBuilder
    private var headerLayout: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: ALSpacing.sm) {
                titleBlock
                actionButtons
            }
        } else {
            HStack(alignment: .top, spacing: ALSpacing.md) {
                Image(systemName: app.isSelfApp ? "arrow.triangle.2.circlepath.circle" : "app")
                    .font(.title3)
                    .foregroundStyle(ALColor.textPrimary)
                    .frame(width: ALSpacing.touchMin, height: ALSpacing.touchMin)
                    .background(ALColor.surfaceMuted, in: ALShape.control)
                    .accessibilityHidden(true)

                titleBlock
                Spacer(minLength: ALSpacing.xs)
                actionButtons
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: ALSpacing.xs) {
            HStack(spacing: ALSpacing.xs) {
                Text(app.appName)
                    .font(.headline)
                    .foregroundStyle(ALColor.textPrimary)
                ALTag(text: ExecutionModality.native.shortBadge)
                if app.isSelfApp {
                    ALTag(text: "Host")
                }
                if bundledDef != nil {
                    ALTag(text: "Incluida")
                }
            }
            Text("\(app.bundleId) · v\(app.version)")
                .font(.caption)
                .foregroundStyle(ALColor.textSecondary)
                .truncationMode(.middle)
            HStack(spacing: ALSpacing.xs) {
                Text(app.expiryLabel())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(expiryTone)
                if app.expiryIsFromProfile {
                    Text("· Perfil real")
                        .font(.caption)
                        .foregroundStyle(ALColor.textSecondary)
                }
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: ALSpacing.xs) {
            Button("Renovar") {
                onRefresh()
            }
            .buttonStyle(.bordered)
            .frame(minHeight: ALSpacing.touchMin)
            .disabled(isBusy)

            if let onRemove {
                Menu {
                    Button(role: .destructive) {
                        onRemove()
                    } label: {
                        Label("Quitar de la lista", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body)
                        .foregroundStyle(ALColor.textSecondary)
                        .frame(minWidth: ALSpacing.touchMin, minHeight: ALSpacing.touchMin)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Más opciones de \(app.appName)")
            }
        }
    }
}
