import Foundation
import XCTest
@testable import iLoaderIOSCore

final class iLoaderIOSCoreTests: XCTestCase {
    func testDecodeApiEnvelopeSuccessAndError() throws {
        let okJSON = """
        {"ok":true,"data":{"email":"user@icloud.com","teamId":"TEAM123","teamName":"Personal Team"}}
        """
        let login = try ApiEnvelope<LoginInfo>.decode(okJSON)
        XCTAssertEqual(login.email, "user@icloud.com")
        XCTAssertEqual(login.teamId, "TEAM123")
        XCTAssertEqual(login.teamName, "Personal Team")

        let errJSON = """
        {"ok":false,"error":"Credenciales inválidas"}
        """
        XCTAssertThrowsError(try ApiEnvelope<LoginInfo>.decode(errJSON)) { err in
            XCTAssertEqual(err as? CoreError, .backend("Credenciales inválidas"))
        }

        let nullDataJSON = """
        {"ok":true,"data":null}
        """
        XCTAssertNil(try ApiEnvelope<LoginInfo>.decodeOptional(nullDataJSON))
        XCTAssertNil(try ApiEnvelope<LoginInfo>.decodeOptional("{\"ok\":true}"))
    }

    func testDecodeIpaMetadataAndFormatting() throws {
        let json = """
        {"ok":true,"data":{"appName":"ISyWebKit","bundleId":"com.isyco.webkit","version":"42","shortVersion":"1.2.0","minOs":"16.0","executable":"ISyWebKit","sizeBytes":5242880}}
        """
        let meta = try ApiEnvelope<IpaMetadata>.decode(json)
        XCTAssertEqual(meta.displayVersion, "1.2.0 (42)")
        XCTAssertEqual(meta.formattedSize, "5.0 MB")
    }

    func testValidators() throws {
        XCTAssertEqual(try Validators.validateEmail("  Danny@Example.COM "), "danny@example.com")
        XCTAssertThrowsError(try Validators.validateEmail("invalido"))

        XCTAssertEqual(try Validators.normalizeAnisetteURL(""), "https://mac-ani.jkcoxson.com")
        XCTAssertEqual(try Validators.normalizeAnisetteURL("ani.iloader.app"), "https://ani.iloader.app")

        XCTAssertEqual(try Validators.validateHostIP(""), "10.7.0.1")
        XCTAssertEqual(try Validators.validateHostIP("192.168.1.44"), "192.168.1.44")
        XCTAssertThrowsError(try Validators.validateHostIP("999.1.1.1"))
        XCTAssertThrowsError(try Validators.validateHostIP("not-an-ip"))

        XCTAssertEqual(try Validators.sanitizeTwoFactorCode("123-456"), "123456")
        XCTAssertThrowsError(try Validators.sanitizeTwoFactorCode("12345"))

        XCTAssertEqual(Validators.sanitizeFilename("My App (v1).ipa"), "My_App__v1_.ipa")
    }

    func testErrorTranslatorHumanMessages() {
        let disk = ErrorTranslator.humanize("APIInternalError NSPOSIXErrorDomain Code=28 \"No space left on device\"")
        XCTAssertTrue(disk.contains("Sin espacio suficiente"))

        let threeApps = ErrorTranslator.humanize("maximum number of installed apps reached (3 apps)")
        XCTAssertTrue(threeApps.contains("límite de 3 apps"))

        let certs = ErrorTranslator.humanize("Your account already has the maximum number of certificates (7460)")
        XCTAssertTrue(certs.contains("no revoca certificados automáticamente"))

        let vpn = ErrorTranslator.humanize("Error transfiriendo por AFC: device socket io failed")
        XCTAssertTrue(vpn.contains("StosVPN"))

        let anisette = ErrorTranslator.humanize("HTTP 401 Unauthorized for https://gsa.apple.com/grandslam/MidService/finishMachineProvisioning")
        XCTAssertTrue(anisette.contains("Anisette"))

        let stripped = ErrorTranslator.humanize("Fallo raro\n├ /home/danny/.cargo/registry/src/isideload/foo.rs:12\nDetalle real")
        XCTAssertFalse(stripped.contains(".cargo/registry"))
        XCTAssertTrue(stripped.contains("Detalle real"))
    }

    func testProvisioningParserExtractsRealExpirationFromCMS() throws {
        var data = Data([0x30, 0x82, 0x04, 0x00, 0x06, 0x09])
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>AppIDName</key>
            <string>iLoaderIOS</string>
            <key>TeamIdentifier</key>
            <array><string>P6WK54T96J</string></array>
            <key>UUID</key>
            <string>11111111-2222-3333-4444-555555555555</string>
            <key>CreationDate</key>
            <date>2026-12-01T15:00:00Z</date>
            <key>ExpirationDate</key>
            <date>2026-12-08T15:00:00Z</date>
        </dict>
        </plist>
        """
        data.append(Data(xml.utf8))
        data.append(Data([0xA0, 0x82, 0x01, 0xFF]))

        let info = try XCTUnwrap(ProvisioningParser.parse(data: data))
        XCTAssertEqual(info.appIDName, "iLoaderIOS")
        XCTAssertEqual(info.teamIdentifier, "P6WK54T96J")
        XCTAssertEqual(info.uuid, "11111111-2222-3333-4444-555555555555")

        let expected = try XCTUnwrap(ProvisioningParser.parseISO8601("2026-12-08T15:00:00Z"))
        XCTAssertEqual(info.expirationDate, expected)
    }

    func testRenewalPlannerOptInThresholdsAndSelfAppLast() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let selfApp = InstalledAppRecord(
            bundleId: "dev.isyco.iloaderios",
            appName: "iLoader",
            version: "0.1.0",
            ipaLocalPath: "/tmp/iLoaderIOS.ipa",
            signedAt: now,
            expiresAt: now.addingTimeInterval(20 * 3600), // vence en 20h
            expiryIsFromProfile: true,
            autoRenewAuthorized: true,
            isSelfApp: true
        )
        let ytMusic = InstalledAppRecord(
            bundleId: "com.google.ios.youtubemusic",
            appName: "YouTube Music",
            version: "9.34.4",
            ipaLocalPath: "/tmp/ytm.ipa",
            signedAt: now,
            expiresAt: now.addingTimeInterval(36 * 3600), // vence en 36h
            expiryIsFromProfile: true,
            autoRenewAuthorized: true,
            isSelfApp: false
        )
        let unauthorized = InstalledAppRecord(
            bundleId: "dev.isyco.other",
            appName: "Other",
            version: "1.0",
            ipaLocalPath: "/tmp/other.ipa",
            signedAt: now,
            expiresAt: now.addingTimeInterval(10 * 3600),
            expiryIsFromProfile: true,
            autoRenewAuthorized: false,
            isSelfApp: false
        )

        // Desactivado por defecto => 0 apps pendientes
        let defaultSettings = RenewalSettings()
        XCTAssertFalse(defaultSettings.enabled)
        XCTAssertTrue(RenewalPlanner.dueApps(apps: [selfApp, ytMusic, unauthorized], settings: defaultSettings, now: now).isEmpty)

        // Activado con umbral 48h => ytMusic PRIMERO, selfApp AL FINAL, unauthorized excluida
        let enabled48 = RenewalSettings(enabled: true, consentGrantedAt: now, thresholdHours: .h48)
        let due48 = RenewalPlanner.dueApps(apps: [selfApp, ytMusic, unauthorized], settings: enabled48, now: now)
        XCTAssertEqual(due48.map(\.bundleId), ["com.google.ios.youtubemusic", "dev.isyco.iloaderios"])

        // Con umbral 24h => solo selfApp (20h <= 24h), ytMusic (36h) aún no vence
        let enabled24 = RenewalSettings(enabled: true, consentGrantedAt: now, thresholdHours: .h24)
        let due24 = RenewalPlanner.dueApps(apps: [selfApp, ytMusic, unauthorized], settings: enabled24, now: now)
        XCTAssertEqual(due24.map(\.bundleId), ["dev.isyco.iloaderios"])
    }

    func testSelfRenewalPostRelaunchVerification() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let oldExpiry = t0.addingTimeInterval(24 * 3600)
        let newExpiry = t0.addingTimeInterval(7 * 86400)
        let checkpoint = SelfRenewalCheckpoint(bundleId: "dev.isyco.iloaderios", previousExpiresAt: oldExpiry, attemptedAt: t0)

        let renewedProfile = ProvisioningProfileInfo(
            appIDName: "iLoaderIOS",
            teamIdentifier: "P6WK54T96J",
            creationDate: t0,
            expirationDate: newExpiry,
            uuid: "new-uuid"
        )
        XCTAssertEqual(
            RenewalPlanner.verifySelfRenewal(checkpoint: checkpoint, currentProfile: renewedProfile),
            .confirmed(newExpiresAt: newExpiry)
        )

        let staleProfile = ProvisioningProfileInfo(
            appIDName: "iLoaderIOS",
            teamIdentifier: "P6WK54T96J",
            creationDate: t0,
            expirationDate: oldExpiry,
            uuid: "old-uuid"
        )
        XCTAssertEqual(
            RenewalPlanner.verifySelfRenewal(checkpoint: checkpoint, currentProfile: staleProfile),
            .unchanged(currentExpiresAt: oldExpiry)
        )
        XCTAssertEqual(
            RenewalPlanner.verifySelfRenewal(checkpoint: checkpoint, currentProfile: nil),
            .profileUnreadable
        )
    }

    func testExpiryAndLibraryStoreRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("iloader-core-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = AppLibraryStore(directory: tmp)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let rec = InstalledAppRecord(
            bundleId: "com.isyco.music",
            appName: "ISyMusic",
            version: "1.0",
            ipaLocalPath: "/tmp/ISyMusic.ipa",
            signedAt: now,
            validityDays: 7,
            increasedMemoryLimit: true,
            autoRenewAuthorized: true
        )
        XCTAssertEqual(rec.remainingDays(from: now), 7)
        XCTAssertFalse(rec.isExpired(at: now))
        XCTAssertTrue(rec.isExpired(at: now.addingTimeInterval(8 * 86400)))

        let state1 = try store.upsertInstalledApp(rec)
        XCTAssertEqual(state1.installedApps.count, 1)

        let reloaded = store.load()
        XCTAssertEqual(reloaded.installedApps.first?.bundleId, "com.isyco.music")
        XCTAssertEqual(reloaded.installedApps.first?.increasedMemoryLimit, true)
        XCTAssertEqual(reloaded.installedApps.first?.autoRenewAuthorized, true)

        let state2 = try store.removeInstalledApp(bundleId: "com.isyco.music")
        XCTAssertTrue(state2.installedApps.isEmpty)
    }

    func testFastRefreshResultDecodingAndSelfExpiryMerge() throws {
        let multiProfileJSON = """
        {"ok":true,"data":{"refreshed":true,"bundleId":"com.google.ios.youtubemusic","matchedAppId":"com.google.ios.youtubemusic.TEAM","matchedAppIds":["com.google.ios.youtubemusic.TEAM","com.google.ios.youtubemusic.TEAM.ShareExtension"],"profilesInstalled":2,"deviceName":"iPhone danny","deviceUdid":"UDID","profileBytes":21400,"expiresAt":"2026-12-08T22:00:00Z"}}
        """
        let multi = try ApiEnvelope<FastRefreshResult>.decode(multiProfileJSON)
        XCTAssertEqual(multi.profilesInstalled, 2)
        XCTAssertEqual(multi.matchedAppIds.count, 2)

        let legacyJSON = """
        {"ok":true,"data":{"refreshed":true,"bundleId":"dev.isyco.iloaderios","matchedAppId":"XTL-TEAM.dev.isyco.iloaderios","deviceName":"iPhone danny","deviceUdid":"UDID","profileBytes":10700,"expiresAt":"2026-12-08T22:00:00Z"}}
        """
        let legacy = try ApiEnvelope<FastRefreshResult>.decode(legacyJSON)
        XCTAssertEqual(legacy.profilesInstalled, 1)
        XCTAssertEqual(legacy.matchedAppIds, ["XTL-TEAM.dev.isyco.iloaderios"])

        let embeddedOld = Date(timeIntervalSince1970: 1_700_000_000)
        let fastRefreshedNew = embeddedOld.addingTimeInterval(3 * 86400)
        let embeddedNewerReinstall = embeddedOld.addingTimeInterval(6 * 86400)

        // Tras Fast Refresh vía misagent, no debe retroceder a la fecha vieja del embedded.mobileprovision
        XCTAssertEqual(
            RenewalPlanner.mergedSelfExpirationDate(
                storedExpiresAt: fastRefreshedNew,
                storedIsFromProfile: true,
                embeddedExpiresAt: embeddedOld
            ),
            fastRefreshedNew
        )
        // Tras reinstalación completa con embedded más reciente, sí adopta la nueva fecha
        XCTAssertEqual(
            RenewalPlanner.mergedSelfExpirationDate(
                storedExpiresAt: fastRefreshedNew,
                storedIsFromProfile: true,
                embeddedExpiresAt: embeddedNewerReinstall
            ),
            embeddedNewerReinstall
        )
        // Si la fecha almacenada no provenía de un perfil real, adopta embedded
        XCTAssertEqual(
            RenewalPlanner.mergedSelfExpirationDate(
                storedExpiresAt: fastRefreshedNew,
                storedIsFromProfile: false,
                embeddedExpiresAt: embeddedOld
            ),
            embeddedOld
        )
    }
}
