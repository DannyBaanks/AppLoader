import Foundation
import XCTest
@testable import iLoaderIOSCore

final class AppSourcesTests: XCTestCase {
    private let source = AppSources.known[0]
    private let sha = String(repeating: "a", count: 64)

    private func version(_ version: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["version": version, "date": "2026-12-01", "size": 10,
         "downloadURL": "https://example.com/\(version).ipa"].merging(extra) { $1 }
    }

    private func app(_ id: String = "com.example.app", versions: [[String: Any]]? = nil,
                     _ extra: [String: Any] = [:]) -> [String: Any] {
        var app: [String: Any] = ["name": "Ejemplo", "bundleIdentifier": id, "developerName": "Alguien"]
        app["versions"] = versions ?? [version("1.0")]
        return app.merging(extra) { $1 }
    }

    private func parse(_ apps: [Any], iOS: String = "18.7.8") throws -> SourceListing {
        let data = try JSONSerialization.data(withJSONObject: ["name": "Lista", "identifier": "x", "apps": apps])
        return try SourceListing.parse(data, iOSVersion: iOS)
    }

    func testFlatEntryLikePokeMMO() throws {
        let found = try parse([[
            "bundleIdentifier": "eu.pokemmo.client", "name": "PokeMMO", "developerName": "PokeMMO",
            "downloadURL": "https://dl.pokemmo.com/PokeMMO-Client.ipa?r=36321", "size": 138_245_026,
            "iconURL": "https://pokemmo.com/icon.png", "version": "36321", "versionDate": "2026-12-25T06:09:13+00:00",
        ] as [String: Any]])
        let item = try XCTUnwrap(found.apps.first)
        XCTAssertEqual(item.version, "36321")
        XCTAssertEqual(item.sizeBytes, 138_245_026)
        XCTAssertEqual(item.date, "2026-12-25T06:09:13+00:00")
        XCTAssertNil(item.sha256)
        XCTAssertEqual(found.omitted, 0)
    }

    func testFirstCompatibleVersionWins() throws {
        let list = [version("3.0", ["minOSVersion": "26.0"]), version("2.5", ["platform": "tvOS"]),
                    version("2.0", ["minOSVersion": "17.4", "sha256": sha.uppercased()]),
                    version("1.0", ["maxOSVersion": "16.9"])]
        let modern = try XCTUnwrap(parse([app(versions: list)]).apps.first)
        XCTAssertEqual(modern.version, "2.0")
        XCTAssertEqual(modern.sha256, sha)
        XCTAssertEqual(try parse([app(versions: list)], iOS: "16.4").apps.first?.version, "1.0")
        XCTAssertEqual(try parse([app(versions: [list[0]])]).omitted, 1)
    }

    func testBadEntriesDoNotBreakTheList() throws {
        let bad: [Any] = [
            "texto", 7, [:] as [String: Any],
            app("com.pago", ["patreon": [:] as [String: Any]]),
            app("sin-punto"), app("com.mala/../ruta"), app("com.mála"),
            app("com.http", versions: [version("1", ["downloadURL": "http://example.com/a.ipa"])]),
            app("com.huella", versions: [version("1", ["sha256": "abc"])]),
            app("com.example.APP"),
        ]
        let found = try parse([app()] + bad)
        XCTAssertEqual(found.apps.map(\.bundleId), ["com.example.app"])
        XCTAssertEqual(found.omitted, bad.count)
        XCTAssertThrowsError(try SourceListing.parse(Data("<html>".utf8), iOSVersion: "18.0"))
        XCTAssertThrowsError(try SourceListing.parse(Data("{}".utf8), iOSVersion: "18.0"))
    }

    func testThirdPartyCannotReplaceOurApps() throws {
        let ours = (AppCatalog.apps + [AppCatalog.appLoader]).map(\.bundleId) + [BundledAppCatalog.wda.sourceBundleId]
        XCTAssertEqual(try parse(ours.map { app($0) }).apps, [])
        XCTAssertEqual(try parse([app(AppCatalog.apps[0].bundleId.uppercased())]).apps, [])
    }

    func testInstalledStatusComesFromFileName() throws {
        let old = try XCTUnwrap(parse([app()]).apps.first)
        let new = try XCTUnwrap(parse([app(versions: [version("1.1")])]).apps.first)
        let rebuilt = try XCTUnwrap(parse([app(versions: [version("1.1", ["buildVersion": "9"])])]).apps.first)
        XCTAssertEqual(new.status(installedFile: nil, in: source), .notInstalled)
        XCTAssertEqual(new.status(installedFile: "/a/IPAs/" + new.fileName(in: source), in: source), .current)
        XCTAssertEqual(new.status(installedFile: old.fileName(in: source), in: source), .outdated)
        XCTAssertEqual(rebuilt.status(installedFile: new.fileName(in: source), in: source), .outdated)
        XCTAssertEqual(new.status(installedFile: old.fileName(in: AppSources.known[1]), in: source), .custom)
        XCTAssertEqual(new.status(installedFile: "", in: source), .custom)
    }

    func testInstalledMatchOnlyIgnoresTheSigningTeam() throws {
        let json = """
        {"apps":[{"name":"UTM","bundleIdentifier":"com.utmapp.UTM","version":"1","downloadURL":"https://example.com/a.ipa"}]}
        """
        let app = try XCTUnwrap(SourceListing.parse(Data(json.utf8), iOSVersion: "18.0").apps.first)
        for id in ["com.utmapp.UTM", "com.utmapp.UTM.P6WK54T96J", "XTL-P6WK54T96J.com.utmapp.UTM"] {
            XCTAssertTrue(app.matches(installedBundleId: id), id)
        }
        for id in ["com.utmapp.UTM.SE", "com.utmapp.UTM.SE.P6WK54T96J", "com.utmapp.UTM-SE", "otra.com.utmapp.UTM"] {
            XCTAssertFalse(app.matches(installedBundleId: id), id)
        }
    }

    func testLinks() {
        XCTAssertEqual(LibrarySource.parseLink(" example.com/apps.json ")?.absoluteString, "https://example.com/apps.json")
        XCTAssertEqual(LibrarySource.parseLink("altstore://source?url=https://example.com/a.json")?.host, "example.com")
        for bad in ["", "http://example.com/a.json", "file:///etc/passwd", "localhost", "https://yo:clave@example.com",
                    "sidestore://source?url=http://example.com"] {
            XCTAssertNil(LibrarySource.parseLink(bad), bad)
        }
    }

    func testKnownSourcesAreDistinctAndSecure() {
        XCTAssertEqual(Set(AppSources.known.map(\.id)).count, AppSources.known.count)
        XCTAssertTrue(AppSources.known.allSatisfy { $0.url.scheme == "https" })
    }

    /// Con listas reales descargadas: `APPLOADER_SOURCES_DIR=carpeta swift test --filter AppSources`.
    func testRealListings() throws {
        guard let dir = ProcessInfo.processInfo.environment["APPLOADER_SOURCES_DIR"] else {
            throw XCTSkip("Sin carpeta de listas reales")
        }
        for name in ["pokemmo", "utm", "dolphin", "provenance", "altstore", "comunidad"] {
            let data = try Data(contentsOf: URL(fileURLWithPath: dir).appendingPathComponent(name + ".json"))
            let found = try SourceListing.parse(data, iOSVersion: "18.7.8")
            print(name, found.identifier, "apps", found.apps.count, "omitidas", found.omitted,
                  "con huella", found.apps.filter { $0.sha256 != nil }.count)
            XCTAssertFalse(found.apps.isEmpty, name)
            XCTAssertTrue(AppSources.known.contains { $0.identifier == found.identifier }, name)
        }
    }
}
