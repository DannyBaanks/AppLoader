import XCTest
@testable import iLoaderIOSCore

final class CompanionTunnelTests: XCTestCase {
    private func json(_ dict: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: dict)) ?? Data()
    }

    func testPairHelloPingRevokeLifecycle() throws {
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        let engine = CompanionTunnelEngine(nowProvider: { now }, tokenGenerator: { "tok-secret-1234" })
        let challenge = engine.issuePairCode()

        // 1. Pair con código válido y origen permitido
        let pairRes = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/pair",
            origin: "https://dannybaanks.github.io",
            authorization: nil,
            body: json(["schema": CompanionTunnelConstants.schema, "code": challenge.code])
        ))
        XCTAssertEqual(pairRes.status, 200)
        XCTAssertEqual(pairRes.headers["Access-Control-Allow-Origin"], "https://dannybaanks.github.io")
        XCTAssertNil(engine.activeChallenge, "El código de pairing debe ser de un solo uso")

        // 2. Reusar el mismo código falla
        let reuseRes = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/pair",
            origin: "https://dannybaanks.github.io",
            authorization: nil,
            body: json(["schema": CompanionTunnelConstants.schema, "code": challenge.code])
        ))
        XCTAssertEqual(reuseRes.status, 403)

        // 3. Hello + Ping con token válido, seq creciente y nonce único
        let helloRes = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/hello",
            origin: "https://dannybaanks.github.io",
            authorization: "Bearer tok-secret-1234",
            body: json(["schema": CompanionTunnelConstants.schema, "seq": 1, "nonce": "nonce-0001"])
        ))
        XCTAssertEqual(helloRes.status, 200)

        let pingRes = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/ping",
            origin: "https://dannybaanks.github.io",
            authorization: "Bearer tok-secret-1234",
            body: json(["schema": CompanionTunnelConstants.schema, "seq": 2, "nonce": "nonce-0002"])
        ))
        XCTAssertEqual(pingRes.status, 200)

        // 4. Revoke invalida la sesión
        let revRes = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/revoke",
            origin: "https://dannybaanks.github.io",
            authorization: "Bearer tok-secret-1234",
            body: json(["schema": CompanionTunnelConstants.schema])
        ))
        XCTAssertEqual(revRes.status, 200)

        let afterRevoke = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/ping",
            origin: "https://dannybaanks.github.io",
            authorization: "Bearer tok-secret-1234",
            body: json(["schema": CompanionTunnelConstants.schema, "seq": 3, "nonce": "nonce-0003"])
        ))
        XCTAssertEqual(afterRevoke.status, 401)
        now.addTimeInterval(1)
    }

    func testNegativeCasesFailClosed() {
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        let engine = CompanionTunnelEngine(nowProvider: { now }, tokenGenerator: { "tok-valid" })
        let challenge = engine.issuePairCode()

        // Origen malicioso rechazado y sin CORS ACAO
        let evilOrigin = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/pair",
            origin: "https://evil.example",
            authorization: nil,
            body: json(["schema": CompanionTunnelConstants.schema, "code": challenge.code])
        ))
        XCTAssertEqual(evilOrigin.status, 403)
        XCTAssertNil(evilOrigin.headers["Access-Control-Allow-Origin"])

        // Emparejar legítimamente
        let okPair = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/pair",
            origin: "https://dannybaanks.github.io",
            authorization: nil,
            body: json(["schema": CompanionTunnelConstants.schema, "code": challenge.code])
        ))
        XCTAssertEqual(okPair.status, 200)

        // Token inválido -> 401
        let badTok = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/ping",
            origin: "https://dannybaanks.github.io",
            authorization: "Bearer wrong",
            body: json(["schema": CompanionTunnelConstants.schema, "seq": 1, "nonce": "nonce-1111"])
        ))
        XCTAssertEqual(badTok.status, 401)

        // Origen diferente aunque esté en allowlist -> 403 ORIGIN_MISMATCH
        let otherOrigin = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/ping",
            origin: "http://127.0.0.1:8080",
            authorization: "Bearer tok-valid",
            body: json(["schema": CompanionTunnelConstants.schema, "seq": 1, "nonce": "nonce-1111"])
        ))
        XCTAssertEqual(otherOrigin.status, 403)

        // Payload oversized -> 413
        let big = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/ping",
            origin: "https://dannybaanks.github.io",
            authorization: "Bearer tok-valid",
            body: Data(repeating: 0x41, count: CompanionTunnelConstants.maxBodyBytes + 1)
        ))
        XCTAssertEqual(big.status, 413)

        // Malformed JSON -> 400
        let malformed = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/ping",
            origin: "https://dannybaanks.github.io",
            authorization: "Bearer tok-valid",
            body: Data("{broken".utf8)
        ))
        XCTAssertEqual(malformed.status, 400)

        // Schema incompatible -> 400
        let badSchema = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/ping",
            origin: "https://dannybaanks.github.io",
            authorization: "Bearer tok-valid",
            body: json(["schema": "isy-companion.v99", "seq": 1, "nonce": "nonce-1111"])
        ))
        XCTAssertEqual(badSchema.status, 400)

        // Replay: primer ping pasa, mismo seq o mismo nonce falla con 409
        let first = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/ping",
            origin: "https://dannybaanks.github.io",
            authorization: "Bearer tok-valid",
            body: json(["schema": CompanionTunnelConstants.schema, "seq": 1, "nonce": "nonce-aaaa"])
        ))
        XCTAssertEqual(first.status, 200)

        let replaySeq = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/ping",
            origin: "https://dannybaanks.github.io",
            authorization: "Bearer tok-valid",
            body: json(["schema": CompanionTunnelConstants.schema, "seq": 1, "nonce": "nonce-bbbb"])
        ))
        XCTAssertEqual(replaySeq.status, 409)

        let replayNonce = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/ping",
            origin: "https://dannybaanks.github.io",
            authorization: "Bearer tok-valid",
            body: json(["schema": CompanionTunnelConstants.schema, "seq": 2, "nonce": "nonce-aaaa"])
        ))
        XCTAssertEqual(replayNonce.status, 409)

        // Expiración de sesión -> 401
        now.addTimeInterval(CompanionTunnelConstants.sessionTTLSeconds + 10)
        let expired = engine.handle(CompanionHTTPRequest(
            method: "POST",
            path: "/v1/ping",
            origin: "https://dannybaanks.github.io",
            authorization: "Bearer tok-valid",
            body: json(["schema": CompanionTunnelConstants.schema, "seq": 3, "nonce": "nonce-cccc"])
        ))
        XCTAssertEqual(expired.status, 401)
    }
}
