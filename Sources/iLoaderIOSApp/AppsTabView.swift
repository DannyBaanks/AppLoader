import SwiftUI
import UniformTypeIdentifiers
import iLoaderIOSCore

/// Qué apps mostrar: las instaladas en el iPhone, las que corren dentro de AppLoader, o todas.
private enum LibraryScope: String, CaseIterable, Identifiable {
    case all = "Todas"
    case native = "En tu iPhone"
    case container = "En AppLoader"

    var id: String { rawValue }
}

struct AppsTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    let switchToInstall: () -> Void

    @State private var scope: LibraryScope = .all
    @State private var showSelfIpaPicker = false
    @State private var showPairingPicker = false
    @State private var showAccountSheet = false
    @State private var selectedNativeForDetails: InstalledAppRecord?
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

    private var needsSetup: Bool {
        !vm.hasUsableLogin || vm.pairingSummary == nil
    }

    private var showsScopePicker: Bool {
        vm.isContainerRuntimeCompiled || !vm.containerApps.isEmpty
    }

    private var isCompletelyEmpty: Bool {
        vm.installedApps.isEmpty && vm.containerApps.isEmpty
    }

    private var nativeAppsExpiringSoon: [InstalledAppRecord] {
        let now = Date()
        let threshold = vm.renewalSettings.thresholdHours.timeInterval
        return vm.installedApps.filter { $0.expiresAt.timeIntervalSince(now) <= threshold }
    }

    private var visibleNativeApps: [InstalledAppRecord] {
        scope == .container ? [] : vm.installedApps
    }

    private var visibleContainerApps: [ContainerAppRecord] {
        scope == .native ? [] : vm.containerApps
    }

    var body: some View {
        NavigationStack {
            // `List` y no `ScrollView`: el deslizar para eliminar (y su acción en VoiceOver) es el del sistema.
            List {
                if needsSetup {
                    looseSection { setupCard }
                }

                if !nativeAppsExpiringSoon.isEmpty {
                    looseSection { expiringBanner }
                }

                if isCompletelyEmpty {
                    looseSection { emptyState }
                } else {
                    if showsScopePicker {
                        looseSection {
                            Picker("Mostrar", selection: $scope) {
                                ForEach(LibraryScope.allCases) { item in
                                    Text(item.rawValue).tag(item)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                    }

                    if !visibleNativeApps.isEmpty {
                        Section("En tu iPhone") {
                            ForEach(visibleNativeApps) { app in
                                NativeAppRow(
                                    app: app,
                                    ipaPath: vm.existingIPA(app.ipaLocalPath),
                                    threshold: vm.renewalSettings.thresholdHours.timeInterval,
                                    isBusy: vm.isBusy,
                                    onOpenDetails: { selectedNativeForDetails = app },
                                    onRenew: { vm.refreshInstalledApp(app) }
                                )
                                .appRowInsets()
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    if !app.isSelfApp {
                                        swipeButton("Quitar") { nativePendingRemove = app }
                                    }
                                }
                            }
                        }
                    }

                    if !visibleContainerApps.isEmpty {
                        Section("Dentro de AppLoader") {
                            ForEach(visibleContainerApps) { app in
                                ContainerAppRow(
                                    app: app,
                                    bundleURL: vm.containerBundleURL(for: app),
                                    activeCertSerial: vm.lastKnownCertSerial,
                                    isBusy: vm.isBusy,
                                    canLaunch: vm.liveProcessBundleId != nil,
                                    isOpen: vm.guestPID(for: app) != nil,
                                    onOpenDetails: { selectedContainerForDetails = app },
                                    onLaunch: { vm.launchContainerApp(app) },
                                    onResign: { vm.resignContainerApp(app) }
                                )
                                .appRowInsets()
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    swipeButton("Eliminar") { containerPendingDelete = app }
                                        .disabled(vm.isBusy)
                                }
                            }
                        }
                    }

                    looseSection {
                        if visibleNativeApps.isEmpty && visibleContainerApps.isEmpty {
                            Text(scope == .container
                                 ? "Aún no tienes apps dentro de AppLoader. En Instalar elige «Abrir dentro de AppLoader»."
                                 : "Aún no tienes apps instaladas en tu iPhone.")
                                .font(.subheadline)
                                .foregroundStyle(ALColor.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .multilineTextAlignment(.center)
                        } else {
                            Text("Toca una app para ver sus opciones o deslízala a la izquierda para quitarla.")
                                .font(.footnote)
                                .foregroundStyle(ALColor.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .multilineTextAlignment(.center)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .compactSectionSpacing()
            .scrollContentBackground(.hidden)
            .background(ALColor.canvas)
            .navigationTitle("Apps")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            switchToInstall()
                        } label: {
                            Label("Instalar un .ipa", systemImage: "plus")
                        }
                        Button {
                            vm.renewAllNow()
                        } label: {
                            Label("Renovar todas ahora", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(vm.installedApps.isEmpty || vm.isBusy)
                    } label: {
                        Image(systemName: "plus")
                            .frame(minWidth: ALSpacing.touchMin, minHeight: ALSpacing.touchMin)
                    } primaryAction: {
                        switchToInstall()
                    }
                    .accessibilityLabel("Instalar un .ipa")
                }
            }
            .onAppear {
                vm.refreshLiveProcessDetection()
            }
            .onChange(of: vm.loginInfo) { info in
                if info != nil {
                    showAccountSheet = false
                }
            }
            .sheet(isPresented: $showAccountSheet) {
                NavigationStack {
                    AccountSettingsView()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cerrar") { showAccountSheet = false }
                            }
                        }
                }
                .environmentObject(vm)
            }
            .sheet(item: $selectedNativeForDetails) { app in
                let current = vm.installedApps.first(where: { $0.bundleId == app.bundleId }) ?? app
                let bundledDef = BundledAppCatalog.def(forRecord: current)
                NativeAppDetailSheet(
                    app: current,
                    autoRenewalGlobalEnabled: vm.renewalSettings.enabled,
                    isBusy: vm.isBusy,
                    bundledDef: bundledDef,
                    onRenew: { vm.refreshInstalledApp(current) },
                    onToggleAutoRenew: { authorized in
                        vm.setAppAutoRenewAuthorized(bundleId: current.bundleId, authorized: authorized)
                    },
                    onAttachSelfIpa: {
                        selectedNativeForDetails = nil
                        showSelfIpaPicker = true
                    },
                    onReinstallBundled: bundledDef == nil ? nil : {
                        if let def = bundledDef {
                            Task { await vm.installBundledApp(def, interactive2FA: true) }
                        }
                    },
                    onRemove: current.isSelfApp ? nil : {
                        selectedNativeForDetails = nil
                        nativePendingRemove = current
                    }
                )
            }
            .sheet(item: $selectedContainerForDetails) { app in
                ContainerAppDetailSheet(
                    app: vm.containerApps.first(where: { $0.bundleFolderName == app.bundleFolderName }) ?? app,
                    bundleURL: vm.containerBundleURL(for: app),
                    activeCertSerial: vm.lastKnownCertSerial,
                    backupURL: vm.lastExportedContainerBackupURL,
                    isBusy: vm.isBusy,
                    canLaunch: vm.liveProcessBundleId != nil,
                    pid: vm.guestPID(for: app),
                    opensInCompanion: vm.isCompanionInstalled,
                    onCloseGuest: { vm.closeGuest(app) },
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
                "Eliminar \(containerPendingDelete?.appName ?? "app")",
                isPresented: Binding(
                    get: { containerPendingDelete != nil },
                    set: { if !$0 { containerPendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = containerPendingDelete {
                    Button("Eliminar app y sus datos", role: .destructive) {
                        vm.deleteContainerApp(target, deleteData: true)
                        containerPendingDelete = nil
                    }
                    Button("Eliminar app y conservar datos") {
                        vm.deleteContainerApp(target, deleteData: false)
                        containerPendingDelete = nil
                    }
                }
                Button("Cancelar", role: .cancel) {
                    containerPendingDelete = nil
                }
            } message: {
                Text("Si conservas los datos, puedes volver a importarla después sin perderlos.")
            }
            .confirmationDialog(
                "Quitar \(nativePendingRemove?.appName ?? "app") de la lista",
                isPresented: Binding(
                    get: { nativePendingRemove != nil },
                    set: { if !$0 { nativePendingRemove = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = nativePendingRemove {
                    Button("Quitar de la lista", role: .destructive) {
                        vm.removeInstalledRecord(target)
                        nativePendingRemove = nil
                    }
                }
                Button("Cancelar", role: .cancel) {
                    nativePendingRemove = nil
                }
            } message: {
                Text("Solo deja de aparecer en AppLoader; no la desinstala de tu iPhone.")
            }
            // SwiftUI solo atiende un `.fileImporter` por vista: si se encadenan, el último anula a
            // los demás y sus botones no hacen nada. Cada selector va en su propia vista de fondo.
            .background {
                Color.clear.pairingFileImporter(isPresented: $showPairingPicker)
            }
            .background {
                Color.clear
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
            }
            .background {
                Color.clear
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

    // MARK: - Primeros pasos

    private var setupCard: some View {
        let loginDone = vm.hasUsableLogin
        let pairingDone = vm.pairingSummary != nil
        let vpnDone = vm.deviceProbe != nil
        let doneCount = [loginDone, pairingDone, vpnDone].filter { $0 }.count
        let firstPending: Int = !loginDone ? 0 : (!pairingDone ? 1 : 2)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Prepara AppLoader")
                    .font(.headline)
                Spacer()
                Text("\(doneCount) de 3")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(ALColor.textSecondary)
            }
            .padding(.bottom, ALSpacing.md)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            Divider()
            SetupStepRow(
                title: "Inicia sesión con tu Apple ID",
                subtitle: vm.loginEmail ?? "Para firmar e instalar apps",
                isDone: loginDone,
                actionTitle: "Iniciar",
                isPrimary: firstPending == 0,
                isEnabled: !vm.isBusy,
                action: { showAccountSheet = true }
            )
            Divider()
            SetupStepRow(
                title: "Agrega el emparejamiento",
                subtitle: pairingDone ? "Listo" : "Un archivo que generas una vez desde tu PC",
                isDone: pairingDone,
                actionTitle: "Agregar",
                isPrimary: firstPending == 1,
                isEnabled: !vm.isBusy,
                action: { showPairingPicker = true }
            )
            Divider()
            SetupStepRow(
                title: "Conecta la VPN local",
                subtitle: vpnDone ? "Conectada" : "Abre LocalDevVPN, actívala y vuelve",
                isDone: vpnDone,
                actionTitle: "Probar",
                isPrimary: firstPending == 2 && pairingDone,
                isEnabled: pairingDone && !vm.isBusy,
                action: { vm.probeDevice() }
            )
        }
        .padding(ALSpacing.lg)
        .background(ALColor.surface, in: ALShape.card)
    }

    // MARK: - Aviso de vencimiento (solo aparece si hace falta)

    private var expiringBanner: some View {
        let count = nativeAppsExpiringSoon.count
        let anyExpired = nativeAppsExpiringSoon.contains { $0.isExpired() }
        let text: String = {
            if anyExpired {
                return count == 1 ? "1 app ya venció" : "\(count) apps vencidas o por vencer"
            }
            return count == 1 ? "1 app vence pronto" : "\(count) apps vencen pronto"
        }()

        return HStack(spacing: ALSpacing.sm) {
            Circle()
                .fill(anyExpired ? ALColor.danger : ALColor.attention)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline.weight(.medium))
            Spacer(minLength: ALSpacing.sm)
            Button("Renovar") {
                vm.renewAllNow()
            }
            .buttonStyle(.borderless)
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: ALSpacing.touchMin)
            .disabled(vm.isBusy)
        }
        .padding(.horizontal, ALSpacing.lg)
        .padding(.vertical, ALSpacing.xs)
        .background(ALColor.surface, in: ALShape.card)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Biblioteca vacía

    private var emptyState: some View {
        VStack(spacing: ALSpacing.sm) {
            Text("Aún no tienes apps")
                .font(.title3.weight(.semibold))
            Text("Elige un archivo .ipa para instalarlo en tu iPhone o abrirlo dentro de AppLoader.")
                .font(.subheadline)
                .foregroundStyle(ALColor.textSecondary)
                .multilineTextAlignment(.center)
            Button {
                switchToInstall()
            } label: {
                Text("Elegir archivo .ipa")
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, ALSpacing.lg)
                    .frame(minHeight: ALSpacing.touchMin)
            }
            .buttonStyle(.bordered)
            .padding(.top, ALSpacing.sm)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, ALSpacing.xl)
    }

    // MARK: - Secciones

    /// Contenido que trae su propia tarjeta (o ninguna), sin el fondo ni los márgenes de la lista.
    private func looseSection<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Section {
            content()
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }

    /// Sin `role: .destructive`: con él la lista esconde la fila antes de que confirmes.
    private func swipeButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: "trash")
        }
        .tint(ALColor.danger)
    }
}

private extension View {
    func appRowInsets() -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: ALSpacing.lg, bottom: 0, trailing: ALSpacing.lg))
    }

    @ViewBuilder
    func compactSectionSpacing() -> some View {
        if #available(iOS 17.0, *) {
            listSectionSpacing(ALSpacing.lg)
        } else {
            self
        }
    }
}

// MARK: - Paso de Primeros pasos

private struct SetupStepRow: View {
    let title: String
    let subtitle: String
    let isDone: Bool
    let actionTitle: String
    let isPrimary: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: ALSpacing.md) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isDone ? ALColor.accent : ALColor.textSecondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isDone ? ALColor.textSecondary : ALColor.textPrimary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(ALColor.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: ALSpacing.sm)

            if !isDone {
                if isPrimary {
                    Button(actionTitle, action: action)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .disabled(!isEnabled)
                } else {
                    Button(actionTitle, action: action)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .disabled(!isEnabled)
                }
            }
        }
        .padding(.vertical, ALSpacing.md)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(isDone ? "Hecho" : "Pendiente"))
    }
}

// MARK: - Filas compactas

private func friendlyRemaining(_ expiresAt: Date, now: Date = Date()) -> String {
    let secs = expiresAt.timeIntervalSince(now)
    if secs <= 0 { return "Venció" }
    let hours = Int(secs / 3600)
    if hours < 24 { return "Vence en \(max(1, hours)) h" }
    let days = Int(ceil(secs / 86400.0))
    return days == 1 ? "Vence en 1 día" : "Vence en \(days) días"
}

private struct NativeAppRow: View {
    let app: InstalledAppRecord
    let ipaPath: String?
    let threshold: TimeInterval
    let isBusy: Bool
    let onOpenDetails: () -> Void
    let onRenew: () -> Void

    private var subtitle: String {
        if app.lastAttemptResult.isFailure { return "No se pudo renovar" }
        return friendlyRemaining(app.expiresAt)
    }

    private var subtitleColor: Color {
        if app.isExpired() || app.lastAttemptResult.isFailure { return ALColor.danger }
        if app.expiresAt.timeIntervalSinceNow <= threshold { return ALColor.attention }
        return ALColor.textSecondary
    }

    var body: some View {
        HStack(spacing: ALSpacing.md) {
            Button(action: onOpenDetails) {
                HStack(spacing: ALSpacing.md) {
                    AppIconView(name: app.appName, bundleId: app.bundleId, ipaPath: ipaPath, size: 48)
                    VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                        Text(app.appName)
                            .font(.body.weight(.medium))
                            .foregroundStyle(ALColor.textPrimary)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(subtitleColor)
                    }
                    Spacer(minLength: ALSpacing.xs)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Ver detalles")

            Button("Renovar", action: onRenew)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .disabled(isBusy)
                .accessibilityLabel("Renovar \(app.appName)")
        }
        .padding(.vertical, ALSpacing.md)
    }
}

private struct ContainerAppRow: View {
    let app: ContainerAppRecord
    let bundleURL: URL
    let activeCertSerial: String?
    let isBusy: Bool
    let canLaunch: Bool
    let isOpen: Bool
    let onOpenDetails: () -> Void
    let onLaunch: () -> Void
    let onResign: () -> Void

    private var needsResign: Bool {
        app.needsResign(activeCertSerial: activeCertSerial)
    }

    private var subtitle: String {
        if app.status.isError { return "No se pudo preparar" }
        if needsResign { return "Hay que volver a firmarla" }
        return isOpen ? "Abierta" : "Lista para abrir"
    }

    private var subtitleColor: Color {
        if app.status.isError { return ALColor.danger }
        if needsResign { return ALColor.attention }
        return ALColor.textSecondary
    }

    var body: some View {
        HStack(spacing: ALSpacing.md) {
            Button(action: onOpenDetails) {
                HStack(spacing: ALSpacing.md) {
                    GuestIconView(app: app, bundleURL: bundleURL, size: 48)
                        .overlay(alignment: .bottomTrailing) {
                            if isOpen {
                                Circle()
                                    .fill(ALColor.ok)
                                    .frame(width: 12, height: 12)
                                    .overlay(Circle().strokeBorder(ALColor.surface, lineWidth: 2))
                                    .offset(x: 3, y: 3)
                            }
                        }
                    VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                        Text(app.appName)
                            .font(.body.weight(.medium))
                            .foregroundStyle(ALColor.textPrimary)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(subtitleColor)
                    }
                    Spacer(minLength: ALSpacing.xs)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Ver detalles y añadir a Inicio")
            .contextMenu {
                Button(action: onOpenDetails) {
                    Label("Opciones de Inicio", systemImage: "plus.app")
                }
            }

            if needsResign {
                Button("Firmar", action: onResign)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .disabled(isBusy)
                    .accessibilityLabel("Volver a firmar \(app.appName)")
            } else {
                Button("Abrir", action: onLaunch)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .disabled(isBusy || !canLaunch)
                    .accessibilityLabel("Abrir \(app.appName)")
            }
        }
        .padding(.vertical, ALSpacing.md)
    }
}

// MARK: - Detalles de una app del iPhone

private struct NativeAppDetailSheet: View {
    let app: InstalledAppRecord
    let autoRenewalGlobalEnabled: Bool
    let isBusy: Bool
    let bundledDef: BundledAppDef?
    let onRenew: () -> Void
    let onToggleAutoRenew: (Bool) -> Void
    let onAttachSelfIpa: () -> Void
    let onReinstallBundled: (() -> Void)?
    let onRemove: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    private var lastAttemptText: String {
        switch app.lastAttemptResult {
        case .never: return "Todavía no"
        case .succeeded: return "Renovada"
        case .failed(let reason): return "Falló: \(reason)"
        case .skipped(let reason): return "Se omitió: \(reason)"
        case .pendingSelfVerification: return "Comprobando tras reiniciar…"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Vence", value: Self.dateFormatter.string(from: app.expiresAt))
                    Button {
                        onRenew()
                    } label: {
                        Label("Renovar ahora", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(isBusy)
                }

                Section {
                    Toggle(
                        "Renovar esta app automáticamente",
                        isOn: Binding(
                            get: { app.autoRenewAuthorized },
                            set: { onToggleAutoRenew($0) }
                        )
                    )
                    LabeledContent("Último intento", value: lastAttemptText)
                        .foregroundStyle(app.lastAttemptResult.isFailure ? ALColor.danger : ALColor.textPrimary)
                    if autoRenewalGlobalEnabled && app.autoRenewAuthorized, let next = app.nextCheckAt {
                        LabeledContent("Siguiente revisión", value: Self.dateFormatter.string(from: next))
                    }
                } footer: {
                    if !autoRenewalGlobalEnabled {
                        Text("Para que funcione, activa también la renovación automática en Ajustes.")
                    }
                }

                if app.isSelfApp {
                    Section {
                        Button {
                            onAttachSelfIpa()
                        } label: {
                            Label("Actualizar AppLoader con un .ipa", systemImage: "arrow.up.doc")
                        }
                    } footer: {
                        Text("Si coincide, se guarda como respaldo. Si cambia, podrás instalarlo y verificarlo al volver a abrir AppLoader.")
                    }
                }

                if let onReinstallBundled {
                    Section {
                        Button {
                            onReinstallBundled()
                        } label: {
                            Label("Reinstalar", systemImage: "arrow.down.app")
                        }
                        .disabled(isBusy)
                    } footer: {
                        Text("Viene incluida en AppLoader y se puede reinstalar sin la PC.")
                    }
                }

                Section("Detalles técnicos") {
                    LabeledContent("Bundle ID", value: app.bundleId)
                        .font(.caption)
                    LabeledContent("Versión", value: app.version)
                    if app.isSelfApp, let hash = Bundle.main.object(forInfoDictionaryKey: "AppLoaderPayloadSHA256") as? String {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("SHA-256 del contenido antes de firmar")
                            Text(hash).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    LabeledContent("Firmada", value: Self.dateFormatter.string(from: app.signedAt))
                    LabeledContent("Vencimiento leído del perfil", value: app.expiryIsFromProfile ? "Sí" : "Estimado")
                }

                if let onRemove {
                    Section {
                        Button(role: .destructive) {
                            onRemove()
                        } label: {
                            Text("Quitar de la lista")
                        }
                    }
                }
            }
            .navigationTitle(app.appName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Detalles de una app dentro de AppLoader

private struct ContainerAppDetailSheet: View {
    let app: ContainerAppRecord
    let bundleURL: URL
    let activeCertSerial: String?
    let backupURL: URL?
    let isBusy: Bool
    let canLaunch: Bool
    let pid: Int?
    let opensInCompanion: Bool
    let onCloseGuest: () -> Void
    let onLaunch: () -> Void
    let onResign: () -> Void
    let onUpdateIpa: () -> Void
    let onBackupData: () -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var showGuide = false
    @State private var showShare = false
    @State private var addAfterSharing = false
    @State private var profileURL: URL?
    @State private var profileData: Data?
    @State private var shortcutError: String?

    private func prepareShortcut() {
        guard let id = UUID(uuidString: app.dataUUID) else { return }
        do {
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("Inicio-" + id.uuidString + ".mobileconfig")
            let png = GuestIcon.homeScreenPNG(for: app, in: bundleURL)
            let profile = try GuestShortcut.profile(
                id: id, name: app.appName, icon: png,
                link: opensInCompanion ? Companion.url(for: id) : nil)
            try profile.write(to: file, options: .atomic)
            profileURL = file
            profileData = profile
        } catch { shortcutError = error.localizedDescription }
    }

    private var needsResign: Bool {
        app.needsResign(activeCertSerial: activeCertSerial)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onLaunch()
                    } label: {
                        Label("Abrir", systemImage: "play.fill")
                    }
                    .disabled(isBusy || !canLaunch || needsResign)

                    if pid != nil {
                        Button(role: .destructive, action: onCloseGuest) {
                            Label("Cerrar", systemImage: "xmark.circle")
                        }
                    }

                    Button {
                        onResign()
                    } label: {
                        Label("Volver a firmar", systemImage: "signature")
                    }
                    .disabled(isBusy)

                    Button {
                        onUpdateIpa()
                    } label: {
                        Label("Actualizar con otro .ipa", systemImage: "arrow.up.doc")
                    }
                    .disabled(isBusy)
                } footer: {
                    Text("Volver a firmar y actualizar conservan sus datos.")
                }

                Section {
                    if let profileURL {
                        if let id = UUID(uuidString: app.dataUUID) {
                            Button { showShare = true } label: {
                                Label("Compartir", systemImage: "square.and.arrow.up")
                            }
                            .sheet(isPresented: $showShare, onDismiss: {
                                if addAfterSharing { showGuide = true }
                                addAfterSharing = false
                            }) {
                                GuestShareSheet(link: GuestShortcut.url(for: id)) { add in
                                    addAfterSharing = add
                                    showShare = false
                                }
                            }
                        }
                        Button {
                            showGuide = true
                        } label: {
                            Label("Agregar a Inicio", systemImage: "plus.square.on.square")
                        }
                        ShareLink(item: profileURL) {
                            Label("Exportar perfil (.mobileconfig)", systemImage: "square.and.arrow.up")
                        }
                    } else if let shortcutError {
                        Text(shortcutError)
                    }
                    if let id = UUID(uuidString: app.dataUUID) {
                        Button("Copiar enlace para Atajos") {
                            UIPasteboard.general.string = GuestShortcut.url(for: id).absoluteString
                        }
                    }
                } footer: {
                    Text(opensInCompanion
                         ? "Agregar a Inicio te guía paso a paso. El icono abre esta app en AppLoader 2, en una ventana aparte."
                         : "Agregar a Inicio te guía paso a paso. El icono abre esta app directo. Para que tenga una ventana aparte, crea antes AppLoader 2 en Ajustes.")
                }

                Section {
                    Button {
                        onBackupData()
                    } label: {
                        Label("Respaldar sus datos (.zip)", systemImage: "externaldrive.badge.plus")
                    }
                    .disabled(isBusy)

                    if let backupURL {
                        ShareLink(item: backupURL) {
                            Label("Compartir último respaldo", systemImage: "square.and.arrow.up")
                        }
                    }
                }

                if let err = app.lastError, !err.isEmpty {
                    Section("Último error") {
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(ALColor.danger)
                    }
                }

                if !app.compatibilityNotes.isEmpty {
                    Section("Límites conocidos") {
                        ForEach(app.compatibilityNotes, id: \.self) { note in
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(ALColor.textSecondary)
                        }
                    }
                }

                Section("Detalles técnicos") {
                    LabeledContent("Bundle ID", value: app.bundleId)
                        .font(.caption)
                    LabeledContent("Versión", value: app.version)
                    LabeledContent("Tamaño", value: app.formattedSize)
                    LabeledContent("Estado", value: app.status.displayLabel)
                        .font(.caption)
                    LabeledContent("Carpeta de datos", value: app.dataUUID)
                        .font(.caption)
                    LabeledContent("Proceso", value: pid.map { "PID \($0)" } ?? "Cerrada")
                    LabeledContent("Grupo de Keychain", value: "#\(app.keychainGroupId)")
                    LabeledContent("Team ID", value: app.signedTeamId ?? "—")
                    LabeledContent("Certificado", value: app.signedCertSerial ?? "Sin firma")
                        .font(.caption)
                    LabeledContent("Firma al día", value: needsResign ? "No" : "Sí")
                }

                Section {
                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Text("Eliminar")
                    }
                }
            }
            // En la `Section` estos modificadores se repiten en cada fila: salían varias hojas a la vez
            // y SwiftUI cerraba todas, también esta.
            .onAppear { prepareShortcut() }
            .fullScreenCover(isPresented: $showGuide) {
                if let profileData {
                    GuestShortcutGuide(app: app, bundleURL: bundleURL, profile: profileData)
                }
            }
            .navigationTitle(app.appName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                }
            }
        }
    }
}
