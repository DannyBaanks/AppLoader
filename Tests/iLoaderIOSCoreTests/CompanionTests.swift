import XCTest
@testable import iLoaderIOSCore

final class CompanionTests: XCTestCase {
    private let grant = GuestGrant(id: UUID(), name: "Música & <más>", folder: "a.app", home: "/var/x y",
                                   paths: ["/var/x y/a.app", "/var/x y/ñ"], permits: ["ab;00;/x?y>z", ""],
                                   icon: Data((0...255).map { UInt8($0) }))

    func testGrantSurvivesTheLink() throws {
        let parsed = try XCTUnwrap(Companion.parse(Companion.url(for: grant.id, grant: grant)))
        XCTAssertEqual(parsed.id, grant.id)
        XCTAssertEqual(parsed.grant, grant)
        XCTAssertNil(try XCTUnwrap(Companion.parse(Companion.url(for: grant.id))).grant)
    }

    func testForeignLinksAreRejected() throws {
        let other = try Companion.url(for: grant.id, grant: grant).absoluteString
            .replacingOccurrences(of: grant.id.uuidString, with: UUID().uuidString)
        for bad in [other, "apploader://open/\(grant.id)", "apploader2://close/\(grant.id)", "apploader2://open/x",
                    "apploader2://open/\(grant.id)?grant=basura"] {
            XCTAssertNil(Companion.parse(try XCTUnwrap(URL(string: bad))), bad)
        }
    }

    func testCopyHasItsOwnIdentity() {
        let info = Companion.info(from: ["CFBundleIdentifier": "dev.isyco.iloaderios.ABCDE12345", "CFBundleExecutable": "iLoaderIOS",
                                         "UIFileSharingEnabled": true, "BGTaskSchedulerPermittedIdentifiers": ["x"]])
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, Companion.bundleID)
        XCTAssertEqual(info["CFBundleExecutable"] as? String, "iLoaderIOS")
        XCTAssertNil(info["UIFileSharingEnabled"])
        XCTAssertNil(info["BGTaskSchedulerPermittedIdentifiers"])
        XCTAssertTrue(Companion.isCompanion(bundleId: "dev.isyco.apploader2.ABCDE12345"))
        XCTAssertFalse(Companion.isCompanion(bundleId: "dev.isyco.iloaderios.ABCDE12345"))
        XCTAssertFalse(AppCatalog.appLoader.matches(installedBundleId: "dev.isyco.apploader2.ABCDE12345"))
    }
}
