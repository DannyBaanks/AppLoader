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
        XCTAssertTrue(vpn.contains("LocalDevVPN"))

        let anisette = ErrorTranslator.humanize("HTTP 401 Unauthorized for https://gsa.apple.com/grandslam/MidService/finishMachineProvisioning")
        XCTAssertTrue(anisette.contains("Anisette"))

        // La causa va en el segundo nivel del reporte: antes se perdía detrás de una línea «│».
        let chained = ErrorTranslator.humanize("Error al iniciar sesión en Apple ID:\n ● Failed to log in to Apple ID\n ├ /home/u/.cargo/registry/src/isideload/a.rs:206\n │\n ● HTTP 503 Service Unavailable for https://example.invalid/?account=private\n ╰ b.rs:1")
        XCTAssertEqual(chained, "Inicio de sesión con Apple ID (HTTP 503). El servicio devolvió un error. Inténtalo más tarde.")

        let deep = ErrorTranslator.humanize("Error A\n ● Paso B\n │\n ● Paso C\n ├ x.rs:1\n │\n ● HTTP 502 Bad Gateway\n ╰ b.rs:1")
        XCTAssertEqual(deep, "Error A — Paso B — HTTP 502 Bad Gateway")

        let throttled = ErrorTranslator.humanize("Failed to log in to Apple ID\n ● Received 429 Too Many Requests, no retries left")
        XCTAssertTrue(throttled.contains("Espera un rato"))

        let stripped = ErrorTranslator.humanize("Fallo raro\n├ /home/user/.cargo/registry/src/isideload/foo.rs:12\nDetalle real")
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
            <array><string>TEAM123456</string></array>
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
        XCTAssertEqual(info.teamIdentifier, "TEAM123456")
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
            teamIdentifier: "TEAM123456",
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
            teamIdentifier: "TEAM123456",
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

    func testContainerCompatibilityReconciliationAndSlotAllocation() throws {
        let encryptedMeta = IpaMetadata(
            appName: "EncryptedApp",
            bundleId: "com.apple.storeapp",
            version: "1",
            shortVersion: "1.0",
            minOs: "16.0",
            executable: "EncryptedApp",
            sizeBytes: 1_000_000,
            isEncryptedFairplay: true
        )
        let encReport = IpaCompatibilityReport.evaluate(meta: encryptedMeta, deviceIOSVersion: "18.1")
        XCTAssertFalse(encReport.native.supported)
        XCTAssertFalse(encReport.container.supported)
        XCTAssertNotNil(encReport.container.blockingReason)

        let cleanMeta = IpaMetadata(
            appName: "HelloGuest",
            bundleId: "dev.isyco.helloguest",
            version: "1",
            shortVersion: "1.0",
            minOs: "16.0",
            executable: "HelloGuest",
            sizeBytes: 512_000,
            hasExtensions: true,
            extensionNames: ["Widget.appex"],
            isEncryptedFairplay: false
        )
        let okReport = IpaCompatibilityReport.evaluate(meta: cleanMeta, deviceIOSVersion: "18.1")
        XCTAssertTrue(okReport.native.supported)
        XCTAssertTrue(okReport.container.supported)
        XCTAssertFalse(okReport.container.warnings.isEmpty)

        XCTAssertEqual(ContainerSlotAllocator.nextKeychainGroupId(used: [1, 2, 4]), 3)
        XCTAssertEqual(ContainerSlotAllocator.bundleFolderName(bundleId: "dev.isyco.demo"), "dev.isyco.demo.app")

        // Reconciliation: only guests whose cert serial differs from active cert need re-sign
        let validGuest = ContainerAppRecord(
            bundleId: "dev.isyco.valid",
            appName: "ValidGuest",
            version: "1.0",
            bundleFolderName: "dev.isyco.valid.app",
            signedCertSerial: "AABBCC11"
        )
        let staleGuest = ContainerAppRecord(
            bundleId: "dev.isyco.stale",
            appName: "StaleGuest",
            version: "1.0",
            bundleFolderName: "dev.isyco.stale.app",
            signedCertSerial: "OLD00001"
        )
        let reconciled = RenewalPlanner.reconcileContainerSignatures(
            containers: [validGuest, staleGuest],
            activeCertSerial: "AABBCC11"
        )
        XCTAssertEqual(reconciled[0].status, .ready)
        XCTAssertTrue(reconciled[1].needsResign(activeCertSerial: "AABBCC11"))
        XCTAssertEqual(
            RenewalPlanner.containerAppsNeedingResign(containers: reconciled, activeCertSerial: "AABBCC11").map(\.bundleId),
            ["dev.isyco.stale"]
        )
    }

    func testContainerStorePersistenceAndJournalRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("iloader_container_store_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = AppLibraryStore(directory: tmp)
        let guest = ContainerAppRecord(
            bundleId: "dev.isyco.guestdemo",
            appName: "Guest Demo",
            version: "1.0.0",
            bundleFolderName: "dev.isyco.guestdemo.app",
            dataUUID: "11111111-2222-3333-4444-555555555555",
            keychainGroupId: 2,
            signedCertSerial: "CERT1234",
            signedTeamId: "TEAM1234",
            sizeBytes: 2_097_152
        )
        let s1 = try store.upsertContainerApp(guest)
        XCTAssertEqual(s1.containerApps.count, 1)
        XCTAssertEqual(s1.containerApps.first?.dataUUID, "11111111-2222-3333-4444-555555555555")

        var updatedState = store.load()
        updatedState.pendingJournal = OperationJournalEntry(
            operationKind: "container_import",
            targetBundleId: "dev.isyco.guestdemo",
            targetName: "Guest Demo",
            modality: .container,
            stage: "signing_jitless"
        )
        updatedState.lastKnownCertSerial = "CERT1234"
        try store.save(updatedState)

        let reloaded = store.load()
        XCTAssertEqual(reloaded.containerApps.first?.keychainGroupId, 2)
        XCTAssertEqual(reloaded.pendingJournal?.stage, "signing_jitless")
        XCTAssertEqual(reloaded.lastKnownCertSerial, "CERT1234")

        let s2 = try store.removeContainerApp(bundleFolderName: "dev.isyco.guestdemo.app")
        XCTAssertTrue(s2.containerApps.isEmpty)
    }

    func testMusicModelsAndMetadataDTORoundTrip() throws {
        let track = Track(
            id: "local-1234",
            title: "Fly Chill",
            artist: "Cráneo",
            album: "Música",
            durationMs: 185_000,
            format: "m4a",
            sizeBytes: 4_200_000,
            relativePath: "Cráneo - Fly Chill.m4a",
            rootFolderName: "Música"
        )
        XCTAssertEqual(track.formattedDuration, "3:05")
        XCTAssertEqual(track.displayArtist, "Cráneo")

        let state = PlayerPersistedState.default
        let stateData = try JSONEncoder().encode(state)
        let decodedState = try JSONDecoder().decode(PlayerPersistedState.self, from: stateData)
        XCTAssertEqual(decodedState, state)
        XCTAssertEqual(RepeatMode.off.next, .all)
        XCTAssertEqual(RepeatMode.all.next, .one)
        XCTAssertEqual(RepeatMode.one.next, .off)

        let rustJson = """
        {
          "ok": true,
          "data": {
            "rows": [],
            "summary": "1 archivos · 1 listos · 0 a revisar",
            "total": 1,
            "ready": 1,
            "review": 0,
            "unmatched": 0,
            "coverChoice": 0,
            "providersUsed": ["itunes", "deezer"],
            "online": true
          }
        }
        """
        let plan = try ApiEnvelope<MusicPlanResponse>.decode(rustJson)
        XCTAssertEqual(plan.total, 1)
        XCTAssertEqual(plan.ready, 1)
        XCTAssertEqual(plan.providersUsed, ["itunes", "deezer"])
        XCTAssertTrue(plan.online)
    }

    func testYouTubeTunnelDTODecoding() throws {
        let playlistJson = """
        {
          "ok": true,
          "data": {
            "title": "Me gusta de YouTube Music",
            "kind": "playlist",
            "total": 2,
            "entries": [
              {
                "id": "kJQP7kiw5Fk",
                "title": "Luis Fonsi - Despacito ft. Daddy Yankee (Official Music Video)",
                "cleanName": "Luis Fonsi - Despacito ft. Daddy Yankee",
                "url": "https://www.youtube.com/watch?v=kJQP7kiw5Fk",
                "channel": "LuisFonsiVEVO",
                "durationSecs": 282.0,
                "thumbnailUrl": "https://i.ytimg.com/vi/kJQP7kiw5Fk/hqdefault.jpg",
                "index": 1,
                "available": true,
                "kind": {
                  "label": "music",
                  "confidence": 95,
                  "evidence": ["Categoría Música"]
                }
              }
            ]
          }
        }
        """
        let info = try ApiEnvelope<YtPlaylistInfo>.decode(playlistJson)
        XCTAssertEqual(info.title, "Me gusta de YouTube Music")
        XCTAssertEqual(info.entries.count, 1)
        XCTAssertEqual(info.entries[0].formattedDuration, "4:42")
        XCTAssertTrue(info.entries[0].kind.isLikelyMusic)
        XCTAssertEqual(info.entries[0].kind.displayBadge, "Música")

        let dlJson = """
        {
          "ok": true,
          "data": {
            "videoId": "kJQP7kiw5Fk",
            "title": "Despacito",
            "channel": "LuisFonsiVEVO",
            "cleanName": "Luis Fonsi - Despacito",
            "durationSecs": 282.0,
            "thumbnailUrl": "https://i.ytimg.com/vi/kJQP7kiw5Fk/hqdefault.jpg",
            "mimeType": "audio/mp4; codecs=\\"mp4a.40.2\\"",
            "itag": 140,
            "bytesDownloaded": 4557665,
            "destPath": "/tmp/despacito.m4a"
          }
        }
        """
        let dl = try ApiEnvelope<YtDownloadResult>.decode(dlJson)
        XCTAssertEqual(dl.itag, 140)
        XCTAssertEqual(dl.bytesDownloaded, 4_557_665)
    }

    func testStoreRebasesPathsAfterContainerChange() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rebase-\(UUID().uuidString)/iLoaderIOS", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

        let old = "/var/mobile/Containers/Data/Application/56C6DE71-D4FB-4DD2-9EDC-F7C21A24B10C/Documents/iLoaderIOS"
        let store = AppLibraryStore(directory: root)
        func record(_ id: String, _ path: String) -> InstalledAppRecord {
            InstalledAppRecord(
                bundleId: id, appName: id, version: "1.0", ipaLocalPath: path,
                signedAt: Date(timeIntervalSince1970: 1_700_000_000), validityDays: 7,
                increasedMemoryLimit: false, autoRenewAuthorized: false
            )
        }
        try store.save(AppLibraryState(
            installedApps: [record("a", "\(old)/IPAs/A.ipa"), record("b", ""), record("c", "/tmp/C.ipa")],
            pairingFilePath: "\(old)/Pairing/device.mobiledevicepairing"
        ))

        let loaded = store.load()
        XCTAssertEqual(loaded.pairingFilePath, root.appendingPathComponent("Pairing/device.mobiledevicepairing").path)
        XCTAssertEqual(loaded.installedApps.map(\.ipaLocalPath), [root.appendingPathComponent("IPAs/A.ipa").path, "", "/tmp/C.ipa"])
    }
}
