import Foundation
import CryptoKit
import SwiftUI
import UIKit
import iLoaderIOSCore

struct PendingTwoFactorPrompt: Identifiable {
    let id = UUID()
    let methodSummary: String
    let resolve: (String?) -> Void
}

@MainActor
final class AppViewModel: ObservableObject {
    @Published var coreVersion: String = "0.1.0"
    @Published var settings: SideloadSettings = SideloadSettings()
    @Published var renewalSettings: RenewalSettings = RenewalSettings()
    @Published var installedApps: [InstalledAppRecord] = []
    @Published var bundledApps: [BundledAppDef] = BundledAppCatalog.all
    @Published var containerApps: [ContainerAppRecord] = []
    @Published var pendingJournal: OperationJournalEntry?
    @Published var lastKnownCertSerial: String?
    @Published var hasKeychainCredentials: Bool = false

    /// La sesión vive solo en memoria; con la contraseña guardada se reabre sola al renovar o instalar.
    var hasUsableLogin: Bool { loginInfo != nil || hasKeychainCredentials }

    var loginEmail: String? {
        if let email = loginInfo?.email { return email }
        return hasKeychainCredentials && !settings.savedEmail.isEmpty ? settings.savedEmail : nil
    }

    @Published var loginInfo: LoginInfo?
    @Published var certificates: [CertInfo] = []
    @Published var appIdsPayload: AppIdsPayload?

    @Published var pairingPath: String?
    @Published var pairingSummary: PairingSummary?
    @Published var deviceProbe: DeviceProbeInfo?

    @Published var selectedIpaURL: URL?
    @Published var selectedIpaMeta: IpaMetadata?
    @Published var lastSignedIpaURL: URL?

    /// Nuestras apps publicadas en GitHub, por Bundle ID.
    @Published var catalog: [String: CatalogEntry] = [:]
    @Published var isCheckingCatalog = false
    @Published var catalogError: String?
    var catalogCheckedAt: Date?

    @Published var activeGuestSession: ActiveGuestLaunchSession?
    /// Apps contenidas con proceso vivo, estén o no en pantalla.
    @Published var guestProcesses = GuestProcessTable()
    let guestHost = GuestHost()
    /// Icono de Inicio tocado mientras AppLoader firmaba o instalaba; se abre al terminar.
    var pendingShortcut: URL?
    /// Se salió de una app abierta desde su icono de Inicio. Si AppLoader vuelve sin el enlace de un
    /// icono, es que se abrió AppLoader: toca mostrar la biblioteca y no esa app.
    private(set) var leftHomeIconGuest = false
    /// Descarga en curso que se puede cancelar.
    @Published var downloadTask: Task<Void, Never>?
    @Published var lastExportedContainerBackupURL: URL?
    @Published var jitlessDiagnostic: JITLessDiagnosticResult?
    @Published var securityAuditResult: LiveProcessSecurityAuditResult?
    @Published var liveProcessBundleId: String?

    @Published var isBusy: Bool = false {
        didSet {
            UIApplication.shared.isIdleTimerDisabled = isBusy
            if !isBusy, let url = pendingShortcut {
                pendingShortcut = nil
                Task { self.openGuestShortcut(url) }
            }
        }
    }
    @Published var progressValue: Float = 0
    @Published var progressStage: String = ""

    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var twoFactorPrompt: PendingTwoFactorPrompt?

    let store: AppLibraryStore
    let serializer = OperationSerializer()
    let baseDir: URL
    let ipasDir: URL
    private let signedDir: URL
    private let pairingDir: URL
    let lcHomeDir: URL
    let lcDocsDir: URL
    let lcAppsDir: URL
    let lcDataDir: URL
    let lcDiagnosticsDir: URL
    let lcBackupsDir: URL
    private var pendingSelfRenewal: SelfRenewalCheckpoint?
    private var hasCheckedForegroundOnThisActivation = false
    private var hasCheckedBundledRestoreOnThisActivation = false

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        // Private admin directory: NEVER bookmarked or exposed to LiveProcess guest extensions.
        self.baseDir = docs.appendingPathComponent("iLoaderIOS", isDirectory: true)
        self.ipasDir = baseDir.appendingPathComponent("IPAs", isDirectory: true)
        self.signedDir = baseDir.appendingPathComponent("Signed", isDirectory: true)
        self.pairingDir = baseDir.appendingPathComponent("Pairing", isDirectory: true)
        self.lcBackupsDir = baseDir.appendingPathComponent("ContainerBackups", isDirectory: true)
        self.store = AppLibraryStore(directory: baseDir)

        // Dedicated LiveContainer home directory (separate from Documents/iLoaderIOS admin data).
        // LCBootstrap resolves $LC_HOME_PATH/Documents/{Applications,Data/Application}.
        self.lcHomeDir = docs.appendingPathComponent("AppLoaderContainer", isDirectory: true)
        self.lcDocsDir = lcHomeDir.appendingPathComponent("Documents", isDirectory: true)
        self.lcAppsDir = lcDocsDir.appendingPathComponent("Applications", isDirectory: true)
        self.lcDataDir = lcDocsDir.appendingPathComponent("Data/Application", isDirectory: true)
        self.lcDiagnosticsDir = lcDocsDir.appendingPathComponent("Diagnostics", isDirectory: true)

        try? FileManager.default.createDirectory(at: ipasDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: signedDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: pairingDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: lcBackupsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: lcAppsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: lcDataDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: lcDiagnosticsDir, withIntermediateDirectories: true)

        let loaded = store.load()
        self.settings = loaded.settings
        self.renewalSettings = loaded.renewalSettings
        self.installedApps = loaded.installedApps
        self.containerApps = loaded.containerApps
        self.pairingPath = loaded.pairingFilePath
        self.pendingSelfRenewal = loaded.pendingSelfRenewal
        self.pendingJournal = loaded.pendingJournal
        self.lastKnownCertSerial = loaded.lastKnownCertSerial
        self.hasKeychainCredentials = KeychainStore.hasCredentials()
        self.liveProcessBundleId = ContainerHostBridge.liveProcessBundleId()

        let rustStorage = baseDir.appendingPathComponent("rust-storage", isDirectory: true)
        try? FileManager.default.createDirectory(at: rustStorage, withIntermediateDirectories: true)

        // initialize va primero y solo: si cualquier otra llamada falla antes, Rust usa
        // su storage de respaldo en /tmp y no ve rust-storage/ (ni shared_identity/).
        do {
            _ = try RustBridge.initialize(storageDir: rustStorage.path)
        } catch {
            self.errorMessage = ErrorTranslator.humanize(error.localizedDescription)
        }
        self.coreVersion = (try? RustBridge.version()) ?? self.coreVersion

        do {
            self.loginInfo = try RustBridge.loggedInAs()
            if let p = pairingPath, FileManager.default.fileExists(atPath: p) {
                self.pairingSummary = try? RustBridge.inspectPairing(path: p)
            }
        } catch {
            self.errorMessage = ErrorTranslator.humanize(error.localizedDescription)
        }

        syncSelfAppRecordAndVerifyCheckpoint()
        reconcileUpdateOnLaunch()
        reconcilePendingJournalOnLaunch()
        rescheduleAlertsAndBackground()
    }

    func persistState() {
        let state = AppLibraryState(
            settings: settings,
            renewalSettings: renewalSettings,
            installedApps: installedApps,
            containerApps: containerApps,
            pairingFilePath: pairingPath,
            pendingSelfRenewal: pendingSelfRenewal,
            pendingJournal: pendingJournal,
            lastKnownCertSerial: lastKnownCertSerial
        )
        try? store.save(state)
    }

    private func rescheduleAlertsAndBackground() {
        NotificationManager.rescheduleExpiryNotifications(
            apps: installedApps,
            settings: renewalSettings
        )
        BackgroundRenewalManager.shared.scheduleNextIfNeeded(
            apps: installedApps,
            settings: renewalSettings
        )
    }

    // MARK: - Self-app (iLoader) real provisioning profile + post-relaunch verification

    private func readCurrentSelfProvisioningProfile() -> ProvisioningProfileInfo? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") else {
            return nil
        }
        return ProvisioningParser.parse(fileURL: url)
    }

    func syncSelfAppRecordAndVerifyCheckpoint() {
        let selfBundleId = Bundle.main.bundleIdentifier ?? "dev.isyco.iloaderios"
        let selfVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
        let profile = readCurrentSelfProvisioningProfile()
        let now = Date()

        if let idx = installedApps.firstIndex(where: { $0.isSelfApp || $0.bundleId == selfBundleId }) {
            installedApps[idx].isSelfApp = true
            installedApps[idx].appName = "AppLoader"
            installedApps[idx].version = selfVersion
            if let profile {
                let mergedExpiry = RenewalPlanner.mergedSelfExpirationDate(
                    storedExpiresAt: installedApps[idx].expiresAt,
                    storedIsFromProfile: installedApps[idx].expiryIsFromProfile,
                    embeddedExpiresAt: profile.expirationDate
                )
                let adoptedEmbedded = mergedExpiry == profile.expirationDate
                installedApps[idx].expiresAt = mergedExpiry
                installedApps[idx].expiryIsFromProfile = true
                if adoptedEmbedded, let created = profile.creationDate {
                    installedApps[idx].signedAt = created
                }
            }
            installedApps[idx].nextCheckAt = RenewalPlanner.nextCheckDate(
                for: installedApps[idx],
                settings: renewalSettings,
                now: now
            )
        } else {
            var selfRec = InstalledAppRecord(
                bundleId: selfBundleId,
                appName: "AppLoader",
                version: selfVersion,
                ipaLocalPath: "",
                signedAt: profile?.creationDate ?? now,
                expiresAt: profile?.expirationDate,
                validityDays: 7,
                expiryIsFromProfile: profile != nil,
                increasedMemoryLimit: false,
                autoRenewAuthorized: false,
                isSelfApp: true
            )
            selfRec.nextCheckAt = RenewalPlanner.nextCheckDate(for: selfRec, settings: renewalSettings, now: now)
            installedApps.insert(selfRec, at: 0)
        }

        if let checkpoint = pendingSelfRenewal {
            let verification = RenewalPlanner.verifySelfRenewal(
                checkpoint: checkpoint,
                currentProfile: profile
            )
            if let idx = installedApps.firstIndex(where: { $0.isSelfApp || $0.bundleId == checkpoint.bundleId }) {
                installedApps[idx].lastAttemptAt = checkpoint.attemptedAt
                switch verification {
                case .confirmed(let newExpiry):
                    installedApps[idx].expiresAt = newExpiry
                    installedApps[idx].expiryIsFromProfile = true
                    installedApps[idx].lastAttemptResult = .succeeded
                    installedApps[idx].nextCheckAt = RenewalPlanner.nextCheckDate(
                        for: installedApps[idx],
                        settings: renewalSettings,
                        now: now
                    )
                    self.statusMessage = "AppLoader se renovó correctamente."
                    if renewalSettings.notificationsEnabled {
                        NotificationManager.notifySelfRenewalConfirmed(appName: "iLoader")
                    }
                case .unchanged:
                    let msg = "Tras reiniciar iLoader, la fecha del perfil no cambió; la autorrenovación no se completó."
                    installedApps[idx].lastAttemptResult = .failed(msg)
                    if renewalSettings.notificationsEnabled {
                        NotificationManager.notifyRenewalFailure(appName: "iLoader", reason: msg)
                    }
                case .profileUnreadable:
                    let msg = "No se pudo leer embedded.mobileprovision tras reiniciar iLoader para verificar la autorrenovación."
                    installedApps[idx].lastAttemptResult = .failed(msg)
                }
            }
            self.pendingSelfRenewal = nil
        }

        persistState()
    }

    // MARK: - Actualización de AppLoader desde un IPA elegido por el usuario

    @Published var proposedUpdate: SelfUpdate?

    private struct UpdateState: Codable {
        var installed: SelfUpdate?
        var pending: SelfUpdate?
        var previousBundlePath: String?
    }

    private var updateFile: URL { baseDir.appendingPathComponent("self-update.json") }

    private var runningPayload: String {
        Bundle.main.object(forInfoDictionaryKey: "AppLoaderPayloadSHA256") as? String ?? ""
    }

    private func readUpdateState() throws -> UpdateState {
        guard FileManager.default.fileExists(atPath: updateFile.path) else { return UpdateState() }
        return try JSONDecoder().decode(UpdateState.self, from: Data(contentsOf: updateFile))
    }

    private func writeUpdateState(_ state: UpdateState) throws {
        try JSONEncoder().encode(state).write(to: updateFile, options: .atomic)
    }

    private func archiveURL(_ update: SelfUpdate) -> URL {
        ipasDir.appendingPathComponent("AppLoader-" + update.archive + ".ipa")
    }

    private func checkedUpdate(_ url: URL) throws -> SelfUpdate {
        let meta = try RustBridge.inspectIPA(path: url.path)
        let report = IpaCompatibilityReport.evaluate(meta: meta, deviceIOSVersion: UIDevice.current.systemVersion)
        guard report.native.supported else {
            throw CoreError.validation(report.native.blockingReason ?? "IPA incompatible.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return try SelfUpdate(meta: meta, sha256: digest)
    }

    func attachSelfIPA(from pickedURL: URL) {
        let access = pickedURL.startAccessingSecurityScopedResource()
        defer { if access { pickedURL.stopAccessingSecurityScopedResource() } }
        do {
            let update = try checkedUpdate(pickedURL)
            var state = try readUpdateState()
            guard state.pending == nil else { throw CoreError.validation("Vuelve a abrir AppLoader para verificar la actualización.") }
            let dest = archiveURL(update)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.copyItem(at: pickedURL, to: dest)
            }
            guard try checkedUpdate(dest) == update else { throw CoreError.validation("La copia del IPA no coincide con el archivo elegido.") }
            if update.matchesInstalled(payload: runningPayload, receipt: state.installed) {
                state.installed = update
                try writeUpdateState(state)
                if let idx = installedApps.firstIndex(where: { $0.isSelfApp }) {
                    installedApps[idx].ipaLocalPath = dest.path
                    persistState()
                }
                statusMessage = "Ya tienes esta compilación. IPA guardado. Usa Renovar para actualizar el perfil."
            } else {
                proposedUpdate = update
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func installSelfUpdate(_ update: SelfUpdate) {
        guard let host = installedApps.first(where: { $0.isSelfApp }), !isBusy else { return }
        Task {
            let result = await performSerializedInstallOrRenewal(
                ipaPath: archiveURL(update).path, bundleIdHint: host.bundleId,
                appNameHint: "AppLoader", versionHint: update.version, increasedMemoryLimit: false,
                isRenewal: false, isSelfApp: true, allowInteractive2FA: true, update: update
            )
            switch result {
            case .success: statusMessage = "Vuelve a abrir AppLoader para verificar la actualización."
            case .failure(let reason): errorMessage = reason
            }
        }
    }

    private func checkpointUpdate(_ update: SelfUpdate) throws {
        var state = try readUpdateState()
        guard state.pending == nil, !update.matchesInstalled(payload: runningPayload, receipt: state.installed),
              try checkedUpdate(archiveURL(update)) == update else {
            throw CoreError.validation("El IPA cambió o ya está instalado. Vuelve a seleccionarlo.")
        }
        state.previousBundlePath = Bundle.main.bundlePath
        state.pending = update
        try writeUpdateState(state)
    }

    /// Solo al iniciar el proceso. Volver de Archivos o de la VPN no confirma nada.
    private func reconcileUpdateOnLaunch() {
        do {
            var state = try readUpdateState()
            guard let idx = installedApps.firstIndex(where: { $0.isSelfApp }) else { return }
            if let pending = state.pending {
                guard SelfUpdate.valid(pending.archive) else { throw CoreError.validation("Registro de actualización inválido.") }
                if pending.payload == runningPayload && state.previousBundlePath != Bundle.main.bundlePath {
                    state.installed = pending
                    installedApps[idx].ipaLocalPath = archiveURL(pending).path
                    installedApps[idx].lastAttemptResult = .succeeded
                    statusMessage = "AppLoader \(pending.version) actualizado y verificado."
                } else {
                    let reason = "No se pudo confirmar la actualización de AppLoader. Revisa el IPA y la conexión local."
                    installedApps[idx].lastAttemptResult = .failed(reason)
                    errorMessage = reason
                }
                state.pending = nil
                state.previousBundlePath = nil
                try writeUpdateState(state)
            }
            // Nunca reinstalar automáticamente un respaldo anterior tras actualizar desde la PC.
            if let installed = state.installed, installed.payload == runningPayload,
               SelfUpdate.valid(installed.archive), FileManager.default.fileExists(atPath: archiveURL(installed).path) {
                installedApps[idx].ipaLocalPath = archiveURL(installed).path
            } else {
                installedApps[idx].ipaLocalPath = ""
            }
            persistState()
        } catch { errorMessage = error.localizedDescription }
    }

    // MARK: - Renewal Settings & Consent

    func grantAutoRenewalConsent() {
        renewalSettings.enabled = true
        renewalSettings.consentGrantedAt = Date()
        for i in installedApps.indices {
            installedApps[i].nextCheckAt = RenewalPlanner.nextCheckDate(
                for: installedApps[i],
                settings: renewalSettings
            )
        }
        persistState()
        Task {
            _ = await NotificationManager.requestPermission()
            await MainActor.run {
                self.rescheduleAlertsAndBackground()
            }
        }
    }

    func disableAutoRenewal() {
        renewalSettings.enabled = false
        persistState()
        rescheduleAlertsAndBackground()
    }

    func updateThreshold(_ threshold: RenewalThresholdHours) {
        renewalSettings.thresholdHours = threshold
        for i in installedApps.indices {
            installedApps[i].nextCheckAt = RenewalPlanner.nextCheckDate(
                for: installedApps[i],
                settings: renewalSettings
            )
        }
        persistState()
        rescheduleAlertsAndBackground()
    }

    func updateNotificationsEnabled(_ enabled: Bool) {
        renewalSettings.notificationsEnabled = enabled
        persistState()
        Task {
            if enabled {
                _ = await NotificationManager.requestPermission()
            }
            await MainActor.run {
                self.rescheduleAlertsAndBackground()
            }
        }
    }

    func setAppAutoRenewAuthorized(bundleId: String, authorized: Bool) {
        guard let idx = installedApps.firstIndex(where: { $0.bundleId == bundleId }) else { return }
        installedApps[idx].autoRenewAuthorized = authorized
        installedApps[idx].nextCheckAt = RenewalPlanner.nextCheckDate(
            for: installedApps[idx],
            settings: renewalSettings
        )
        persistState()
        rescheduleAlertsAndBackground()
    }

    func clearKeychainCredentials() {
        KeychainStore.clear()
        self.hasKeychainCredentials = false
        self.statusMessage = "Contraseña guardada eliminada."
    }

    // MARK: - Foreground Check

    func onAppBecameActive() {
        forgetDeadGuests()
        syncSelfAppRecordAndVerifyCheckpoint()
        rescheduleAlertsAndBackground()
        ensureBundledAppsInstalled()
        refreshCatalogIfStale()
        guard renewalSettings.enabled, !hasCheckedForegroundOnThisActivation else { return }
        hasCheckedForegroundOnThisActivation = true
        let due = RenewalPlanner.dueApps(apps: installedApps, settings: renewalSettings)
        guard !due.isEmpty else { return }
        Task {
            _ = await self.runOpportunisticRenewal(triggerLabel: "Comprobación al abrir iLoader")
        }
    }

    func onAppMovedToBackground() {
        hasCheckedForegroundOnThisActivation = false
        hasCheckedBundledRestoreOnThisActivation = false
        rescheduleAlertsAndBackground()
        noteLeavingHomeIconGuest()
    }

    private func noteLeavingHomeIconGuest() {
        leftHomeIconGuest = activeGuestSession?.showsHostMenu == false && !ScreenLock.isLocked
        guard leftHomeIconGuest else { return }
        Task {
            // Con el botón lateral, iOS a veces anuncia el bloqueo un instante después.
            try? await Task.sleep(nanoseconds: 600_000_000)
            if ScreenLock.isLocked { leftHomeIconGuest = false }
        }
    }

    /// Las apps con icono propio no se quedan con AppLoader: siguen vivas, pero detrás.
    func showLibraryAfterHomeIconGuest() {
        guard leftHomeIconGuest else { return }
        leftHomeIconGuest = false
        guard activeGuestSession?.showsHostMenu == false else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { activeGuestSession = nil }
    }

    func didOpenHomeIcon() { leftHomeIconGuest = false }

    // MARK: - Pairing & Device Probe

    func importPairingFile(from pickedURL: URL) {
        let access = pickedURL.startAccessingSecurityScopedResource()
        defer { if access { pickedURL.stopAccessingSecurityScopedResource() } }

        do {
            let dest = pairingDir.appendingPathComponent("device.mobiledevicepairing")
            // Leer antes de escribir: AppLoader comparte sus documentos en Archivos, así que el elegido
            // puede ser el mismo archivo ya guardado y borrarlo primero lo perdería.
            let contents = try Data(contentsOf: pickedURL)
            try contents.write(to: dest, options: .atomic)
            let summary = try RustBridge.inspectPairing(path: dest.path)
            self.pairingPath = dest.path
            self.pairingSummary = summary
            self.deviceProbe = nil
            persistState()
            self.statusMessage = "Emparejamiento agregado."
        } catch {
            self.errorMessage = ErrorTranslator.humanize(error.localizedDescription)
        }
    }

    func probeDevice() {
        guard let pairingPath else {
            self.errorMessage = "Primero importa tu archivo .mobiledevicepairing en Ajustes."
            return
        }
        let hostIp: String
        do {
            hostIp = try Validators.validateHostIP(settings.hostIp)
            settings.hostIp = hostIp
            persistState()
        } catch {
            self.errorMessage = error.localizedDescription
            return
        }

        isBusy = true
        progressStage = "Conectando con tu iPhone (\(hostIp))…"
        progressValue = 0.25

        Task.detached { [pairingPath, hostIp] in
            let result = Result { try RustBridge.probeDevice(pairingPath: pairingPath, hostIp: hostIp) }
            await MainActor.run {
                self.isBusy = false
                self.progressValue = 0
                self.progressStage = ""
                switch result {
                case .success(let info):
                    self.deviceProbe = info
                    self.statusMessage = "Conectado a \(info.name) (iOS \(info.iosVersion))"
                case .failure(let err):
                    self.errorMessage = ErrorTranslator.humanize(err.localizedDescription)
                }
            }
        }
    }

    // MARK: - IPA Import & Account Auth

    func importIPA(from pickedURL: URL) {
        let access = pickedURL.startAccessingSecurityScopedResource()
        defer { if access { pickedURL.stopAccessingSecurityScopedResource() } }

        do {
            let source = try RustBridge.inspectIPA(path: pickedURL.path)
            if source.bundleId == SelfUpdate.bundleID || source.bundleId == Bundle.main.bundleIdentifier {
                selectedIpaMeta = nil
                selectedIpaURL = nil
                attachSelfIPA(from: pickedURL)
                return
            }
            let safeName = Validators.sanitizeFilename(pickedURL.lastPathComponent)
            let finalName = safeName.lowercased().hasSuffix(".ipa") ? safeName : "\(safeName).ipa"
            let dest = ipasDir.appendingPathComponent(finalName)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: pickedURL, to: dest)
            let meta = try RustBridge.inspectIPA(path: dest.path)
            self.selectedIpaURL = dest
            self.selectedIpaMeta = meta
            self.lastSignedIpaURL = nil
        } catch {
            self.errorMessage = ErrorTranslator.humanize(error.localizedDescription)
        }
    }

    // MARK: - Apps incluidas (bundled)

    /// Copia el IPA incluido desde el bundle de la app a `IPAs/`, para que el record
    /// pueda renovarlo después igual que una IPA importada a mano. Devuelve nil si el
    /// `.ipa` no viene en el bundle (variante compilada sin `bundledapps/`).
    private func stageBundledIPA(_ def: BundledAppDef) -> URL? {
        let src = Bundle.main.bundleURL.appendingPathComponent(def.ipaBundleFileName)
        guard FileManager.default.fileExists(atPath: src.path) else { return nil }
        let dest = ipasDir.appendingPathComponent(def.stagedIpaFileName)
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: src, to: dest)
            return dest
        } catch {
            self.errorMessage = ErrorTranslator.humanize(error.localizedDescription)
            return nil
        }
    }

    /// Revisión por activación: instala automáticamente las apps incluidas que falten
    /// en la biblioteca (p. ej. WDA borrada del teléfono). Silencioso si faltan
    /// pairing o sesión Apple ID; se intenta una vez por activación.
    func ensureBundledAppsInstalled() {
        guard settings.autoRestoreBundledApps,
              pairingPath != nil,
              loginInfo != nil || hasKeychainCredentials,
              !isBusy,
              !hasCheckedBundledRestoreOnThisActivation else { return }
        hasCheckedBundledRestoreOnThisActivation = true
        let missing = BundledAppCatalog.defsNeedingRestore(in: installedApps)
        guard !missing.isEmpty else { return }
        Task {
            for def in missing {
                await installBundledApp(def, interactive2FA: false)
            }
        }
    }

    /// Instala (o reinstala) una app incluida con el flujo nativo completo on-device:
    /// firma `isideload` + AFC + `installation_proxy`, misma identidad `{bundle}.{team}`
    /// que deja el daemon de la PC. Tras el éxito queda con renovación automática activa.
    func installBundledApp(_ def: BundledAppDef, interactive2FA: Bool) async {
        guard let staged = stageBundledIPA(def) else {
            self.errorMessage = "El IPA incluido \(def.ipaBundleFileName) no está en el bundle de AppLoader."
            return
        }
        let meta = try? RustBridge.inspectIPA(path: staged.path)
        let bundleId = meta?.bundleId ?? def.sourceBundleId
        let outcome = await performSerializedInstallOrRenewal(
            ipaPath: staged.path,
            bundleIdHint: bundleId,
            appNameHint: meta?.appName ?? def.displayName,
            versionHint: meta?.displayVersion ?? "1.0",
            increasedMemoryLimit: false,
            isRenewal: false,
            isSelfApp: false,
            allowInteractive2FA: interactive2FA
        )
        switch outcome {
        case .success(let name):
            // Las incluidas se firman solas: autoriza su renovación individual
            // (la primera instalación la crea con `autoRenewAuthorized` en false).
            self.setAppAutoRenewAuthorized(bundleId: bundleId, authorized: true)
            self.statusMessage = "\(name) instalada; se renovará sola."
        case .failure(let reason):
            self.errorMessage = "No se pudo restaurar \(def.displayName): \(reason)"
        }
    }

    func login(email rawEmail: String, password: String, saveToKeychain: Bool) {
        let email: String
        let anisette: String
        do {
            email = try Validators.validateEmail(rawEmail)
            anisette = try Validators.normalizeAnisetteURL(settings.anisetteUrl)
        } catch {
            self.errorMessage = error.localizedDescription
            return
        }
        guard !password.isEmpty else {
            self.errorMessage = "Introduce la contraseña de tu Apple ID."
            return
        }

        settings.anisetteUrl = anisette
        persistState()

        let autoRevoke = settings.autoRevokeMaxCerts
        isBusy = true
        progressValue = 0.2
        progressStage = "Iniciando sesión con tu Apple ID…"

        Task.detached { [weak self] in
            let result = Result {
                try RustBridge.login(
                    email: email,
                    password: password,
                    anisetteUrl: anisette,
                    autoRevokeMaxCerts: autoRevoke,
                    tfaHandler: { methodJson in
                        let sem = DispatchSemaphore(value: 0)
                        var enteredCode: String?
                        DispatchQueue.main.async { [weak self] in
                            self?.twoFactorPrompt = PendingTwoFactorPrompt(
                                methodSummary: methodJson
                            ) { code in
                                enteredCode = code
                                sem.signal()
                            }
                        }
                        sem.wait()
                        return enteredCode
                    }
                )
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isBusy = false
                self.progressValue = 0
                self.progressStage = ""
                switch result {
                case .success(let info):
                    self.loginInfo = info
                    self.settings.savedEmail = info.email
                    self.persistState()
                    if saveToKeychain {
                        _ = KeychainStore.save(email: email, password: password)
                        self.hasKeychainCredentials = KeychainStore.hasCredentials()
                    }
                    self.statusMessage = "Sesión iniciada como \(info.email)"
                    self.refreshDeveloperAssets()
                case .failure(let err):
                    self.errorMessage = err.localizedDescription
                }
            }
        }
    }

    func logout(clearKeychain: Bool = false) {
        do {
            try RustBridge.logout()
            self.loginInfo = nil
            self.certificates = []
            self.appIdsPayload = nil
            if clearKeychain {
                KeychainStore.clear()
                self.hasKeychainCredentials = false
            }
            self.statusMessage = "Sesión cerrada."
        } catch {
            self.errorMessage = ErrorTranslator.humanize(error.localizedDescription)
        }
    }

    func resetAnisette() {
        do {
            try RustBridge.resetAnisette()
            self.statusMessage = "Estado Anisette reiniciado."
        } catch {
            self.errorMessage = ErrorTranslator.humanize(error.localizedDescription)
        }
    }

    func refreshDeveloperAssets() {
        guard loginInfo != nil else { return }
        isBusy = true
        progressStage = "Consultando certificados y App IDs…"
        progressValue = 0.4

        Task.detached {
            let certsRes = Result { try RustBridge.listCertificates() }
            let appIdsRes = Result { try RustBridge.listAppIds() }
            await MainActor.run {
                self.isBusy = false
                self.progressValue = 0
                self.progressStage = ""
                if case .success(let certs) = certsRes {
                    self.certificates = certs
                }
                if case .success(let appIds) = appIdsRes {
                    self.appIdsPayload = appIds
                }
                if case .failure(let err) = certsRes {
                    self.errorMessage = ErrorTranslator.humanize(err.localizedDescription)
                } else if case .failure(let err) = appIdsRes {
                    self.errorMessage = ErrorTranslator.humanize(err.localizedDescription)
                }
                self.reconcileContainerCertificatesAsync()
            }
        }
    }

    func revokeCertificate(_ cert: CertInfo) {
        isBusy = true
        progressStage = "Revocando certificado…"
        progressValue = 0.5
        Task.detached { [serial = cert.serialNumber] in
            let res = Result { try RustBridge.revokeCertificate(serialNumber: serial) }
            await MainActor.run {
                self.isBusy = false
                self.progressValue = 0
                self.progressStage = ""
                switch res {
                case .success:
                    self.certificates.removeAll { $0.serialNumber == serial }
                    self.statusMessage = "Certificado revocado."
                    self.reconcileContainerCertificatesAsync()
                case .failure(let err):
                    self.errorMessage = ErrorTranslator.humanize(err.localizedDescription)
                }
            }
        }
    }

    func deleteAppId(_ item: AppIdItem) {
        isBusy = true
        progressStage = "Eliminando App ID \(item.name)…"
        progressValue = 0.5
        Task.detached { [id = item.appIdId] in
            let res = Result { try RustBridge.deleteAppId(appIdId: id) }
            await MainActor.run {
                self.isBusy = false
                self.progressValue = 0
                self.progressStage = ""
                switch res {
                case .success:
                    self.statusMessage = "App ID eliminado."
                    self.refreshDeveloperAssets()
                case .failure(let err):
                    self.errorMessage = ErrorTranslator.humanize(err.localizedDescription)
                }
            }
        }
    }

    // MARK: - Sign Only

    func signSelectedIPAOnly() {
        guard let ipaURL = selectedIpaURL, let meta = selectedIpaMeta else {
            self.errorMessage = "Selecciona un archivo .ipa primero."
            return
        }
        guard loginInfo != nil else {
            self.errorMessage = "Inicia sesión con tu Apple ID en la pestaña Cuenta."
            return
        }

        let safeBase = Validators.sanitizeFilename(meta.appName)
        let outURL = signedDir.appendingPathComponent("\(safeBase)-signed.ipa")
        let incMem = settings.increasedMemoryLimit

        Task {
            await serializer.runSerialized {
                await MainActor.run {
                    self.isBusy = true
                    self.progressValue = 0.05
                    self.progressStage = "Preparando firmado…"
                }
                let res: Result<SignResult, Error> = await Task.detached {
                    Result {
                        try RustBridge.signIPA(
                            ipaPath: ipaURL.path,
                            outIpaPath: outURL.path,
                            increasedMemoryLimit: incMem
                        ) { prog, stage in
                            DispatchQueue.main.async {
                                self.progressValue = prog
                                self.progressStage = stage
                            }
                        }
                    }
                }.value

                await MainActor.run {
                    self.isBusy = false
                    self.progressValue = 0
                    self.progressStage = ""
                    switch res {
                    case .success(let signed):
                        self.lastSignedIpaURL = URL(fileURLWithPath: signed.signedIpaPath)
                        self.statusMessage = "\(signed.appName) firmada. Ya puedes compartir el .ipa."
                    case .failure(let err):
                        self.errorMessage = ErrorTranslator.humanize(err.localizedDescription)
                    }
                }
            }
        }
    }

    // MARK: - Serialized Install & Renewal Core

    func installIPA(ipaPath: String, meta: IpaMetadata?, increasedMemoryLimit: Bool) {
        Task {
            let outcome = await self.performSerializedInstallOrRenewal(
                ipaPath: ipaPath,
                bundleIdHint: meta?.bundleId,
                appNameHint: meta?.appName,
                versionHint: meta?.displayVersion ?? "1.0",
                increasedMemoryLimit: increasedMemoryLimit,
                isRenewal: false,
                isSelfApp: false,
                allowInteractive2FA: true
            )
            await MainActor.run {
                switch outcome {
                case .success(let name):
                    self.statusMessage = "\(name) instalada en tu iPhone."
                case .failure(let msg):
                    self.errorMessage = msg
                }
            }
        }
    }

    func refreshInstalledApp(_ record: InstalledAppRecord) {
        Task {
            let outcome = await self.performSerializedInstallOrRenewal(
                ipaPath: record.ipaLocalPath,
                bundleIdHint: record.bundleId,
                appNameHint: record.appName,
                versionHint: record.version,
                increasedMemoryLimit: record.increasedMemoryLimit,
                isRenewal: true,
                isSelfApp: record.isSelfApp,
                allowInteractive2FA: true
            )
            await MainActor.run {
                switch outcome {
                case .success(let name):
                    self.statusMessage = "\(name) renovada."
                case .failure(let msg):
                    self.errorMessage = msg
                }
            }
        }
    }

    /// Botón «Renovar todas ahora»: renueva en serie todas las apps con IPA disponible,
    /// dejando el propio iLoader al final para no interrumpir el lote.
    /// Las apps incluidas que falten (p. ej. WDA borrada del teléfono) se restauran ANTES
    /// del lote: si no, solo se enteraban en la siguiente activación y el botón parecía
    /// renovar únicamente AppLoader.
    func renewAllNow() {
        let targets = RenewalPlanner.orderForExecution(installedApps)
        let missingBundled = settings.autoRestoreBundledApps
            ? BundledAppCatalog.defsNeedingRestore(in: installedApps)
            : []
        guard !targets.isEmpty || !missingBundled.isEmpty else {
            self.statusMessage = "No hay apps para renovar."
            return
        }

        Task {
            var succeeded = 0
            var failedMessages: [String] = []

            for def in missingBundled {
                await self.installBundledApp(def, interactive2FA: true)
            }

            for app in targets {
                // Una incluida se renueva desde su IPA dentro de AppLoader si la copia
                // de trabajo ya no existe.
                var ipaPath = app.ipaLocalPath
                if let def = BundledAppCatalog.def(forRecord: app),
                   !FileManager.default.fileExists(atPath: ipaPath),
                   let staged = self.stageBundledIPA(def) {
                    ipaPath = staged.path
                }
                let res = await self.performSerializedInstallOrRenewal(
                    ipaPath: ipaPath,
                    bundleIdHint: app.bundleId,
                    appNameHint: app.appName,
                    versionHint: app.version,
                    increasedMemoryLimit: app.increasedMemoryLimit,
                    isRenewal: true,
                    isSelfApp: app.isSelfApp,
                    allowInteractive2FA: true
                )
                switch res {
                case .success:
                    succeeded += 1
                case .failure(let reason):
                    failedMessages.append("\(app.appName): \(reason)")
                }
            }

            await MainActor.run {
                if failedMessages.isEmpty {
                    self.statusMessage = "Se renovaron \(succeeded) de \(targets.count) apps."
                } else {
                    self.errorMessage = "Renovadas \(succeeded)/\(targets.count).\n" + failedMessages.joined(separator: "\n")
                }
            }
        }
    }

    /// Renovación oportunista (al abrir iLoader o desde `BGTaskScheduler`).
    /// Nunca afirma éxito si falta pairing, VPN, conectividad o autenticación.
    @discardableResult
    func runOpportunisticRenewal(triggerLabel: String) async -> Bool {
        let due = RenewalPlanner.dueApps(apps: installedApps, settings: renewalSettings)
        guard !due.isEmpty else { return true }

        var allSucceeded = true
        for app in due {
            if Task.isCancelled { return false }
            let res = await performSerializedInstallOrRenewal(
                ipaPath: app.ipaLocalPath,
                bundleIdHint: app.bundleId,
                appNameHint: app.appName,
                versionHint: app.version,
                increasedMemoryLimit: app.increasedMemoryLimit,
                isRenewal: true,
                isSelfApp: app.isSelfApp,
                allowInteractive2FA: false
            )
            if case .failure(let reason) = res {
                allSucceeded = false
                if renewalSettings.notificationsEnabled {
                    NotificationManager.notifyRenewalFailure(
                        appName: app.appName,
                        reason: "\(triggerLabel): \(reason)"
                    )
                }
            }
        }
        return allSucceeded
    }

    private enum OperationOutcome {
        case success(String)
        case failure(String)
    }

    /// Devuelve `nil` si la sesión está lista, o el mensaje de error humano si falló.
    func ensureAuthenticatedForRenewal(allowInteractive2FA: Bool) async -> String? {
        if loginInfo != nil {
            return nil
        }
        guard let creds = KeychainStore.load() else {
            return "Falta autenticación de Apple ID. Inicia sesión en Cuenta y guarda tus credenciales en Keychain."
        }
        let anisette: String
        do {
            anisette = try Validators.normalizeAnisetteURL(settings.anisetteUrl)
        } catch {
            return error.localizedDescription
        }
        // NUNCA revocar certificados automáticamente durante renovaciones (`autoRevokeMaxCerts: false`)
        let loginRes: Result<LoginInfo, Error> = await Task.detached { [weak self] in
            Result {
                try RustBridge.login(
                    email: creds.email,
                    password: creds.password,
                    anisetteUrl: anisette,
                    autoRevokeMaxCerts: false,
                    tfaHandler: { methodJson in
                        guard allowInteractive2FA else { return nil }
                        let sem = DispatchSemaphore(value: 0)
                        var enteredCode: String?
                        DispatchQueue.main.async { [weak self] in
                            self?.twoFactorPrompt = PendingTwoFactorPrompt(
                                methodSummary: methodJson
                            ) { code in
                                enteredCode = code
                                sem.signal()
                            }
                        }
                        sem.wait()
                        return enteredCode
                    }
                )
            }
        }.value

        switch loginRes {
        case .success(let info):
            self.loginInfo = info
            return nil
        case .failure(let err):
            return err.localizedDescription
        }
    }

    private func recordAttemptOutcome(
        bundleId: String?,
        outcome: RenewalOutcome,
        newExpiresAt: Date? = nil,
        expiryIsFromProfile: Bool? = nil
    ) {
        guard let bundleId,
              let idx = installedApps.firstIndex(where: { $0.bundleId == bundleId })
        else { return }

        let now = Date()
        installedApps[idx].lastAttemptAt = now
        installedApps[idx].lastAttemptResult = outcome
        if let exp = newExpiresAt {
            installedApps[idx].expiresAt = exp
            installedApps[idx].signedAt = now
        }
        if let fromProfile = expiryIsFromProfile {
            installedApps[idx].expiryIsFromProfile = fromProfile
        }
        installedApps[idx].nextCheckAt = RenewalPlanner.nextCheckDate(
            for: installedApps[idx],
            settings: renewalSettings,
            now: now
        )
        persistState()
        rescheduleAlertsAndBackground()
    }

    private func performSerializedInstallOrRenewal(
        ipaPath: String,
        bundleIdHint: String?,
        appNameHint: String?,
        versionHint: String,
        increasedMemoryLimit: Bool,
        isRenewal: Bool,
        isSelfApp: Bool,
        allowInteractive2FA: Bool,
        update: SelfUpdate? = nil
    ) async -> OperationOutcome {
        await serializer.runSerialized {
            // 1. Validar pairing file
            let pairPath = await MainActor.run { self.pairingPath }
            guard let pairingPath = pairPath, FileManager.default.fileExists(atPath: pairingPath) else {
                let reason = "Falta el archivo .mobiledevicepairing en Ajustes."
                await MainActor.run {
                    self.recordAttemptOutcome(bundleId: bundleIdHint, outcome: .failed(reason))
                }
                return .failure(reason)
            }

            // 2. Validar IP del túnel
            let hostIpResult: Result<String, Error> = await MainActor.run {
                Result { try Validators.validateHostIP(self.settings.hostIp) }
            }
            let hostIp: String
            switch hostIpResult {
            case .success(let ip):
                hostIp = ip
            case .failure(let err):
                let reason = err.localizedDescription
                await MainActor.run {
                    self.recordAttemptOutcome(bundleId: bundleIdHint, outcome: .failed(reason))
                }
                return .failure(reason)
            }

            // 3. Verificar sesión Apple ID (o reautenticación silenciosa desde Keychain sin auto-revoke)
            await MainActor.run {
                self.isBusy = true
                self.progressValue = 0.08
                self.progressStage = "Verificando sesión y conectividad…"
            }

            if let reason = await self.ensureAuthenticatedForRenewal(allowInteractive2FA: allowInteractive2FA) {
                await MainActor.run {
                    self.isBusy = false
                    self.progressValue = 0
                    self.progressStage = ""
                    self.recordAttemptOutcome(bundleId: bundleIdHint, outcome: .failed(reason))
                }
                return .failure(reason)
            }

            // 4. Renovación rápida estilo SideStore (solo perfil .mobileprovision vía misagent, ~2s, sin re-firmar IPA)
            if isRenewal, let bid = bundleIdHint, !bid.isEmpty {
                await MainActor.run {
                    self.progressValue = 0.35
                    self.progressStage = "\(appNameHint ?? bid): renovando…"
                }
                let fastRes: Result<FastRefreshResult, Error> = await Task.detached {
                    Result {
                        try RustBridge.fastRefreshProfile(
                            bundleId: bid,
                            pairingPath: pairingPath,
                            hostIp: hostIp
                        )
                    }
                }.value

                switch fastRes {
                case .success(let refreshed):
                    let realExpiry = ProvisioningParser.parseISO8601(refreshed.expiresAt)
                    return await MainActor.run {
                        self.isBusy = false
                        self.progressValue = 0
                        self.progressStage = ""
                        self.recordAttemptOutcome(
                            bundleId: bid,
                            outcome: .succeeded,
                            newExpiresAt: realExpiry,
                            expiryIsFromProfile: realExpiry != nil
                        )
                        let detail = refreshed.profilesInstalled > 1
                            ? "renovación rápida · \(refreshed.profilesInstalled) perfiles"
                            : "renovación rápida · perfil"
                        return .success("\(appNameHint ?? bid) (\(detail))")
                    }
                case .failure(let fastErr):
                    let rawMsg = fastErr.localizedDescription
                    let hasLocalIpa = !ipaPath.isEmpty && FileManager.default.fileExists(atPath: ipaPath)
                    let allowsFullResignFallback = rawMsg.contains("APP_ID_NOT_FOUND") || rawMsg.contains("CERT_MISSING")
                    // Si no hay IPA local para fallback o el error no se resuelve re-firmando, reportar honestamente
                    if !hasLocalIpa || !allowsFullResignFallback {
                        let human = ErrorTranslator.humanize(rawMsg)
                        return await MainActor.run {
                            self.isBusy = false
                            self.progressValue = 0
                            self.progressStage = ""
                            self.recordAttemptOutcome(bundleId: bundleIdHint, outcome: .failed(human))
                            return .failure(human)
                        }
                    }
                    // Si faltaba App ID o certificado activo pero sí hay IPA local, continuar al flujo completo
                }
            }

            // 5. Validar IPA local para instalación completa / fallback
            guard !ipaPath.isEmpty, FileManager.default.fileExists(atPath: ipaPath) else {
                let reason = isSelfApp
                    ? "No se encontró el App ID para renovación rápida y no hay iLoaderIOS.ipa adjunto."
                    : "No se encontró el archivo .ipa local. Reimpórtalo en la pestaña Instalar."
                await MainActor.run {
                    self.isBusy = false
                    self.progressValue = 0
                    self.progressStage = ""
                    self.recordAttemptOutcome(bundleId: bundleIdHint, outcome: .failed(reason))
                }
                return .failure(reason)
            }

            // Antes del reemplazo, comprobar de nuevo el respaldo si falló la renovación rápida.
            if isSelfApp && isRenewal {
                let validBackup = await MainActor.run {
                    guard let installed = try? self.readUpdateState().installed,
                          installed.payload == self.runningPayload,
                          let backup = try? self.checkedUpdate(URL(fileURLWithPath: ipaPath)) else { return false }
                    return installed == backup
                }
                if !validBackup {
                    let message = "El respaldo no coincide con AppLoader. Selecciona el IPA correcto antes de reinstalar."
                    return await MainActor.run {
                        self.isBusy = false
                        self.progressStage = ""
                        self.progressValue = 0
                        self.recordAttemptOutcome(bundleId: bundleIdHint, outcome: .failed(message))
                        return .failure(message)
                    }
                }
            }

            // 6. Guardar la operación antes de que iOS reemplace el ejecutable.
            if let update {
                do {
                    try await self.checkpointUpdate(update)
                } catch {
                    return await MainActor.run {
                        self.isBusy = false
                        self.progressValue = 0
                        self.progressStage = ""
                        return .failure(error.localizedDescription)
                    }
                }
            } else if isSelfApp, let bId = bundleIdHint {
                await MainActor.run {
                    let prevExpiry = self.installedApps.first(where: { $0.bundleId == bId })?.expiresAt ?? Date()
                    self.pendingSelfRenewal = SelfRenewalCheckpoint(
                        bundleId: bId,
                        previousExpiresAt: prevExpiry,
                        attemptedAt: Date()
                    )
                    self.recordAttemptOutcome(bundleId: bId, outcome: .pendingSelfVerification)
                }
            }

            // 7. Ejecutar firmado completo + transferencia AFC 64 KB + installation_proxy
            let installRes: Result<InstallResult, Error> = await Task.detached {
                Result {
                    try RustBridge.installIPA(
                        ipaPath: ipaPath,
                        pairingPath: pairingPath,
                        hostIp: hostIp,
                        increasedMemoryLimit: increasedMemoryLimit
                    ) { prog, stage in
                        DispatchQueue.main.async {
                            self.progressValue = prog
                            self.progressStage = "\(appNameHint ?? "App"): \(stage)"
                        }
                    }
                }
            }.value

            return await MainActor.run {
                self.isBusy = false
                self.progressValue = 0
                self.progressStage = ""

                switch installRes {
                case .success(let installed):
                    // La prueba de la actualización es el nuevo proceso, no el callback del antiguo.
                    if update != nil { return .success("AppLoader") }
                    let realExpiry = ProvisioningParser.parseISO8601(installed.expiresAt)
                    let now = Date()
                    let existing = self.installedApps.first(where: { $0.bundleId == installed.bundleId })
                    var record = InstalledAppRecord(
                        bundleId: installed.bundleId,
                        appName: installed.appName,
                        version: versionHint,
                        ipaLocalPath: ipaPath,
                        signedAt: now,
                        expiresAt: realExpiry,
                        validityDays: 7,
                        expiryIsFromProfile: realExpiry != nil,
                        increasedMemoryLimit: increasedMemoryLimit,
                        autoRenewAuthorized: existing?.autoRenewAuthorized ?? false,
                        isSelfApp: isSelfApp || (existing?.isSelfApp ?? false),
                        lastAttemptAt: now,
                        lastAttemptResult: .succeeded
                    )
                    record.nextCheckAt = RenewalPlanner.nextCheckDate(
                        for: record,
                        settings: self.renewalSettings,
                        now: now
                    )
                    if isSelfApp {
                        self.pendingSelfRenewal = nil
                    }
                    if let updated = try? self.store.upsertInstalledApp(record) {
                        self.installedApps = updated.installedApps
                    }
                    self.persistState()
                    self.rescheduleAlertsAndBackground()
                    return .success(installed.appName)

                case .failure(let err):
                    let human = ErrorTranslator.humanize(err.localizedDescription)
                    if update != nil, var state = try? self.readUpdateState() {
                        state.pending = nil
                        state.previousBundlePath = nil
                        try? self.writeUpdateState(state)
                    }
                    if isSelfApp {
                        self.pendingSelfRenewal = nil
                    }
                    self.recordAttemptOutcome(bundleId: bundleIdHint, outcome: .failed(human))
                    return .failure(human)
                }
            }
        }
    }

    func removeInstalledRecord(_ record: InstalledAppRecord) {
        guard !record.isSelfApp else { return }
        if let updated = try? store.removeInstalledApp(bundleId: record.bundleId) {
            self.installedApps = updated.installedApps
            self.persistState()
            self.rescheduleAlertsAndBackground()
        }
    }
}
