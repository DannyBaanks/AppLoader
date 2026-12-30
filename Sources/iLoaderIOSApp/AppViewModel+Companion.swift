import UIKit
import iLoaderIOSCore

// MARK: - AppLoader 2: segunda ventana para las apps con icono en Inicio

extension AppViewModel {
    private static let payloadKey = "companionPayload"
    private static let probe = URL(string: Companion.scheme + "://")!

    var isCompanionInstalled: Bool { UIApplication.shared.canOpenURL(Self.probe) }

    /// AppLoader cambió después de hacer la copia.
    var companionNeedsUpdate: Bool {
        isCompanionInstalled && UserDefaults.standard.string(forKey: Self.payloadKey) != ownPayload
    }

    var companionStatus: String {
        guard isCompanionInstalled else { return "No creada" }
        return companionNeedsUpdate ? "Hay que actualizarla" : "Lista"
    }

    private var ownPayload: String {
        Bundle.main.object(forInfoDictionaryKey: "AppLoaderPayloadSHA256") as? String ?? ""
    }

    func installCompanion() {
        guard !isBusy else { return }
        isBusy = true
        progressValue = 0.05
        progressStage = "\(Companion.name): preparando la copia…"
        let payload = ownPayload
        let ipa = ipasDir.appendingPathComponent("AppLoader2-\(payload.prefix(16)).ipa")
        Task {
            let built: Result<IpaMetadata, Error> = await Task.detached {
                Result {
                    try CompanionBuilder.build(to: ipa)
                    return try RustBridge.inspectIPA(path: ipa.path)
                }
            }.value
            isBusy = false
            progressValue = 0
            progressStage = ""
            switch built {
            case .failure(let error):
                errorMessage = "No se pudo preparar \(Companion.name). \(error.localizedDescription)"
            case .success(let meta):
                let outcome = await performSerializedInstallOrRenewal(
                    ipaPath: ipa.path, bundleIdHint: meta.bundleId, appNameHint: Companion.name,
                    versionHint: meta.displayVersion, increasedMemoryLimit: settings.increasedMemoryLimit,
                    isRenewal: false, isSelfApp: false, allowInteractive2FA: true)
                switch outcome {
                case .success:
                    UserDefaults.standard.set(payload, forKey: Self.payloadKey)
                    removeOldCompanionFiles(except: ipa.lastPathComponent)
                    statusMessage = "\(Companion.name) está lista. Los iconos de Inicio ya abren ahí."
                case .failure(let message):
                    errorMessage = message
                }
            }
        }
    }

    private func removeOldCompanionFiles(except current: String) {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: ipasDir.path)) ?? []
        for file in files where file.hasPrefix("AppLoader2-") && file != current {
            try? FileManager.default.removeItem(at: ipasDir.appendingPathComponent(file))
        }
    }

    /// Presta a AppLoader 2 la carpeta y los datos de esta app, y solo los de esta.
    func lendToCompanion(_ record: ContainerAppRecord) {
        guard let id = UUID(uuidString: record.dataUUID) else { return }
        Task {
            await stopGuest(record)
            do {
                let bundle = containerBundleURL(for: record)
                let data = containerDataURL(for: record)
                try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
                let grant = GuestGrant(
                    id: id, name: record.appName, folder: record.bundleFolderName, home: lcHomeDir.path,
                    paths: [bundle.path, data.path], permits: try [bundle, data].map { try GuestPermit.make($0) },
                    icon: GuestIcon.splashIcon(for: record, in: bundle))
                let link = try Companion.url(for: id, grant: grant)
                // El enlace puede llegar antes de que AppLoader termine de ponerse al frente.
                for _ in 0..<20 where UIApplication.shared.applicationState != .active {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                if !(await UIApplication.shared.open(link)) {
                    errorMessage = "No se pudo abrir \(Companion.name)."
                }
            } catch {
                errorMessage = "No se pudo abrir \(record.appName) en su ventana. \(error.localizedDescription)"
            }
        }
    }

    /// Firmar, actualizar, respaldar o eliminar necesita que ningún proceso use sus archivos.
    func isFreeFromCompanion(_ record: ContainerAppRecord) -> Bool {
        guard let id = UUID(uuidString: record.dataUUID), GuestBeacon.isOpen(id, in: .companion) else { return true }
        errorMessage = "\(record.appName) está abierta en \(Companion.name). Quita \(Companion.name) del selector de apps y vuelve a intentarlo."
        return false
    }
}
