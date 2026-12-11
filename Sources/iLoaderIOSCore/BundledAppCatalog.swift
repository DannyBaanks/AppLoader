import Foundation

/// Definición de una aplicación incluida (bundled) dentro del IPA de AppLoader.
///
/// Las apps incluidas viajan dentro del propio `.app` de AppLoader (inyectadas por
/// `scripts/build-ipa.sh` desde `bundledapps/`) y se instalan o restauran con el
/// flujo nativo on-device de AppLoader (firma `isideload` + AFC + `installation_proxy`),
/// sin PC y con la renovación rápida vía `misagent`.
public struct BundledAppDef: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    /// Bundle ID del IPA sin sufijo de equipo. `isideload` registra la app como
    /// `{bundle}.{team}` al firmar, la misma convención que usa el daemon de la PC
    /// (iphone-control) para la misma app: ambas vías mantienen la identidad instalada.
    public let sourceBundleId: String
    /// Nombre del archivo `.ipa` dentro del `.app` de AppLoader.
    public let ipaBundleFileName: String
    /// Nombre con el que se copia en `Documents/iLoaderIOS/IPAs` antes de instalar.
    public let stagedIpaFileName: String
    /// Nota visible en UI sobre por qué esta app va incluida.
    public let note: String

    public init(
        id: String,
        displayName: String,
        sourceBundleId: String,
        ipaBundleFileName: String,
        stagedIpaFileName: String,
        note: String
    ) {
        self.id = id
        self.displayName = displayName
        self.sourceBundleId = sourceBundleId
        self.ipaBundleFileName = ipaBundleFileName
        self.stagedIpaFileName = stagedIpaFileName
        self.note = note
    }
}

public enum BundledAppCatalog {
    /// WebDriverAgent: control de UI del iPhone usado por el daemon de la PC
    /// (iphone-control). Se incluye para que el propio teléfono pueda reinstalarla
    /// y re-firmarla en segundos sin depender de la computadora.
    public static let wda = BundledAppDef(
        id: "wda",
        displayName: "WebDriverAgent",
        sourceBundleId: "com.facebook.WebDriverAgentRunner.xctrunner",
        ipaBundleFileName: "WDA-unsigned.ipa",
        stagedIpaFileName: "WDA-unsigned.ipa",
        note: "Control de UI para iphone-control. El daemon la lanza por XCTest con la DDI montada; AppLoader la instala y renueva on-device con la misma identidad ({bundle}.{team})."
    )

    public static var all: [BundledAppDef] {
        [wda]
    }

    /// Def incluida a la que corresponde un record de la biblioteca (nil si no es incluida).
    public static func def(forRecord record: InstalledAppRecord) -> BundledAppDef? {
        all.first { matches(record: record, def: $0) }
    }

    /// Record de la biblioteca que corresponde a una def incluida (nil si no está registrada).
    public static func record(for def: BundledAppDef, in apps: [InstalledAppRecord]) -> InstalledAppRecord? {
        apps.first { matches(record: $0, def: def) }
    }

    /// Defs incluidas sin record en la biblioteca: candidatas a restauración automática.
    public static func defsNeedingRestore(in apps: [InstalledAppRecord]) -> [BundledAppDef] {
        all.filter { record(for: $0, in: apps) == nil }
    }

    /// Coincide un record del store con una def usando las mismas convenciones que
    /// `select_app_ids_for_fast_refresh` en `rust-core`: id exacto, `{bid}.{team}`,
    /// `XTL-{team}.{bid}` o cualquier id que termine en `.{bid}`.
    /// Sin `teamId` disponible se relajan a: id exacto o sufijo `.{bid}`.
    public static func matches(record: InstalledAppRecord, def: BundledAppDef, teamId: String? = nil) -> Bool {
        let rid = record.bundleId
        let bid = def.sourceBundleId
        if rid == bid { return true }
        if let team = teamId {
            if rid == "\(bid).\(team)" { return true }
            if rid == "XTL-\(team).\(bid)" { return true }
        }
        return rid.hasSuffix(".\(bid)")
    }
}
