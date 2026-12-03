import Foundation

// MARK: - M0b Companion Loopback Tunnel Protocol (isy-companion.v1)
// Contrato puro y fail-closed para probar transporte PWA HTTPS <-> AppLoader (loopback 127.0.0.1)
// con datos sintéticos (sin YouTube, sin credenciales Apple ID, sin biblioteca).

public enum CompanionTunnelConstants {
    public static let schema = "isy-companion.v1"
    public static let defaultPort: UInt16 = 47831
    public static let maxBodyBytes = 8192
    public static let pairCodeTTLSeconds: TimeInterval = 300
    public static let sessionTTLSeconds: TimeInterval = 1800
    public static let defaultAllowedOrigins: Set<String> = [
        "https://dannybaanks.github.io",
        "http://127.0.0.1",
        "http://localhost",
    ]
}

public struct CompanionHTTPRequest: Equatable {
    public let method: String
    public let path: String
    public let origin: String?
    public let authorization: String?
    public let body: Data

    public init(method: String, path: String, origin: String?, authorization: String?, body: Data) {
        self.method = method.uppercased()
        self.path = path
        self.origin = origin
        self.authorization = authorization
        self.body = body
    }
}

public struct CompanionHTTPResponse: Equatable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

public struct CompanionPairChallenge: Equatable {
    public let code: String
    public let createdAt: Date
    public let expiresAt: Date
}

public struct CompanionSession: Equatable {
    public let token: String
    public let origin: String
    public let createdAt: Date
    public let expiresAt: Date
    public var lastSeq: Int
    public var seenNonces: Set<String>
}

public struct CompanionAuditSummary: Equatable {
    public var acceptedRequests: Int = 0
    public var rejectedRequests: Int = 0
    public var lastRejectCode: String? = nil
    public var lastAcceptedAt: Date? = nil
}

/// Motor determinista y fail-closed del protocolo M0b.
/// Sin sockets ni UI: 100% verificable en Linux con `swift test`.
public final class CompanionTunnelEngine {
    public let allowedOrigins: Set<String>
    public private(set) var activeChallenge: CompanionPairChallenge?
    public private(set) var activeSession: CompanionSession?
    public private(set) var audit = CompanionAuditSummary()

    private let nowProvider: () -> Date
    private let tokenGenerator: () -> String

    public init(
        allowedOrigins: Set<String> = CompanionTunnelConstants.defaultAllowedOrigins,
        nowProvider: @escaping () -> Date = { Date() },
        tokenGenerator: @escaping () -> String = { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
    ) {
        self.allowedOrigins = allowedOrigins
        self.nowProvider = nowProvider
        self.tokenGenerator = tokenGenerator
    }

    @discardableResult
    public func issuePairCode() -> CompanionPairChallenge {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var code = ""
        for _ in 0..<6 {
            let idx = Int.random(in: 0..<alphabet.count)
            code.append(alphabet[idx])
        }
        let now = nowProvider()
        let challenge = CompanionPairChallenge(
            code: code,
            createdAt: now,
            expiresAt: now.addingTimeInterval(CompanionTunnelConstants.pairCodeTTLSeconds)
        )
        activeChallenge = challenge
        return challenge
    }

    public func revokeAll() {
        activeChallenge = nil
        activeSession = nil
    }

    public func isOriginAllowed(_ rawOrigin: String?) -> Bool {
        guard let raw = rawOrigin?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        if allowedOrigins.contains(raw) {
            return true
        }
        // Permitir puertos locales explícitos solo para http://127.0.0.1:<port> y http://localhost:<port>
        if let url = URL(string: raw),
           url.scheme == "http",
           let host = url.host,
           (host == "127.0.0.1" || host == "localhost"),
           url.path.isEmpty {
            return true
        }
        return false
    }

    public func handle(_ req: CompanionHTTPRequest) -> CompanionHTTPResponse {
        let now = nowProvider()

        // 1. Validación estricta de origen (fail-closed)
        guard isOriginAllowed(req.origin), let validOrigin = req.origin else {
            return reject(status: 403, code: "ORIGIN_DENIED", message: "Origen no autorizado", origin: nil)
        }

        // 2. Preflight CORS: nunca concede autenticación, solo permite al navegador enviar la petición con headers
        if req.method == "OPTIONS" {
            return CompanionHTTPResponse(
                status: 204,
                headers: corsHeaders(for: validOrigin),
                body: Data()
            )
        }

        guard req.method == "POST" else {
            return reject(status: 405, code: "METHOD_NOT_ALLOWED", message: "Solo se acepta POST", origin: validOrigin)
        }

        // 3. Límite estricto de tamaño de payload
        if req.body.count > CompanionTunnelConstants.maxBodyBytes {
            return reject(status: 413, code: "PAYLOAD_TOO_LARGE", message: "Payload excede el límite permitido", origin: validOrigin)
        }

        guard let json = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
            return reject(status: 400, code: "MALFORMED", message: "JSON inválido", origin: validOrigin)
        }

        // 4. Validación de versión de schema
        guard let schema = json["schema"] as? String, schema == CompanionTunnelConstants.schema else {
            return reject(status: 400, code: "VERSION_MISMATCH", message: "Versión de protocolo incompatible", origin: validOrigin)
        }

        switch req.path {
        case "/v1/pair":
            return handlePair(json: json, origin: validOrigin, now: now)
        case "/v1/hello", "/v1/ping":
            return handleAuthenticated(path: req.path, json: json, req: req, origin: validOrigin, now: now)
        case "/v1/revoke":
            return handleRevoke(req: req, origin: validOrigin, now: now)
        default:
            return reject(status: 404, code: "NOT_FOUND", message: "Ruta desconocida", origin: validOrigin)
        }
    }

    private func handlePair(json: [String: Any], origin: String, now: Date) -> CompanionHTTPResponse {
        guard let challenge = activeChallenge else {
            return reject(status: 403, code: "INVALID_PAIR_CODE", message: "No hay emparejamiento activo en AppLoader", origin: origin)
        }
        if now > challenge.expiresAt {
            activeChallenge = nil
            return reject(status: 403, code: "PAIR_CODE_EXPIRED", message: "Código de emparejamiento expirado", origin: origin)
        }
        guard let supplied = (json["code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              constantTimeEquals(supplied, challenge.code) else {
            return reject(status: 403, code: "INVALID_PAIR_CODE", message: "Código de emparejamiento incorrecto", origin: origin)
        }

        // Código de un solo uso
        activeChallenge = nil
        let token = tokenGenerator()
        let expiresAt = now.addingTimeInterval(CompanionTunnelConstants.sessionTTLSeconds)
        activeSession = CompanionSession(
            token: token,
            origin: origin,
            createdAt: now,
            expiresAt: expiresAt,
            lastSeq: 0,
            seenNonces: []
        )
        audit.acceptedRequests += 1
        audit.lastAcceptedAt = now
        return okJSON([
            "ok": true,
            "schema": CompanionTunnelConstants.schema,
            "app": "AppLoader",
            "session_token": token,
            "expires_at_ms": Int64(expiresAt.timeIntervalSince1970 * 1000),
            "capabilities": [
                "synthetic_ping": true,
                "youtube_provider": false,
            ],
        ], origin: origin)
    }

    private func handleAuthenticated(
        path: String,
        json: [String: Any],
        req: CompanionHTTPRequest,
        origin: String,
        now: Date
    ) -> CompanionHTTPResponse {
        guard var session = activeSession else {
            return reject(status: 401, code: "UNAUTHORIZED", message: "Sin sesión emparejada", origin: origin)
        }
        if now > session.expiresAt {
            activeSession = nil
            return reject(status: 401, code: "SESSION_EXPIRED", message: "Sesión expirada; vuelve a emparejar", origin: origin)
        }
        guard session.origin == origin else {
            return reject(status: 403, code: "ORIGIN_MISMATCH", message: "El origen no coincide con la sesión emparejada", origin: origin)
        }
        guard let token = extractBearer(req.authorization), constantTimeEquals(token, session.token) else {
            return reject(status: 401, code: "UNAUTHORIZED", message: "Token de sesión inválido", origin: origin)
        }

        guard let seq = json["seq"] as? Int, seq > session.lastSeq else {
            return reject(status: 409, code: "REPLAY_DETECTED", message: "Secuencia repetida o fuera de orden", origin: origin)
        }
        guard let nonce = json["nonce"] as? String,
              nonce.count >= 8, nonce.count <= 128,
              !session.seenNonces.contains(nonce) else {
            return reject(status: 409, code: "REPLAY_DETECTED", message: "Nonce inválido o reutilizado", origin: origin)
        }

        session.lastSeq = seq
        session.seenNonces.insert(nonce)
        if session.seenNonces.count > 256 {
            session.seenNonces.removeAll(keepingCapacity: true)
            session.seenNonces.insert(nonce)
        }
        activeSession = session
        audit.acceptedRequests += 1
        audit.lastAcceptedAt = now

        return okJSON([
            "ok": true,
            "schema": CompanionTunnelConstants.schema,
            "app": "AppLoader",
            "op": path == "/v1/hello" ? "hello" : "ping",
            "seq": seq,
            "pong_ms": Int64(now.timeIntervalSince1970 * 1000),
            "synthetic": true,
            "capabilities": [
                "synthetic_ping": true,
                "youtube_provider": false,
            ],
        ], origin: origin)
    }

    private func handleRevoke(req: CompanionHTTPRequest, origin: String, now: Date) -> CompanionHTTPResponse {
        guard let session = activeSession,
              session.origin == origin,
              let token = extractBearer(req.authorization),
              constantTimeEquals(token, session.token) else {
            return reject(status: 401, code: "UNAUTHORIZED", message: "Token inválido para revocar", origin: origin)
        }
        activeSession = nil
        audit.acceptedRequests += 1
        audit.lastAcceptedAt = now
        return okJSON([
            "ok": true,
            "schema": CompanionTunnelConstants.schema,
            "revoked": true,
        ], origin: origin)
    }

    private func extractBearer(_ header: String?) -> String? {
        guard let h = header?.trimmingCharacters(in: .whitespacesAndNewlines),
              h.lowercased().hasPrefix("bearer ") else {
            return nil
        }
        let t = String(h.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count {
            diff |= ab[i] ^ bb[i]
        }
        return diff == 0
    }

    private func corsHeaders(for origin: String?) -> [String: String] {
        var headers: [String: String] = [
            "Content-Type": "application/json; charset=utf-8",
            "Cache-Control": "no-store",
            "Vary": "Origin",
        ]
        if let origin {
            headers["Access-Control-Allow-Origin"] = origin
            headers["Access-Control-Allow-Methods"] = "POST, OPTIONS"
            headers["Access-Control-Allow-Headers"] = "Content-Type, Authorization"
            headers["Access-Control-Max-Age"] = "60"
        }
        return headers
    }

    private func okJSON(_ dict: [String: Any], origin: String) -> CompanionHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: dict)) ?? Data("{}".utf8)
        return CompanionHTTPResponse(status: 200, headers: corsHeaders(for: origin), body: data)
    }

    private func reject(status: Int, code: String, message: String, origin: String?) -> CompanionHTTPResponse {
        audit.rejectedRequests += 1
        audit.lastRejectCode = code
        let payload: [String: Any] = [
            "ok": false,
            "schema": CompanionTunnelConstants.schema,
            "error": code,
            "message": message,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        return CompanionHTTPResponse(status: status, headers: corsHeaders(for: origin), body: data)
    }
}
