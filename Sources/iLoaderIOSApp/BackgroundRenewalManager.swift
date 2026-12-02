import BackgroundTasks
import Foundation
import iLoaderIOSCore

/// Coordina tareas oportunistas de iOS (`BGAppRefreshTask` y `BGProcessingTask`).
/// iOS exige registrar los handlers durante `didFinishLaunchingWithOptions` (antes de que
/// termine el arranque); nunca promete ejecución periódica garantizada.
final class BackgroundRenewalManager {
    static let shared = BackgroundRenewalManager()

    static let refreshTaskID = "dev.isyco.iloaderios.refresh"
    static let processingTaskID = "dev.isyco.iloaderios.processing"

    private var registered = false
    private weak var viewModel: AppViewModel?

    private init() {}

    /// Debe llamarse únicamente dentro de `UIApplicationDelegate.application(_:didFinishLaunchingWithOptions:)`.
    func registerHandlers() {
        guard !registered else { return }
        registered = true

        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTaskID, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleBackgroundTask(refreshTask)
        }

        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.processingTaskID, using: nil) { task in
            guard let procTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleBackgroundTask(procTask)
        }
    }

    func attach(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    func scheduleNextIfNeeded(apps: [InstalledAppRecord], settings: RenewalSettings) {
        guard registered else { return }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskID)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.processingTaskID)

        guard let earliest = RenewalPlanner.earliestBackgroundCheckDate(apps: apps, settings: settings) else {
            return
        }

        let refreshReq = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        refreshReq.earliestBeginDate = earliest
        try? BGTaskScheduler.shared.submit(refreshReq)

        let procReq = BGProcessingTaskRequest(identifier: Self.processingTaskID)
        procReq.earliestBeginDate = earliest
        procReq.requiresNetworkConnectivity = true
        procReq.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(procReq)
    }

    private func handleBackgroundTask(_ task: BGTask) {
        guard let vm = self.viewModel else {
            task.setTaskCompleted(success: false)
            return
        }

        let work = Task {
            let ok = await vm.runOpportunisticRenewal(triggerLabel: "Segundo plano (iOS)")
            await MainActor.run {
                self.scheduleNextIfNeeded(apps: vm.installedApps, settings: vm.renewalSettings)
            }
            task.setTaskCompleted(success: ok)
        }

        task.expirationHandler = {
            work.cancel()
        }
    }
}
