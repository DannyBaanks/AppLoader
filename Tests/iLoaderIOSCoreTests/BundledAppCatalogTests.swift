import Foundation
import XCTest
@testable import iLoaderIOSCore

final class BundledAppCatalogTests: XCTestCase {
    private func record(bundleId: String) -> InstalledAppRecord {
        InstalledAppRecord(
            bundleId: bundleId,
            appName: "Prueba",
            version: "1.0",
            ipaLocalPath: "/no/importa.ipa",
            expiresAt: Date().addingTimeInterval(3600),
            expiryIsFromProfile: false
        )
    }

    // MARK: - Catálogo

    func testCatalogDeclaresWDAWithExpectedIdentity() throws {
        let all = BundledAppCatalog.all
        XCTAssertEqual(all.count, 1)
        let wda = try XCTUnwrap(BundledAppCatalog.all.first { $0.id == "wda" })
        XCTAssertEqual(wda.sourceBundleId, "com.facebook.WebDriverAgentRunner.xctrunner")
        XCTAssertEqual(wda.ipaBundleFileName, "WDA-unsigned.ipa")
        XCTAssertEqual(wda.stagedIpaFileName, "WDA-unsigned.ipa")
        XCTAssertFalse(wda.displayName.isEmpty)
        XCTAssertFalse(wda.note.isEmpty)
    }

    // MARK: - Convenciones de bundle id (mirrors de select_app_ids_for_fast_refresh)

    func testMatchesExactUnsuffixedId() {
        // AppLoader guarda en el record el bundle id del IPA (sin sufijo), como
        // InstallResult.bundle_id = meta.bundle_id.
        let rec = record(bundleId: "com.facebook.WebDriverAgentRunner.xctrunner")
        XCTAssertTrue(BundledAppCatalog.matches(record: rec, def: BundledAppCatalog.wda))
    }

    func testMatchesSuffixedConventionsWithTeamId() {
        let team = "P6WK54T96J"
        let bid = BundledAppCatalog.wda.sourceBundleId
        // isideload: {bid}.{team} — la convención del daemon (iphone-control).
        XCTAssertTrue(BundledAppCatalog.matches(
            record: record(bundleId: "\(bid).\(team)"),
            def: BundledAppCatalog.wda,
            teamId: team
        ))
        // xtool: XTL-{team}.{bid}
        XCTAssertTrue(BundledAppCatalog.matches(
            record: record(bundleId: "XTL-\(team).\(bid)"),
            def: BundledAppCatalog.wda,
            teamId: team
        ))
    }

    func testMatchesWithoutTeamIdViaDotSuffix() {
        let bid = BundledAppCatalog.wda.sourceBundleId
        // Sin teamId: id exacto o cualquier id que termine en ".{bid}".
        XCTAssertTrue(BundledAppCatalog.matches(
            record: record(bundleId: "XTL-TEAM999.\(bid)"),
            def: BundledAppCatalog.wda
        ))
        XCTAssertFalse(BundledAppCatalog.matches(
            record: record(bundleId: "\(bid).P6WK54T96J"),
            def: BundledAppCatalog.wda
        ), "Sin teamId el sufijo {bid}.{team} no debe coincidir: un prefijo suyo no es el bid.")
    }

    func testDoesNotMatchUnrelatedApps() {
        XCTAssertFalse(BundledAppCatalog.matches(
            record: record(bundleId: "com.otra.app"),
            def: BundledAppCatalog.wda,
            teamId: "P6WK54T96J"
        ))
        XCTAssertFalse(BundledAppCatalog.matches(
            record: record(bundleId: "com.facebook.WebDriverAgentRunner.xctrunner.otra.cosa"),
            def: BundledAppCatalog.wda,
            teamId: "P6WK54T96J"
        ))
    }

    // MARK: - Restauración

    func testDefsNeedingRestoreEmptyWhenRecordExists() {
        let apps = [record(bundleId: "com.facebook.WebDriverAgentRunner.xctrunner")]
        XCTAssertTrue(BundledAppCatalog.defsNeedingRestore(in: apps).isEmpty)
        XCTAssertNotNil(BundledAppCatalog.record(for: BundledAppCatalog.wda, in: apps))
        XCTAssertNotNil(BundledAppCatalog.def(forRecord: apps[0]))
    }

    func testDefsNeedingRestoreContainsWDAWhenLibraryEmpty() {
        let missing = BundledAppCatalog.defsNeedingRestore(in: [])
        XCTAssertEqual(missing, [BundledAppCatalog.wda])
        XCTAssertNil(BundledAppCatalog.record(for: BundledAppCatalog.wda, in: []))
    }

    // MARK: - SideloadSettings forward-compat

    func testSideloadSettingsDecodesLegacyJSONWithoutAutoRestoreKey() throws {
        let legacy = """
        {"anisetteUrl":"https://mac-ani.jkcoxson.com","hostIp":"10.7.0.1","autoRevokeMaxCerts":false,"increasedMemoryLimit":false,"savedEmail":"d@example.com"}
        """
        let decoded = try JSONDecoder().decode(SideloadSettings.self, from: Data(legacy.utf8))
        XCTAssertTrue(decoded.autoRestoreBundledApps, "La clave ausente debe caer en el default (true).")
        XCTAssertEqual(decoded.savedEmail, "d@example.com")
    }

    func testSideloadSettingsRoundTripPreservesAutoRestoreBundledApps() throws {
        var settings = SideloadSettings()
        settings.autoRestoreBundledApps = false
        settings.savedEmail = "x@y.z"
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(SideloadSettings.self, from: data)
        XCTAssertFalse(decoded.autoRestoreBundledApps)
        XCTAssertEqual(decoded.savedEmail, "x@y.z")
    }
}
