import Foundation
import XCTest
@testable import iLoaderIOSCore

final class AppCatalogTests: XCTestCase {
    private let music = AppCatalog.apps.first { $0.bundleId == "dev.isyco.isymusic" }!
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)
    private let c = String(repeating: "c", count: 64)

    private func asset(_ name: String = "ISyMusic.ipa", digest: String?, state: String = "uploaded",
                       url: String? = nil) -> [String: Any] {
        ["name": name, "state": state, "size": 10, "digest": digest as Any? ?? NSNull(),
         "browser_download_url": url ?? "https://github.com/DannyBaanks/ISyMusic/releases/download/x/\(name)"]
    }

    private func release(_ tag: String, _ date: String, pre: Bool = false, draft: Bool = false,
                         _ assets: [[String: Any]]) -> [String: Any] {
        ["tag_name": tag, "draft": draft, "prerelease": pre, "published_at": date, "assets": assets]
    }

    private func parse(_ releases: [[String: Any]], for app: CatalogApp? = nil) throws -> [CatalogRelease] {
        try CatalogRelease.parse(JSONSerialization.data(withJSONObject: releases), for: app ?? music)
    }

    func testNewestReleaseWinsAndIgnoresOtherFiles() throws {
        let found = try parse([
            release("ci-9-1", "2026-12-01T00:00:00Z", pre: true, [asset(digest: "sha256:\(a)")]),
            release("v0.3.0", "2026-12-30T00:00:00Z", pre: true,
                    [asset(digest: "sha256:\(b)"), asset("ISyMusic.ipa.sha256", digest: "sha256:\(c)")]),
        ])
        XCTAssertEqual(found.map(\.sha256), [b, a])
        XCTAssertEqual(found.map(\.label), ["0.3.0", "ci-9-1"])
        XCTAssertNil(found[1].version)
    }

    func testUnverifiableAssetsAreNotOffered() throws {
        let day = "2026-12-30T00:00:00Z"
        let good = "sha256:\(a)"
        let rejected: [[String: Any]] = [
            release("v1", day, [asset(digest: nil)]),
            release("v1", day, [asset(digest: "sha256:abc")]),
            release("v1", day, [asset(digest: "md5:\(a)")]),
            release("v1", day, [asset(digest: good, state: "starter")]),
            release("v1", day, draft: true, [asset(digest: good)]),
            release("v1", day, [asset(digest: good, url: "https://example.com/ISyMusic.ipa")]),
            release("v1", day, [asset(digest: good, url: "http://github.com/DannyBaanks/ISyMusic/releases/download/x/a.ipa")]),
            release("v1", day, [asset(digest: good, url: "https://github.com/otra/ISyMusic/releases/download/x/a.ipa")]),
            release("v1", day, [asset("A.ipa", digest: good), asset("B.ipa", digest: "sha256:\(b)")]),
        ]
        for item in rejected { XCTAssertEqual(try parse([item]), [], "\(item)") }
        XCTAssertEqual(try parse([release("v1", day, [asset(digest: good)])]).count, 1)
    }

    func testAppLoaderIgnoresPrereleases() throws {
        let url = "https://github.com/DannyBaanks/AppLoader/releases/download/x/AppLoader.ipa"
        let item = asset("AppLoader.ipa", digest: "sha256:\(a)", url: url)
        let day = "2026-12-30T00:00:00Z"
        XCTAssertEqual(try parse([release("v9", day, pre: true, [item])], for: AppCatalog.appLoader), [])
        XCTAssertEqual(try parse([release("v9", day, [item])], for: AppCatalog.appLoader).count, 1)
    }

    func testStatusUsesFingerprintBeforeVersion() throws {
        let releases = try parse([
            release("ci-2-1", "2026-12-02T00:00:00Z", [asset(digest: "sha256:\(b)")]),
            release("ci-1-1", "2026-12-01T00:00:00Z", [asset(digest: "sha256:\(a)")]),
        ])
        func status(_ version: String?, _ sha: String?) -> CatalogStatus {
            .of(installedVersion: version, installedSHA256: sha, releases: releases)
        }
        XCTAssertEqual(status(nil, nil), .notInstalled)
        XCTAssertEqual(status("0.5.2 (7)", b), .current)
        XCTAssertEqual(status("0.5.2 (7)", a), .outdated)
        XCTAssertEqual(status("0.5.2 (7)", c), .custom)
        XCTAssertEqual(status("0.5.2 (7)", nil), .custom)
    }

    func testStatusFallsBackToVersionWhenFingerprintIsUnknown() throws {
        let releases = try parse([release("v0.10.0", "2026-12-02T00:00:00Z", [asset(digest: "sha256:\(b)")])])
        func status(_ version: String) -> CatalogStatus {
            .of(installedVersion: version, installedSHA256: c, releases: releases)
        }
        XCTAssertEqual(status("0.9.9 (30)"), .outdated)
        XCTAssertEqual(status("0.10.0 (1)"), .custom)
        XCTAssertEqual(status("0.10"), .custom)
        XCTAssertEqual(status("0.11.0"), .custom, "Nunca se ofrece bajar de versión como actualización")
    }

    func testInstalledIdentityIncludesTeamSuffix() {
        XCTAssertTrue(music.matches(installedBundleId: "dev.isyco.isymusic"))
        XCTAssertTrue(music.matches(installedBundleId: "dev.isyco.isymusic.ABCDE12345"))
        XCTAssertTrue(music.matches(installedBundleId: "XTL-ABCDE12345.dev.isyco.isymusic"))
        XCTAssertFalse(music.matches(installedBundleId: "dev.isyco.isymusicpro"))
    }

    func testCatalogHasNoRepeatedIdentities() {
        let all = AppCatalog.apps + [AppCatalog.appLoader]
        XCTAssertEqual(Set(all.map(\.bundleId)).count, all.count)
        XCTAssertEqual(Set(all.map(\.filePrefix)).count, all.count)
    }
}
