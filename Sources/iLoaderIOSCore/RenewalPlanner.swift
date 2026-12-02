import Foundation

public enum RenewalThresholdHours: Int, Codable, CaseIterable, Identifiable, Sendable {
    case h24 = 24
    case h48 = 48
    case h72 = 72

    public var id: Int { rawValue }

    public var label: String {
        "\(rawValue) horas antes"
    }

    public var timeInterval: TimeInterval {
        TimeInterval(rawValue * 3600)
    }
}

public struct RenewalSettings: Codable, Equatable, Sendable {
    /// Desactivado por defecto; requiere consentimiento explícito del usuario.
    public var enabled: Bool
    public var consentGrantedAt: Date?
    public var thresholdHours: RenewalThresholdHours
    public var notificationsEnabled: Bool

    public init(
        enabled: Bool = false,
        consentGrantedAt: Date? = nil,
        thresholdHours: RenewalThresholdHours = .h48,
        notificationsEnabled: Bool = true
    ) {
        self.enabled = enabled
        self.consentGrantedAt = consentGrantedAt
        self.thresholdHours = thresholdHours
        self.notificationsEnabled = notificationsEnabled
    }
}

public enum RenewalOutcome: Codable, Equatable, Sendable {
    case never
    case succeeded
    case failed(String)
    case skipped(String)
    case pendingSelfVerification

    public var displayLabel: String {
        switch self {
        case .never:
            return "Sin intentos previos"
        case .succeeded:
            return "Renovación completada"
        case .failed(let reason):
            return "Error: \(reason)"
        case .skipped(let reason):
            return "Omitida: \(reason)"
        case .pendingSelfVerification:
            return "Verificando autorrenovación tras reinicio…"
        }
    }

    public var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

public struct SelfRenewalCheckpoint: Codable, Equatable, Sendable {
    public let bundleId: String
    public let previousExpiresAt: Date
    public let attemptedAt: Date

    public init(bundleId: String, previousExpiresAt: Date, attemptedAt: Date = Date()) {
        self.bundleId = bundleId
        self.previousExpiresAt = previousExpiresAt
        self.attemptedAt = attemptedAt
    }
}

public enum SelfRenewalVerificationResult: Equatable, Sendable {
    case confirmed(newExpiresAt: Date)
    case unchanged(currentExpiresAt: Date)
    case profileUnreadable
}

public enum RenewalPlanner {
    /// Devuelve las apps autorizadas cuya firma vence dentro del umbral configurado.
    /// Ordena las apps normales primero y deja `isSelfApp` (iLoader) AL FINAL para que
    /// reemplazar el ejecutable de iLoader no interrumpa la renovación del resto.
    public static func dueApps(
        apps: [InstalledAppRecord],
        settings: RenewalSettings,
        now: Date = Date(),
        ignoreGlobalToggle: Bool = false
    ) -> [InstalledAppRecord] {
        if !ignoreGlobalToggle && !settings.enabled {
            return []
        }
        let due = apps.filter { app in
            guard app.autoRenewAuthorized else { return false }
            let remaining = app.expiresAt.timeIntervalSince(now)
            return remaining <= settings.thresholdHours.timeInterval
        }
        return orderForExecution(due)
    }

    /// Ordena un lote de apps dejando `isSelfApp` al final.
    public static func orderForExecution(_ apps: [InstalledAppRecord]) -> [InstalledAppRecord] {
        apps.sorted { lhs, rhs in
            if lhs.isSelfApp != rhs.isSelfApp {
                return !lhs.isSelfApp
            }
            return lhs.expiresAt < rhs.expiresAt
        }
    }

    /// Calcula la siguiente fecha sugerida de comprobación para una app.
    public static func nextCheckDate(
        for app: InstalledAppRecord,
        settings: RenewalSettings,
        now: Date = Date()
    ) -> Date {
        let thresholdDate = app.expiresAt.addingTimeInterval(-settings.thresholdHours.timeInterval)
        if thresholdDate > now {
            return thresholdDate
        }
        // Si ya está dentro de la ventana de renovación, reintentar en 4 horas (oportunista)
        return now.addingTimeInterval(4 * 3600)
    }

    /// Calcula la fecha más temprana para pedir a `BGTaskScheduler` la siguiente ventana oportunista.
    public static func earliestBackgroundCheckDate(
        apps: [InstalledAppRecord],
        settings: RenewalSettings,
        now: Date = Date()
    ) -> Date? {
        guard settings.enabled else { return nil }
        let authorized = apps.filter { $0.autoRenewAuthorized }
        guard !authorized.isEmpty else { return nil }
        let dates = authorized.map { nextCheckDate(for: $0, settings: settings, now: now) }
        guard let earliest = dates.min() else { return nil }
        // Nunca pedir menos de 15 minutos en el futuro a iOS BGTaskScheduler
        let minDate = now.addingTimeInterval(15 * 60)
        return max(earliest, minDate)
    }

    /// Combina la fecha almacenada (p. ej. tras renovación rápida vía `misagent`, que actualiza
    /// el almacén del sistema sin reescribir `embedded.mobileprovision` dentro del bundle)
    /// con la fecha del `embedded.mobileprovision` del bundle instalado.
    /// Solo adopta `embedded` si el registro aún no tenía fecha real de perfil o si `embedded`
    /// es más reciente (p. ej. tras reinstalar el `.ipa` completo).
    public static func mergedSelfExpirationDate(
        storedExpiresAt: Date,
        storedIsFromProfile: Bool,
        embeddedExpiresAt: Date
    ) -> Date {
        if !storedIsFromProfile || embeddedExpiresAt > storedExpiresAt {
            return embeddedExpiresAt
        }
        return storedExpiresAt
    }

    /// Verifica tras un relanzamiento de iLoader si la autorrenovación realmente actualizó
    /// `embedded.mobileprovision` con una fecha de expiración posterior.
    public static func verifySelfRenewal(
        checkpoint: SelfRenewalCheckpoint,
        currentProfile: ProvisioningProfileInfo?
    ) -> SelfRenewalVerificationResult {
        guard let profile = currentProfile else {
            return .profileUnreadable
        }
        // Exigimos que la nueva fecha sea estrictamente mayor (> 60s) que la anterior
        if profile.expirationDate.timeIntervalSince(checkpoint.previousExpiresAt) > 60 {
            return .confirmed(newExpiresAt: profile.expirationDate)
        }
        return .unchanged(currentExpiresAt: profile.expirationDate)
    }

    /// Determina qué aplicaciones contenidas necesitan refirmado JIT-less cuando el certificado
    /// activo del equipo cambió, fue revocado o la app nunca se firmó con el certificado actual.
    /// Evita refirmar invitados cuya firma siga siendo válida con el certificado vigente.
    public static func containerAppsNeedingResign(
        containers: [ContainerAppRecord],
        activeCertSerial: String?
    ) -> [ContainerAppRecord] {
        containers.filter { $0.needsResign(activeCertSerial: activeCertSerial) }
    }

    /// Marca los contenedores desactualizados cuando cambia el certificado activo del host,
    /// conservando intactos los que ya están firmados con el certificado vigente.
    public static func reconcileContainerSignatures(
        containers: [ContainerAppRecord],
        activeCertSerial: String?
    ) -> [ContainerAppRecord] {
        guard let active = activeCertSerial, !active.isEmpty else {
            return containers
        }
        return containers.map { app in
            var copy = app
            if let signed = app.signedCertSerial, !signed.isEmpty {
                if signed.caseInsensitiveCompare(active) != .orderedSame {
                    copy.status = .needsResign("El certificado activo cambió (\(active.prefix(8))…)")
                } else if case .needsResign = copy.status {
                    copy.status = .ready
                }
            } else {
                copy.status = .needsResign("Sin firma JIT-less verificada")
            }
            return copy
        }
    }
}
