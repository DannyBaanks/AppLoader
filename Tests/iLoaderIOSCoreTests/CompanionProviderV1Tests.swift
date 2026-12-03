import XCTest
@testable import iLoaderIOSCore

final class CompanionProviderV1Tests: XCTestCase {
    private let validOrigin = URL(string: "https://dannybaanks.github.io/ISyMusic/")!

    func testNegotiationAndEnabledFormula() {
        let router = CompanionProviderV1Router()

        let hello = router.handle(HostBridgeMessage(
            isMainFrame: true,
            originURL: validOrigin,
            body: ["id": "r1", "schema": ProviderV1Constants.schema, "op": "hello"]
        ))
        XCTAssertTrue(hello.accepted)
        XCTAssertEqual(router.capabilities["synthetic_ping"]?.enabled, true)
        XCTAssertEqual(router.capabilities["local_background_audio"]?.enabled, false, "Opt-in por defecto")
        XCTAssertEqual(router.capabilities["youtube_background"]?.enabled, false)
        XCTAssertEqual(router.capabilities["youtube_adblock"]?.reason, "BLOCKED_BY_PROVIDER")

        // Activar capacidad autorizada (local_background_audio) funciona
        let optIn = router.handle(HostBridgeMessage(
            isMainFrame: true,
            originURL: validOrigin,
            body: [
                "id": "r2",
                "schema": ProviderV1Constants.schema,
                "op": "capabilities.setUserPref",
                "capability": "local_background_audio",
                "user_enabled": true,
            ]
        ))
        XCTAssertTrue(optIn.accepted)
        XCTAssertEqual(router.capabilities["local_background_audio"]?.enabled, true)

        // Intentar activar capacidad BLOCKED_BY_PROVIDER falla siempre (YT-04)
        let blocked = router.handle(HostBridgeMessage(
            isMainFrame: true,
            originURL: validOrigin,
            body: [
                "id": "r3",
                "schema": ProviderV1Constants.schema,
                "op": "capabilities.setUserPref",
                "capability": "youtube_background",
                "user_enabled": true,
            ]
        ))
        XCTAssertFalse(blocked.accepted)
        XCTAssertEqual(blocked.payload["error"] as? String, "BLOCKED_BY_PROVIDER")
        XCTAssertEqual(router.capabilities["youtube_background"]?.enabled, false)
    }

    func testNegativeSecurityControlsYT14() {
        let router = CompanionProviderV1Router()

        // 1. Origen remoto bloqueado
        let remote = router.handle(HostBridgeMessage(
            isMainFrame: true,
            originURL: URL(string: "https://evil.example/ISyMusic/"),
            body: ["id": "x1", "schema": ProviderV1Constants.schema, "op": "hello"]
        ))
        XCTAssertFalse(remote.accepted)
        XCTAssertEqual(remote.payload["error"] as? String, "ORIGIN_DENIED")

        // 2. Subframe (iframe) bloqueado aunque coincida el host
        let subframe = router.handle(HostBridgeMessage(
            isMainFrame: false,
            originURL: validOrigin,
            body: ["id": "x2", "schema": ProviderV1Constants.schema, "op": "hello"]
        ))
        XCTAssertFalse(subframe.accepted)
        XCTAssertEqual(subframe.payload["error"] as? String, "ORIGIN_DENIED")

        // 3. Payload > 8 KB rechazado
        let huge = router.handle(HostBridgeMessage(
            isMainFrame: true,
            originURL: validOrigin,
            body: ["id": "x3", "schema": ProviderV1Constants.schema, "op": "hello"],
            rawByteCount: ProviderV1Constants.maxBodyBytes + 1
        ))
        XCTAssertFalse(huge.accepted)
        XCTAssertEqual(huge.payload["error"] as? String, "PAYLOAD_TOO_LARGE")

        // 4. Handoff oficial acepta ID válido y rechaza esquemas/URLs arbitrarias
        let goodHandoff = router.handle(HostBridgeMessage(
            isMainFrame: true,
            originURL: validOrigin,
            body: ["id": "h1", "schema": ProviderV1Constants.schema, "op": "handoff.official", "kind": "video", "target_id": "dQw4w9WgXcQ"]
        ))
        XCTAssertTrue(goodHandoff.accepted)
        XCTAssertEqual(goodHandoff.openExternalURL?.absoluteString, "https://www.youtube.com/watch?v=dQw4w9WgXcQ")

        let badHandoff = router.handle(HostBridgeMessage(
            isMainFrame: true,
            originURL: validOrigin,
            body: ["id": "h2", "schema": ProviderV1Constants.schema, "op": "handoff.official", "kind": "video", "target_id": "javascript:alert(1)"]
        ))
        XCTAssertFalse(badHandoff.accepted)
        XCTAssertNil(badHandoff.openExternalURL)

        // 5. Generación obsoleta rechazada (cancelación)
        let g2 = router.handle(HostBridgeMessage(
            isMainFrame: true,
            originURL: validOrigin,
            body: ["id": "g2", "schema": ProviderV1Constants.schema, "op": "ping", "seq": 1, "gen": 2]
        ))
        XCTAssertTrue(g2.accepted)
        let g1 = router.handle(HostBridgeMessage(
            isMainFrame: true,
            originURL: validOrigin,
            body: ["id": "g1", "schema": ProviderV1Constants.schema, "op": "ping", "seq": 2, "gen": 1]
        ))
        XCTAssertFalse(g1.accepted)
        XCTAssertEqual(g1.payload["error"] as? String, "STALE_GENERATION")
    }
}
