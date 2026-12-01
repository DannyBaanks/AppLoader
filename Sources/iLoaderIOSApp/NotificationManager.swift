import Foundation
import UserNotifications
import iLoaderIOSCore

/// Gestiona notificaciones locales de vencimiento próximo y de errores de renovación.
/// Nunca presenta una notificación programada como una renovación ya ejecutada.
enum NotificationManager {
    private static let expiryPrefix = "iloader.expiry."

    static func requestPermission() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge]
            )
        } catch {
            return false
        }
    }

    static func rescheduleExpiryNotifications(
        apps: [InstalledAppRecord],
        settings: RenewalSettings
    ) {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let idsToRemove = requests
                .map(\.identifier)
                .filter { $0.hasPrefix(expiryPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: idsToRemove)

            guard settings.notificationsEnabled else { return }
            let now = Date()

            for app in apps {
                let thresholdDate = app.expiresAt.addingTimeInterval(-settings.thresholdHours.timeInterval)
                if thresholdDate > now {
                    let content = UNMutableNotificationContent()
                    content.title = "Firma próxima a vencer: \(app.appName)"
                    content.body = "Vence en \(settings.thresholdHours.rawValue) h. Abre AppLoader con LocalDevVPN activo para renovar (esta alerta no equivale a una renovación completada)."
                    content.sound = .default

                    let interval = max(60, thresholdDate.timeIntervalSince(now))
                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
                    let req = UNNotificationRequest(
                        identifier: "\(expiryPrefix)\(app.bundleId).threshold",
                        content: content,
                        trigger: trigger
                    )
                    center.add(req, withCompletionHandler: nil)
                }

                let sixHoursBefore = app.expiresAt.addingTimeInterval(-6 * 3600)
                if sixHoursBefore > now {
                    let content = UNMutableNotificationContent()
                    content.title = "Último aviso de firma: \(app.appName)"
                    content.body = "La firma expira en menos de 6 horas. Abre iLoader para renovar."
                    content.sound = .default

                    let interval = max(60, sixHoursBefore.timeIntervalSince(now))
                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
                    let req = UNNotificationRequest(
                        identifier: "\(expiryPrefix)\(app.bundleId).urgent",
                        content: content,
                        trigger: trigger
                    )
                    center.add(req, withCompletionHandler: nil)
                }
            }
        }
    }

    static func notifyRenewalFailure(appName: String, reason: String) {
        let content = UNMutableNotificationContent()
        content.title = "No se pudo renovar \(appName)"
        content.body = reason
        content.sound = .default

        let req = UNNotificationRequest(
            identifier: "iloader.fail.\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    static func notifySelfRenewalConfirmed(appName: String) {
        let content = UNMutableNotificationContent()
        content.title = "Autorrenovación verificada"
        content.body = "El perfil de aprovisionamiento de \(appName) se actualizó correctamente."
        content.sound = .default

        let req = UNNotificationRequest(
            identifier: "iloader.selfok.\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
}
