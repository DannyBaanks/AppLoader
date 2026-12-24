import XCTest
@testable import iLoaderIOSCore

final class AppLoaderUpdateTests: XCTestCase {
    func testClipContainsOnlyALocalShortcut() throws {
        let id = UUID()
        let icon = Data([1, 2])
        let data = try GuestShortcut.profile(id: id, name: "Música & <Audio>", icon: icon)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        let items = plist["PayloadContent"] as! [[String: Any]]
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0]["PayloadType"] as? String, "com.apple.webClip.managed")
        XCTAssertEqual(items[0]["Icon"] as? Data, icon)
        XCTAssertEqual(items[0]["IsRemovable"] as? Bool, true)
        let link = items[0]["URL"] as! String
        XCTAssertEqual(GuestShortcut.target(URL(string: link)!), id)
        for bad in [link + "?install=1", link + "#extra", link + "/", "apploader://open/../" + id.uuidString,
                    "apploader://install/" + id.uuidString, "https://open/" + id.uuidString] {
            XCTAssertNil(GuestShortcut.target(URL(string: bad)!))
        }
    }

    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)

    private func build(_ hash: String, _ archive: String, id: String = SelfUpdate.bundleID,
                       extensions: [String] = ["LiveProcess.appex"]) throws -> SelfUpdate {
        try SelfUpdate(meta: IpaMetadata(appName: "AppLoader", bundleId: id, version: "4",
            shortVersion: "0.6.0", minOs: "16.0", executable: "iLoaderIOS", sizeBytes: 100,
            hasExtensions: true, extensionNames: extensions, appLoaderPayloadSha256: hash), sha256: archive)
    }

    func testSameVersionDifferentArchiveAndInitialPCInstall() throws {
        let first = try build(a, a)
        XCTAssertTrue(first.matchesInstalled(payload: a, receipt: nil))
        XCTAssertTrue(first.matchesInstalled(payload: a, receipt: first))
        XCTAssertFalse(try build(a, b).matchesInstalled(payload: a, receipt: first))
        XCTAssertFalse(try build(b, b).matchesInstalled(payload: a, receipt: nil))
        XCTAssertFalse(first.matchesInstalled(payload: b, receipt: first))
        XCTAssertEqual(try JSONDecoder().decode(SelfUpdate.self, from: JSONEncoder().encode(first)), first)
    }

    func testRejectWrongBundleInvalidHashAndMissingRuntime() {
        XCTAssertThrowsError(try build(a, b, id: "dev.isyco.isymusic"))
        XCTAssertThrowsError(try build(a, b, extensions: []))
        XCTAssertThrowsError(try build("", b))
        XCTAssertThrowsError(try build(a, "../bad"))
        XCTAssertThrowsError(try build(String(repeating: "x", count: 64), b))
    }
}
