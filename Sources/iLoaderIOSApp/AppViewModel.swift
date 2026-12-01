import Foundation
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
    @Published var installedApps: [InstalledAppRecord] = []

    @Published var loginInfo: LoginInfo?
    @Published var certificates: [CertInfo] = []
    @Published var appIdsPayload: AppIdsPayload?

    @Published var pairingPath: String?
    @Published var pairingSummary: PairingSummary?
    @Published var deviceProbe: DeviceProbeInfo?

    @Published var selectedIpaURL: URL?
    @Published var selectedIpaMeta: IpaMetadata?
    @Published var lastSignedIpaURL: URL?

    @Published var isBusy: Bool = false {
        didSet {
            UIApplication.shared.isIdleTimerDisabled = isBusy
        }
    }
    @Published var progressValue: Float = 0
    @Published var progressStage: String = ""

    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var twoFactorPrompt: PendingTwoFactorPrompt?

    private let store: AppLibraryStore
    private let baseDir: URL
    private let ipasDir: URL
    private let signedDir: URL
    private let pairingDir: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.baseDir = docs.appendingPathComponent("iLoaderIOS", isDirectory: true)
        self.ipasDir = baseDir.appendingPathComponent("IPAs", isDirectory: true)
        self.signedDir = baseDir.appendingPathComponent("Signed", isDirectory: true)
        self.pairingDir = baseDir.appendingPathComponent("Pairing", isDirectory: true)
        self.store = AppLibraryStore(directory: baseDir)

        try? FileManager.default.createDirectory(at: ipasDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: signedDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: pairingDir, withIntermediateDirectories: true)

        let loaded = store.load()
        self.settings = loaded.settings
        self.installedApps = loaded.installedApps
        self.pairingPath = loaded.pairingFilePath

        let rustStorage = baseDir.appendingPathComponent("rust-storage", isDirectory: true)
        try? FileManager.default.createDirectory(at: rustStorage, withIntermediateDirectories: true)

        do {
            self.coreVersion = try RustBridge.version()
            _ = try RustBridge.initialize(storageDir: rustStorage.path)
            self.loginInfo = try RustBridge.loggedInAs()
            if let p = pairingPath, FileManager.default.fileExists(atPath: p) {
                self.pairingSummary = try? RustBridge.inspectPairing(path: p)
            }
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    func persistState() {
        let state = AppLibraryState(
            settings: settings,
            installedApps: installedApps,
            pairingFilePath: pairingPath
        )
        try? store.save(state)
    }

    func importPairingFile(from pickedURL: URL) {
        let access = pickedURL.startAccessingSecurityScopedResource()
        defer { if access { pickedURL.stopAccessingSecurityScopedResource() } }

        do {
            let dest = pairingDir.appendingPathComponent("device.mobiledevicepairing")
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: pickedURL, to: dest)
            let summary = try RustBridge.inspectPairing(path: dest.path)
            self.pairingPath = dest.path
            self.pairingSummary = summary
            self.deviceProbe = nil
            persistState()
            self.statusMessage = "Pairing importado (\(summary.udid.prefix(12))…)"
        } catch {
            self.errorMessage = error.localizedDescription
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
        progressStage = "Conectando a lockdownd (\(hostIp))…"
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
                    self.errorMessage = err.localizedDescription
                }
            }
        }
    }

    func importIPA(from pickedURL: URL) {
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
            self.selectedIpaURL = dest
            self.selectedIpaMeta = meta
            self.lastSignedIpaURL = nil
            self.statusMessage = "IPA cargado: \(meta.appName) \(meta.displayVersion)"
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    func login(email rawEmail: String, password: String) {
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

        settings.savedEmail = email
        settings.anisetteUrl = anisette
        persistState()

        let autoRevoke = settings.autoRevokeMaxCerts
        isBusy = true
        progressValue = 0.2
        progressStage = "Autenticando con Apple ID + Anisette…"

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
                        DispatchQueue.main.async {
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
            await MainActor.run {
                guard let self else { return }
                self.isBusy = false
                self.progressValue = 0
                self.progressStage = ""
                switch result {
                case .success(let info):
                    self.loginInfo = info
                    self.statusMessage = "Sesión iniciada como \(info.email)"
                    self.refreshDeveloperAssets()
                case .failure(let err):
                    self.errorMessage = err.localizedDescription
                }
            }
        }
    }

    func logout() {
        do {
            try RustBridge.logout()
            self.loginInfo = nil
            self.certificates = []
            self.appIdsPayload = nil
            self.statusMessage = "Sesión cerrada."
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    func resetAnisette() {
        do {
            try RustBridge.resetAnisette()
            self.statusMessage = "Estado Anisette reiniciado."
        } catch {
            self.errorMessage = error.localizedDescription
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
                    self.errorMessage = err.localizedDescription
                } else if case .failure(let err) = appIdsRes {
                    self.errorMessage = err.localizedDescription
                }
            }
        }
    }

    func revokeCertificate(_ cert: CertInfo) {
        isBusy = true
        progressStage = "Revocando certificado \(cert.serialNumber)…"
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
                case .failure(let err):
                    self.errorMessage = err.localizedDescription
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
                    self.errorMessage = err.localizedDescription
                }
            }
        }
    }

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

        isBusy = true
        progressValue = 0.05
        progressStage = "Preparando firmado…"

        Task.detached { [ipaPath = ipaURL.path, outPath = outURL.path] in
            let res = Result {
                try RustBridge.signIPA(
                    ipaPath: ipaPath,
                    outIpaPath: outPath,
                    increasedMemoryLimit: incMem
                ) { prog, stage in
                    DispatchQueue.main.async {
                        self.progressValue = prog
                        self.progressStage = stage
                    }
                }
            }
            await MainActor.run {
                self.isBusy = false
                self.progressValue = 0
                self.progressStage = ""
                switch res {
                case .success(let signed):
                    self.lastSignedIpaURL = URL(fileURLWithPath: signed.signedIpaPath)
                    self.statusMessage = "IPA firmado listo para exportar: \(signed.appName)"
                case .failure(let err):
                    self.errorMessage = err.localizedDescription
                }
            }
        }
    }

    func installIPA(ipaPath: String, meta: IpaMetadata?, increasedMemoryLimit: Bool) {
        guard loginInfo != nil else {
            self.errorMessage = "Inicia sesión con tu Apple ID en la pestaña Cuenta."
            return
        }
        guard let pairingPath else {
            self.errorMessage = "Importa tu .mobiledevicepairing en Ajustes y activa StosVPN/WireGuard."
            return
        }
        let hostIp: String
        do {
            hostIp = try Validators.validateHostIP(settings.hostIp)
        } catch {
            self.errorMessage = error.localizedDescription
            return
        }

        isBusy = true
        progressValue = 0.05
        progressStage = "Iniciando firmado e instalación…"

        Task.detached {
            let res = Result {
                try RustBridge.installIPA(
                    ipaPath: ipaPath,
                    pairingPath: pairingPath,
                    hostIp: hostIp,
                    increasedMemoryLimit: increasedMemoryLimit
                ) { prog, stage in
                    DispatchQueue.main.async {
                        self.progressValue = prog
                        self.progressStage = stage
                    }
                }
            }
            await MainActor.run {
                self.isBusy = false
                self.progressValue = 0
                self.progressStage = ""
                switch res {
                case .success(let installed):
                    let record = InstalledAppRecord(
                        bundleId: installed.bundleId,
                        appName: installed.appName,
                        version: meta?.displayVersion ?? "1.0",
                        ipaLocalPath: ipaPath,
                        signedAt: Date(),
                        validityDays: 7,
                        increasedMemoryLimit: increasedMemoryLimit
                    )
                    if let updated = try? self.store.upsertInstalledApp(record) {
                        self.installedApps = updated.installedApps
                    }
                    self.statusMessage = "\(installed.appName) instalada en \(installed.deviceName)"
                case .failure(let err):
                    self.errorMessage = err.localizedDescription
                }
            }
        }
    }

    func refreshInstalledApp(_ record: InstalledAppRecord) {
        guard FileManager.default.fileExists(atPath: record.ipaLocalPath) else {
            self.errorMessage = "No se encontró el .ipa local para \(record.appName). Reimpórtalo en Instalar."
            return
        }
        let meta = try? RustBridge.inspectIPA(path: record.ipaLocalPath)
        installIPA(
            ipaPath: record.ipaLocalPath,
            meta: meta,
            increasedMemoryLimit: record.increasedMemoryLimit
        )
    }

    func removeInstalledRecord(_ record: InstalledAppRecord) {
        if let updated = try? store.removeInstalledApp(bundleId: record.bundleId) {
            self.installedApps = updated.installedApps
        }
    }
}
