import Foundation
import SwiftUI
import UIKit
import iLoaderIOSCore

extension AppViewModel {
    // MARK: - Container Paths & Compatibility

    var isContainerRuntimeCompiled: Bool {
        ContainerHostBridge.isRuntimeCompiled
    }

    var selectedIpaCompatibility: IpaCompatibilityReport? {
        guard let meta = selectedIpaMeta else { return nil }
        let devVersion = deviceProbe?.iosVersion ?? UIDevice.current.systemVersion
        return IpaCompatibilityReport.evaluate(meta: meta, deviceIOSVersion: devVersion)
    }

    func containerBundleURL(for record: ContainerAppRecord) -> URL {
        lcAppsDir.appendingPathComponent(record.bundleFolderName, isDirectory: true)
    }

    func containerDataURL(for record: ContainerAppRecord) -> URL {
        lcDataDir.appendingPathComponent(record.dataUUID, isDirectory: true)
    }

    func refreshLiveProcessDetection() {
        self.liveProcessBundleId = ContainerHostBridge.liveProcessBundleId()
    }

    // MARK: - Interrupted Operation Recovery & Certificate Reconciliation

    func reconcilePendingJournalOnLaunch() {
        guard let journal = pendingJournal else { return }
        if journal.modality == .container {
            if let idx = containerApps.firstIndex(where: { app in
                if let folder = journal.targetFolderName { return app.bundleFolderName == folder }
                return app.bundleId == journal.targetBundleId
            }) {
                containerApps[idx].status = .interrupted(journal.stage)
                containerApps[idx].lastError = "La operación «\(journal.operationKind)» se interrumpió en «\(journal.stage)». Puedes reimportar o refirmar sin perder tus datos."
            }
        }
        self.pendingJournal = nil
        persistState()
    }

    func reconcileContainerCertificatesAsync() {
        guard loginInfo != nil else { return }
        Task.detached { [weak self] in
            let res = Result { try RustBridge.activeCertificateStatus() }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if case .success(let status) = res, status.hasActiveCert, !status.certSerial.isEmpty {
                    self.lastKnownCertSerial = status.certSerial
                    self.containerApps = RenewalPlanner.reconcileContainerSignatures(
                        containers: self.containerApps,
                        activeCertSerial: status.certSerial
                    )
                    self.persistState()
                }
            }
        }
    }

    // MARK: - Import / Update Guest App in Container (JIT-less)

    func importSelectedIPAToContainer() {
        guard let ipaURL = selectedIpaURL, let meta = selectedIpaMeta else {
            self.errorMessage = "Selecciona un archivo .ipa primero."
            return
        }
        let report = IpaCompatibilityReport.evaluate(
            meta: meta,
            deviceIOSVersion: deviceProbe?.iosVersion ?? UIDevice.current.systemVersion
        )
        guard report.container.supported else {
            self.errorMessage = report.container.blockingReason ?? "Este IPA no es compatible con el modo Contenedor."
            return
        }
        let existing = ContainerSlotAllocator.importTarget(bundleId: meta.bundleId, in: containerApps)
        importIPAToContainer(
            ipaPath: ipaURL.path,
            meta: meta,
            preservingExisting: existing
        )
    }

    func updateContainerApp(_ record: ContainerAppRecord, from pickedURL: URL) {
        let access = pickedURL.startAccessingSecurityScopedResource()
        defer { if access { pickedURL.stopAccessingSecurityScopedResource() } }

        do {
            let safeName = Validators.sanitizeFilename(pickedURL.lastPathComponent)
            let finalName = safeName.lowercased().hasSuffix(".ipa") ? safeName : "\(safeName).ipa"
            let dest = ipasDir.appendingPathComponent(finalName)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: pickedURL, to: dest)
            let meta = try RustBridge.inspectIPA(path: dest.path)
            let report = IpaCompatibilityReport.evaluate(
                meta: meta,
                deviceIOSVersion: deviceProbe?.iosVersion ?? UIDevice.current.systemVersion
            )
            guard report.container.supported else {
                self.errorMessage = report.container.blockingReason ?? "El paquete seleccionado no es compatible con Contenedor."
                return
            }
            importIPAToContainer(ipaPath: dest.path, meta: meta, preservingExisting: record)
        } catch {
            self.errorMessage = ErrorTranslator.humanize(error.localizedDescription)
        }
    }

    func importIPAToContainer(
        ipaPath: String,
        meta: IpaMetadata,
        preservingExisting existing: ContainerAppRecord?
    ) {
        guard ContainerHostBridge.isRuntimeCompiled else {
            self.errorMessage = ContainerHostError.runtimeDisabled.localizedDescription
            return
        }

        if let existing, !isFreeFromCompanion(existing) { return }
        let hostBundleId = Bundle.main.bundleIdentifier ?? "dev.isyco.iloaderios"
        let folderName = existing?.bundleFolderName ?? ContainerSlotAllocator.bundleFolderName(bundleId: meta.bundleId)
        let dataUUID = existing?.dataUUID ?? UUID().uuidString
        let keychainGroupId = existing?.keychainGroupId ?? ContainerSlotAllocator.nextKeychainGroupId(
            used: containerApps.map(\.keychainGroupId)
        )
        let destAppDir = lcAppsDir.appendingPathComponent(folderName, isDirectory: true)
        let dataDir = lcDataDir.appendingPathComponent(dataUUID, isDirectory: true)

        Task {
            await serializer.runSerialized {
                await MainActor.run {
                    self.isBusy = true
                    self.progressValue = 0.1
                    self.progressStage = "\(meta.appName): revisando tu certificado…"
                    self.pendingJournal = OperationJournalEntry(
                        operationKind: existing == nil ? "container_import" : "container_update",
                        targetBundleId: meta.bundleId,
                        targetName: meta.appName,
                        modality: .container,
                        stage: "auth",
                        backupIpaPath: ipaPath,
                        targetFolderName: folderName
                    )
                    self.persistState()
                }

                if let authErr = await self.ensureAuthenticatedForRenewal(allowInteractive2FA: true) {
                    await MainActor.run {
                        self.isBusy = false
                        self.progressValue = 0
                        self.progressStage = ""
                        self.pendingJournal = nil
                        self.persistState()
                        self.errorMessage = authErr
                    }
                    return
                }

                if let existing { await self.stopGuest(existing) }

                await MainActor.run {
                    self.progressValue = 0.28
                    self.progressStage = "\(meta.appName): abriendo el .ipa…"
                    self.pendingJournal = OperationJournalEntry(
                        operationKind: existing == nil ? "container_import" : "container_update",
                        targetBundleId: meta.bundleId,
                        targetName: meta.appName,
                        modality: .container,
                        stage: "extracting",
                        backupIpaPath: ipaPath,
                        targetFolderName: folderName
                    )
                    self.persistState()
                }

                let extractRes: Result<ExtractedGuestInfo, Error> = await Task.detached {
                    Result {
                        try RustBridge.extractGuestIPA(ipaPath: ipaPath, destAppDir: destAppDir.path)
                    }
                }.value

                let extracted: ExtractedGuestInfo
                switch extractRes {
                case .success(let info):
                    extracted = info
                case .failure(let err):
                    let msg = ErrorTranslator.humanize(err.localizedDescription)
                    await MainActor.run {
                        self.isBusy = false
                        self.progressValue = 0
                        self.progressStage = ""
                        self.pendingJournal = nil
                        self.persistState()
                        self.errorMessage = msg
                    }
                    return
                }

                await MainActor.run {
                    self.progressValue = 0.55
                    self.progressStage = "\(extracted.appName): preparándola para AppLoader…"
                    self.pendingJournal = OperationJournalEntry(
                        operationKind: existing == nil ? "container_import" : "container_update",
                        targetBundleId: extracted.bundleId,
                        targetName: extracted.appName,
                        modality: .container,
                        stage: "patching_macho",
                        backupIpaPath: ipaPath,
                        targetFolderName: folderName
                    )
                    self.persistState()
                }

                // Preparar contenedor de datos + plists de LiveContainer (inyección de tweaks desactivada por defecto)
                do {
                    try Self.writeContainerMetadataPlists(
                        destAppDir: destAppDir,
                        dataDir: dataDir,
                        extracted: extracted,
                        dataUUID: dataUUID,
                        keychainGroupId: keychainGroupId
                    )
                } catch {
                    await MainActor.run {
                        self.isBusy = false
                        self.progressValue = 0
                        self.progressStage = ""
                        self.pendingJournal = nil
                        self.persistState()
                        self.errorMessage = "No se pudo escribir configuración del contenedor: \(error.localizedDescription)"
                    }
                    return
                }

                let patchRes: Result<String, Error> = await Task.detached {
                    Result {
                        try ContainerHostBridge.patchMachO(
                            execPath: extracted.executablePath,
                            injectTweaks: false
                        )
                    }
                }.value

                if case .failure(let patchErr) = patchRes {
                    await MainActor.run {
                        self.isBusy = false
                        self.progressValue = 0
                        self.progressStage = ""
                        self.pendingJournal = nil
                        self.persistState()
                        self.errorMessage = ErrorTranslator.humanize(patchErr.localizedDescription)
                    }
                    return
                }

                await MainActor.run {
                    self.progressValue = 0.78
                    self.progressStage = "\(extracted.appName): firmando…"
                    self.pendingJournal = OperationJournalEntry(
                        operationKind: existing == nil ? "container_import" : "container_update",
                        targetBundleId: extracted.bundleId,
                        targetName: extracted.appName,
                        modality: .container,
                        stage: "signing_jitless",
                        backupIpaPath: ipaPath,
                        targetFolderName: folderName
                    )
                    self.persistState()
                }

                let signRes: Result<GuestSignResult, Error> = await Task.detached {
                    Result {
                        try RustBridge.signGuestBundle(
                            guestAppDir: destAppDir.path,
                            hostBundleId: hostBundleId
                        )
                    }
                }.value

                await MainActor.run {
                    self.isBusy = false
                    self.progressValue = 0
                    self.progressStage = ""
                    self.pendingJournal = nil

                    let report = IpaCompatibilityReport.evaluate(
                        meta: meta,
                        deviceIOSVersion: self.deviceProbe?.iosVersion ?? UIDevice.current.systemVersion
                    )

                    switch signRes {
                    case .success(let signed):
                        let now = Date()
                        let record = ContainerAppRecord(
                            bundleId: extracted.bundleId,
                            appName: extracted.appName,
                            version: extracted.displayVersion,
                            bundleFolderName: folderName,
                            dataUUID: dataUUID,
                            keychainGroupId: keychainGroupId,
                            importedAt: existing?.importedAt ?? now,
                            lastLaunchedAt: existing?.lastLaunchedAt,
                            lastSignedAt: now,
                            signedCertSerial: signed.certSerial,
                            signedTeamId: signed.teamId,
                            sizeBytes: extracted.unpackedBytes,
                            sourceIpaBackupPath: ipaPath,
                            iconRelativePath: existing?.iconRelativePath,
                            hasExtensions: extracted.hasExtensions,
                            extensionNames: extracted.extensionNames,
                            status: .ready,
                            lastError: nil,
                            compatibilityNotes: report.container.warnings
                        )
                        if let updated = try? self.store.upsertContainerApp(record) {
                            self.containerApps = updated.containerApps
                        } else {
                            if let idx = self.containerApps.firstIndex(where: { $0.bundleFolderName == folderName }) {
                                self.containerApps[idx] = record
                            } else {
                                self.containerApps.insert(record, at: 0)
                            }
                        }
                        self.lastKnownCertSerial = signed.certSerial
                        self.persistState()
                        let verb = existing == nil ? "lista dentro de AppLoader" : "actualizada; sus datos se conservaron"
                        self.statusMessage = "\(extracted.appName) \(verb)."

                    case .failure(let err):
                        let human = ErrorTranslator.humanize(err.localizedDescription)
                        let failedRecord = ContainerAppRecord(
                            bundleId: extracted.bundleId,
                            appName: extracted.appName,
                            version: extracted.displayVersion,
                            bundleFolderName: folderName,
                            dataUUID: dataUUID,
                            keychainGroupId: keychainGroupId,
                            importedAt: existing?.importedAt ?? Date(),
                            lastLaunchedAt: existing?.lastLaunchedAt,
                            lastSignedAt: existing?.lastSignedAt,
                            signedCertSerial: existing?.signedCertSerial,
                            signedTeamId: existing?.signedTeamId,
                            sizeBytes: extracted.unpackedBytes,
                            sourceIpaBackupPath: ipaPath,
                            iconRelativePath: existing?.iconRelativePath,
                            hasExtensions: extracted.hasExtensions,
                            extensionNames: extracted.extensionNames,
                            status: .needsResign(human),
                            lastError: human,
                            compatibilityNotes: report.container.warnings
                        )
                        if let updated = try? self.store.upsertContainerApp(failedRecord) {
                            self.containerApps = updated.containerApps
                        }
                        self.persistState()
                        self.errorMessage = human
                    }
                }
            }
        }
    }

    private nonisolated static func writeContainerMetadataPlists(
        destAppDir: URL,
        dataDir: URL,
        extracted: ExtractedGuestInfo,
        dataUUID: String,
        keychainGroupId: Int
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        for sub in ["Documents", "Library/Caches", "Library/Cookies", "Library/Preferences", "SystemData"] {
            try fm.createDirectory(at: dataDir.appendingPathComponent(sub, isDirectory: true), withIntermediateDirectories: true)
        }

        // LCAppInfo.plist expected by upstream LCBootstrap.m
        // External tweak injection is strictly disabled by default (`dontInjectTweakLoader` & `dontLoadTweakLoader`).
        let appInfo: [String: Any] = [
            "LCDataUUID": dataUUID,
            "LCOrignalBundleIdentifier": extracted.bundleId,
            "doUseLCBundleId": false,
            "dontInjectTweakLoader": true,
            "dontLoadTweakLoader": true,
            "isJITNeeded": false,
            "hideLiveContainer": false,
            "helperProcessesSupport": false,
            "doSymlinkInbox": false,
        ]
        let appInfoData = try PropertyListSerialization.data(fromPropertyList: appInfo, format: .xml, options: 0)
        try appInfoData.write(to: destAppDir.appendingPathComponent("LCAppInfo.plist"), options: .atomic)

        // LCContainerInfo.plist expected by LCBootstrap.m + SecItem.m for logical Keychain slot isolation
        let containerInfo: [String: Any] = [
            "name": extracted.appName,
            "keychainGroupId": keychainGroupId,
            "isolateKeychain": true,
            "spoofIdentifierForVendor": false,
        ]
        let containerInfoData = try PropertyListSerialization.data(fromPropertyList: containerInfo, format: .xml, options: 0)
        try containerInfoData.write(to: dataDir.appendingPathComponent("LCContainerInfo.plist"), options: .atomic)
    }

    // MARK: - Launch, Resign, Backup & Delete Guest App

    func guest(for url: URL) -> ContainerAppRecord? {
        guard let id = GuestShortcut.target(url) else { return nil }
        return containerApps.first { UUID(uuidString: $0.dataUUID) == id }
    }

    var usesHomeIcons: Bool { UserDefaults.standard.bool(forKey: "usesHomeIcons") }

    func openGuestShortcut(_ url: URL) {
        guard GuestShortcut.target(url) != nil else { return }
        UserDefaults.standard.set(true, forKey: "usesHomeIcons")
        didOpenHomeIcon()
        guard let record = guest(for: url) else {
            errorMessage = "Esa app ya no está en AppLoader. Quita su icono de tu pantalla de inicio, o instálala otra vez y agrega el icono nuevo."
            return
        }
        let toCompanion = isCompanionInstalled
        if !toCompanion, let active = activeGuestSession, active.record.dataUUID == record.dataUUID, active.error == nil,
           guestProcesses[active.guest].map({ $0.pid.map(GuestHost.isAlive) ?? true }) == true {
            activeGuestSession?.showsHostMenu = false
            return
        }
        guard !isBusy else {
            pendingShortcut = url
            statusMessage = "\(record.appName) se abre en cuanto termine."
            return
        }
        if case .interrupted = record.status {
            errorMessage = "\(record.appName) quedó a medio instalar. Vuelve a agregarla en AppLoader; sus datos se conservan."
            return
        }
        guard !record.needsResign(activeCertSerial: lastKnownCertSerial) else {
            errorMessage = "Hay que volver a firmar \(record.appName). Toca Firmar en la lista y después abre su icono."
            return
        }
        if toCompanion {
            lendToCompanion(record)
            return
        }
        // Si había otra app contenida, queda abierta detrás.
        // Sin animación: desde su icono debe sentirse como abrir la app, no como entrar a AppLoader.
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { launchContainerApp(record, showsHostMenu: false) }
    }

    // MARK: - Invitados vivos

    func guestPID(for record: ContainerAppRecord) -> Int? {
        UUID(uuidString: record.dataUUID).flatMap { guestProcesses[$0]?.pid }
    }

    func otherOpenGuests(than guest: UUID) -> [ContainerAppRecord] {
        containerApps.filter {
            guard let id = UUID(uuidString: $0.dataUUID), id != guest else { return false }
            return guestProcesses[id]?.pid.map(GuestHost.isAlive) ?? false
        }
    }

    func closeGuest(_ record: ContainerAppRecord) {
        guard let guest = UUID(uuidString: record.dataUUID) else { return }
        if activeGuestSession?.guest == guest { activeGuestSession = nil }
        endGuest(guest)
    }

    /// Cierra la app y espera a que su proceso salga, para poder tocar su bundle o sus datos.
    func stopGuest(_ record: ContainerAppRecord) async {
        guard let guest = UUID(uuidString: record.dataUUID) else { return }
        closeGuest(record)
        await guestHost.waitForExit(guest)
    }

    /// iOS puede terminar un invitado oculto para recuperar memoria: se olvida sin mostrar error.
    func forgetDeadGuests() {
        for guest in guestProcesses.dead(isAlive: GuestHost.isAlive) where guest != activeGuestSession?.guest {
            endGuest(guest)
        }
    }

    private func endGuest(_ guest: UUID) {
        let entry = guestProcesses[guest]
        if let entry { guestProcesses.didEnd(guest, launch: entry.launch) }
        guestHost.close(guest, pid: entry?.pid)
    }

    private func handleGuestEvent(_ event: GuestSceneEvent, guest: UUID, launch: UUID, folder: String) {
        switch event {
        case .started(let pid, _):
            guard guestProcesses.didStart(guest, launch: launch, pid: pid) else { return }
            GuestBeacon.publish(guest, pid: pid, in: .appLoader)
            guard let idx = containerApps.firstIndex(where: { $0.bundleFolderName == folder }),
                  case .error = containerApps[idx].status else { return }
            containerApps[idx].status = .ready
            containerApps[idx].lastError = nil
            persistState()
        case .error(let message):
            guard let entry = guestProcesses[guest], entry.launch == launch else { return }
            endGuest(guest)
            let visible = activeGuestSession?.id == launch
            if visible { activeGuestSession?.error = message }
            // Oculta y ya abierta: la terminó iOS, no es un fallo de la app.
            guard visible || entry.pid == nil,
                  let idx = containerApps.firstIndex(where: { $0.bundleFolderName == folder }) else { return }
            containerApps[idx].lastError = message
            containerApps[idx].status = .error(message)
            persistState()
        case .exited:
            guard guestProcesses[guest]?.launch == launch else { return }
            endGuest(guest)
            if activeGuestSession?.id == launch { activeGuestSession = nil }
        }
    }

    /// Muestra la app. Si su proceso vive se reutiliza tal como estaba; si no, se arranca uno.
    func launchContainerApp(_ record: ContainerAppRecord, showsHostMenu: Bool = true) {
        refreshLiveProcessDetection()
        guard ContainerHostBridge.isRuntimeCompiled else {
            self.errorMessage = ContainerHostError.runtimeDisabled.localizedDescription
            return
        }
        guard liveProcessBundleId != nil else {
            self.errorMessage = "La extensión LiveProcess.appex no está registrada en iOS. Reinstala AppLoader asegurándote de firmar sus extensiones."
            return
        }
        let bundleURL = containerBundleURL(for: record)
        let dataURL = containerDataURL(for: record)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            self.errorMessage = "No se encontró el bundle de \(record.appName). Reimpórtalo para restaurarlo."
            return
        }
        guard let guest = UUID(uuidString: record.dataUUID) else {
            self.errorMessage = "La carpeta de datos de \(record.appName) no es válida. Vuelve a agregarla."
            return
        }
        if GuestBeacon.isOpen(guest, in: .companion), let link = try? Companion.url(for: guest) {
            UIApplication.shared.open(link)
            return
        }
        if guestHost.isClosing(guest) {
            // Dos procesos sobre los mismos datos los dañarían: primero sale el anterior.
            Task {
                await guestHost.waitForExit(guest)
                launchContainerApp(record, showsHostMenu: showsHostMenu)
            }
            return
        }
        try? FileManager.default.createDirectory(at: dataURL, withIntermediateDirectories: true)

        if let idx = containerApps.firstIndex(where: { $0.bundleFolderName == record.bundleFolderName }) {
            containerApps[idx].lastLaunchedAt = Date()
            persistState()
        }

        let invocation = guestProcesses.invoke(guest, isAlive: GuestHost.isAlive)
        let launch = invocation.entry.launch
        if case .started = invocation {
            // Resto de un proceso que murió sin avisar.
            guestHost.close(guest, pid: nil)
            guestHost.prepare(
                guest, folder: record.bundleFolderName, lcHomePath: lcHomeDir.path,
                bundlePath: bundleURL.path, dataPath: dataURL.path
            ) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handleGuestEvent(event, guest: guest, launch: launch, folder: record.bundleFolderName)
                }
            }
            guestProcesses.surplus(limit: GuestHost.limit, visible: guest).forEach(endGuest)
        }
        activeGuestSession = ActiveGuestLaunchSession(
            id: launch, guest: guest, record: record, showsHostMenu: showsHostMenu
        )
    }

    func resignContainerApp(_ record: ContainerAppRecord) {
        guard isFreeFromCompanion(record) else { return }
        let bundleURL = containerBundleURL(for: record)
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            self.errorMessage = "El bundle de \(record.appName) no existe en disco."
            return
        }
        let hostBundleId = Bundle.main.bundleIdentifier ?? "dev.isyco.iloaderios"

        Task {
            await serializer.runSerialized {
                await MainActor.run {
                    self.isBusy = true
                    self.progressValue = 0.2
                    self.progressStage = "\(record.appName): revisando tu sesión…"
                }

                if let authErr = await self.ensureAuthenticatedForRenewal(allowInteractive2FA: true) {
                    await MainActor.run {
                        self.isBusy = false
                        self.progressValue = 0
                        self.progressStage = ""
                        self.errorMessage = authErr
                    }
                    return
                }

                await self.stopGuest(record)

                await MainActor.run {
                    self.progressValue = 0.6
                    self.progressStage = "\(record.appName): firmando de nuevo (tus datos no se tocan)…"
                }

                let signRes: Result<GuestSignResult, Error> = await Task.detached {
                    Result {
                        try RustBridge.signGuestBundle(
                            guestAppDir: bundleURL.path,
                            hostBundleId: hostBundleId
                        )
                    }
                }.value

                await MainActor.run {
                    self.isBusy = false
                    self.progressValue = 0
                    self.progressStage = ""
                    switch signRes {
                    case .success(let signed):
                        if let idx = self.containerApps.firstIndex(where: { $0.bundleFolderName == record.bundleFolderName }) {
                            self.containerApps[idx].signedCertSerial = signed.certSerial
                            self.containerApps[idx].signedTeamId = signed.teamId
                            self.containerApps[idx].lastSignedAt = Date()
                            self.containerApps[idx].status = .ready
                            self.containerApps[idx].lastError = nil
                        }
                        self.lastKnownCertSerial = signed.certSerial
                        self.persistState()
                        self.statusMessage = "\(record.appName) firmada de nuevo; sus datos se conservaron."
                    case .failure(let err):
                        let human = ErrorTranslator.humanize(err.localizedDescription)
                        if let idx = self.containerApps.firstIndex(where: { $0.bundleFolderName == record.bundleFolderName }) {
                            self.containerApps[idx].status = .needsResign(human)
                            self.containerApps[idx].lastError = human
                        }
                        self.persistState()
                        self.errorMessage = human
                    }
                }
            }
        }
    }

    func exportContainerDataBackup(_ record: ContainerAppRecord) {
        guard isFreeFromCompanion(record) else { return }
        let dataURL = containerDataURL(for: record)
        guard FileManager.default.fileExists(atPath: dataURL.path) else {
            self.errorMessage = "Esta app contenida todavía no tiene directorio de datos para respaldar."
            return
        }

        let safeBase = Validators.sanitizeFilename(record.appName)
        let stamp = Int(Date().timeIntervalSince1970)
        let destZip = lcBackupsDir.appendingPathComponent("\(safeBase)-data-\(stamp).zip")

        isBusy = true
        progressValue = 0.35
        progressStage = "Respaldando \(record.appName)…"

        Task.detached { [dataURL, destZip] in
            // Con la app abierta, sus bases de datos podrían copiarse a medias.
            await self.stopGuest(record)
            try? GuestDataFolder.removeTemporaryLink(in: dataURL)
            var coordError: NSError?
            var copyError: Error?
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(readingItemAt: dataURL, options: .forUploading, error: &coordError) { zippedURL in
                do {
                    if FileManager.default.fileExists(atPath: destZip.path) {
                        try FileManager.default.removeItem(at: destZip)
                    }
                    try FileManager.default.copyItem(at: zippedURL, to: destZip)
                } catch {
                    copyError = error
                }
            }

            let finalErrMessage = (copyError ?? coordError)?.localizedDescription

            await MainActor.run {
                self.isBusy = false
                self.progressValue = 0
                self.progressStage = ""
                if let errMsg = finalErrMessage {
                    self.errorMessage = "Error generando respaldo: \(errMsg)"
                } else {
                    self.lastExportedContainerBackupURL = destZip
                    self.statusMessage = "Respaldo de \(record.appName) listo para compartir."
                }
            }
        }
    }

    func deleteContainerApp(_ record: ContainerAppRecord, deleteData: Bool) {
        guard isFreeFromCompanion(record) else { return }
        isBusy = true
        progressStage = "Eliminando \(record.appName)…"
        Task {
            await stopGuest(record)
            try? FileManager.default.removeItem(at: containerBundleURL(for: record))
            if deleteData {
                try? FileManager.default.removeItem(at: containerDataURL(for: record))
            }
            if let updated = try? store.removeContainerApp(bundleFolderName: record.bundleFolderName) {
                containerApps = updated.containerApps
            } else {
                containerApps.removeAll { $0.bundleFolderName == record.bundleFolderName }
            }
            persistState()
            isBusy = false
            progressStage = ""
            statusMessage = deleteData
                ? "\(record.appName) y sus datos se eliminaron."
                : "\(record.appName) se eliminó; sus datos se conservaron."
        }
    }

    // MARK: - Diagnostics LC-04 (JIT-less) & LC-12 (Security Boundary Audit)

    private func prepareSignedJITLessTestDylib() async throws -> URL {
        let bundledDylib = Bundle.main.bundleURL
            .appendingPathComponent("Frameworks/TestJITLess.dylib")
        guard FileManager.default.fileExists(atPath: bundledDylib.path) else {
            throw ContainerHostError.patchFailed("No se encontró Frameworks/TestJITLess.dylib dentro del paquete de AppLoader.")
        }
        let targetDylib = lcDiagnosticsDir.appendingPathComponent("TestJITLess.dylib")
        try FileManager.default.createDirectory(at: lcDiagnosticsDir, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: targetDylib.path) {
            try FileManager.default.removeItem(at: targetDylib)
        }
        try FileManager.default.copyItem(at: bundledDylib, to: targetDylib)

        let hostBid = Bundle.main.bundleIdentifier ?? "dev.isyco.iloaderios"
        _ = try await Task.detached {
            try RustBridge.signMachoJITLess(
                machoPath: targetDylib.path,
                identifier: hostBid
            )
        }.value
        return targetDylib
    }

    func runJITLessDiagnostic() {
        guard ContainerHostBridge.isRuntimeCompiled else {
            self.errorMessage = ContainerHostError.runtimeDisabled.localizedDescription
            return
        }

        Task {
            await serializer.runSerialized {
                await MainActor.run {
                    self.isBusy = true
                    self.progressValue = 0.2
                    self.progressStage = "LC-04: verificando sesión para firmar TestJITLess.dylib…"
                }
                if let authErr = await self.ensureAuthenticatedForRenewal(allowInteractive2FA: true) {
                    await MainActor.run {
                        self.isBusy = false
                        self.progressValue = 0
                        self.progressStage = ""
                        self.errorMessage = authErr
                    }
                    return
                }

                await MainActor.run {
                    self.progressValue = 0.55
                    self.progressStage = "LC-04: firmando y ejecutando dlopen(TestJITLess.dylib)…"
                }

                do {
                    let signedDylib = try await self.prepareSignedJITLessTestDylib()
                    var diag = await Task.detached {
                        ContainerHostBridge.runJITLessDylibTest(signedDylibPath: signedDylib.path)
                    }.value

                    // Si iOS AMFI rechazó la firma porque el perfil instalado (p.ej. creado por xtool)
                    // no incluía el certificado iOS Development de AppLoader, sincronizamos los Team
                    // Provisioning Profiles (AppLoader + LiveProcess) vía misagent y reintentamos.
                    if !diag.passed,
                       diag.detail.localizedCaseInsensitiveContains("code signature invalid") {
                        let pairInfo = await MainActor.run { (self.pairingPath, self.settings.hostIp) }
                        if let pairPath = pairInfo.0,
                           FileManager.default.fileExists(atPath: pairPath),
                           let hostIp = try? Validators.validateHostIP(pairInfo.1) {
                            await MainActor.run {
                                self.progressValue = 0.78
                                self.progressStage = "LC-04: autorizando certificado en iOS vía misagent…"
                            }
                            let selfBid = Bundle.main.bundleIdentifier ?? "dev.isyco.iloaderios"
                            let refreshRes = await Task.detached {
                                Result {
                                    try RustBridge.fastRefreshProfile(
                                        bundleId: selfBid,
                                        pairingPath: pairPath,
                                        hostIp: hostIp
                                    )
                                }
                            }.value
                            if case .success = refreshRes {
                                await MainActor.run {
                                    self.progressValue = 0.90
                                    self.progressStage = "LC-04: reintentando dlopen(TestJITLess.dylib)…"
                                }
                                // Copiar a una ruta fresca para evitar caché negativa de vnode/AMFI en kernel
                                let retryDylib = self.lcDiagnosticsDir.appendingPathComponent("TestJITLess_\(Int(Date().timeIntervalSince1970)).dylib")
                                try? FileManager.default.copyItem(at: signedDylib, to: retryDylib)
                                let retryPath = FileManager.default.fileExists(atPath: retryDylib.path) ? retryDylib.path : signedDylib.path
                                diag = await Task.detached {
                                    ContainerHostBridge.runJITLessDylibTest(signedDylibPath: retryPath)
                                }.value
                                try? FileManager.default.removeItem(at: retryDylib)
                            }
                        }
                    }

                    await MainActor.run {
                        self.isBusy = false
                        self.progressValue = 0
                        self.progressStage = ""
                        self.jitlessDiagnostic = diag
                        if diag.passed {
                            self.statusMessage = "LC-04 PASS: \(diag.detail)"
                        } else {
                            let hint = diag.detail.localizedCaseInsensitiveContains("code signature invalid")
                                ? "\n\nSugerencia: activa LocalDevVPN y pulsa «Sincronizar perfil JIT-less (misagent)» para que iOS confíe en el certificado de firma de AppLoader."
                                : ""
                            self.errorMessage = "LC-04 FAIL: \(diag.detail)\(hint)"
                        }
                    }
                } catch {
                    await MainActor.run {
                        self.isBusy = false
                        self.progressValue = 0
                        self.progressStage = ""
                        let msg = ErrorTranslator.humanize(error.localizedDescription)
                        self.jitlessDiagnostic = JITLessDiagnosticResult(passed: false, detail: msg, testedAt: Date())
                        self.errorMessage = msg
                    }
                }
            }
        }
    }

    func authorizeJITLessProfileViaMisagent() {
        let selfBid = Bundle.main.bundleIdentifier ?? "dev.isyco.iloaderios"
        guard let pairPath = pairingPath, FileManager.default.fileExists(atPath: pairPath) else {
            self.errorMessage = "Primero importa tu archivo .mobiledevicepairing en Ajustes."
            return
        }
        let hostIp: String
        do {
            hostIp = try Validators.validateHostIP(settings.hostIp)
        } catch {
            self.errorMessage = error.localizedDescription
            return
        }

        Task {
            await serializer.runSerialized {
                await MainActor.run {
                    self.isBusy = true
                    self.progressValue = 0.25
                    self.progressStage = "Verificando sesión Apple ID…"
                }
                if let authErr = await self.ensureAuthenticatedForRenewal(allowInteractive2FA: true) {
                    await MainActor.run {
                        self.isBusy = false
                        self.progressValue = 0
                        self.progressStage = ""
                        self.errorMessage = authErr
                    }
                    return
                }
                await MainActor.run {
                    self.progressValue = 0.65
                    self.progressStage = "Instalando perfiles de equipo (AppLoader + LiveProcess) vía misagent…"
                }
                let res = await Task.detached {
                    Result {
                        try RustBridge.fastRefreshProfile(
                            bundleId: selfBid,
                            pairingPath: pairPath,
                            hostIp: hostIp
                        )
                    }
                }.value

                await MainActor.run {
                    self.isBusy = false
                    self.progressValue = 0
                    self.progressStage = ""
                    switch res {
                    case .success(let refreshed):
                        self.statusMessage = "Perfiles sincronizados vía misagent (\(refreshed.profilesInstalled) perfiles: \(refreshed.matchedAppIds.joined(separator: ", "))). Ahora prueba LC-04."
                    case .failure(let err):
                        self.errorMessage = ErrorTranslator.humanize(err.localizedDescription)
                    }
                }
            }
        }
    }

    func runSecurityIsolationAudit() {
        refreshLiveProcessDetection()
        guard ContainerHostBridge.isRuntimeCompiled else {
            self.errorMessage = ContainerHostError.runtimeDisabled.localizedDescription
            return
        }

        Task {
            await serializer.runSerialized {
                await MainActor.run {
                    self.isBusy = true
                    self.progressValue = 0.25
                    self.progressStage = "LC-12: preparando sonda de aislamiento en LiveProcess…"
                }

                // Opcional: si ya hay sesión activa, firmar TestJITLess.dylib para verificar dlopen dentro de LiveProcess
                var signedDylibPath: String?
                let isLoggedIn = await MainActor.run { self.loginInfo != nil }
                if isLoggedIn {
                    signedDylibPath = try? await self.prepareSignedJITLessTestDylib().path
                } else {
                    let cached = self.lcDiagnosticsDir.appendingPathComponent("TestJITLess.dylib")
                    if FileManager.default.fileExists(atPath: cached.path) {
                        signedDylibPath = cached.path
                    }
                }

                await MainActor.run {
                    self.progressValue = 0.65
                    self.progressStage = "LC-12: ejecutando sonda en proceso aislado LiveProcess…"
                }

                let audit = await ContainerHostBridge.runSecurityAudit(
                    privateAdminDir: self.baseDir.path,
                    keychainService: "dev.isyco.iloaderios.appleid",
                    signedTestDylibPath: signedDylibPath
                )

                await MainActor.run {
                    self.isBusy = false
                    self.progressValue = 0
                    self.progressStage = ""
                    self.securityAuditResult = audit
                    if audit.allSecurityBoundariesHold {
                        self.statusMessage = "LC-12 PASS (PID \(audit.childPid)): LiveProcess aislado del directorio admin y del Keychain de AppLoader."
                    } else {
                        self.errorMessage = "LC-12 revisa el reporte: \(audit.reportJSON)"
                    }
                }
            }
        }
    }
}
