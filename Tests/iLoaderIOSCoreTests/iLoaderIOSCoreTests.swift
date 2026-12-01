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
            increasedMemoryLimit: true
        )
        XCTAssertEqual(rec.remainingDays(from: now), 7)
        XCTAssertFalse(rec.isExpired(at: now))
        XCTAssertTrue(rec.isExpired(at: now.addingTimeInterval(8 * 86400)))

        let state1 = try store.upsertInstalledApp(rec)
        XCTAssertEqual(state1.installedApps.count, 1)

        let reloaded = store.load()
        XCTAssertEqual(reloaded.installedApps.first?.bundleId, "com.isyco.music")
        XCTAssertEqual(reloaded.installedApps.first?.increasedMemoryLimit, true)

        let state2 = try store.removeInstalledApp(bundleId: "com.isyco.music")
        XCTAssertTrue(state2.installedApps.isEmpty)
    }
}
