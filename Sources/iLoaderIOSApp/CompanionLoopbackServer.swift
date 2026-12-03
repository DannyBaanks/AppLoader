import Foundation
import Network
import Combine
import iLoaderIOSCore

/// Servidor HTTP loopback-only (127.0.0.1:47831) para la prueba de transporte M0b.
/// - Apagado por defecto (opt-in explícito en Ajustes).
/// - Nunca escucha en LAN (0.0.0.0) ni expone credenciales o biblioteca.
@MainActor
final class CompanionLoopbackServer: ObservableObject {
    static let shared = CompanionLoopbackServer()

    @Published private(set) var isRunning = false
    @Published private(set) var pairCode: String?
    @Published private(set) var pairedOrigin: String?
    @Published private(set) var acceptedCount = 0
    @Published private(set) var rejectedCount = 0
    @Published private(set) var lastRejectCode: String?
    @Published private(set) var lastStatusNote = "Apagado"

    private let engine = CompanionTunnelEngine()
    private let queue = DispatchQueue(label: "dev.isyco.apploader.companion.m0b")
    private var listener: NWListener?

    func start() {
        guard !isRunning else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(
                host: .ipv4(.loopback),
                port: NWEndpoint.Port(rawValue: CompanionTunnelConstants.defaultPort)!
            )
            let listener = try NWListener(using: params)
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.lastStatusNote = "Escuchando en 127.0.0.1:\(CompanionTunnelConstants.defaultPort)"
                    case .failed(let err):
                        self.isRunning = false
                        self.lastStatusNote = "Error: \(err.localizedDescription)"
                    case .cancelled:
                        self.isRunning = false
                        self.lastStatusNote = "Apagado"
                    default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            lastStatusNote = "No se pudo iniciar: \(error.localizedDescription)"
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        engine.revokeAll()
        isRunning = false
        pairCode = nil
        pairedOrigin = nil
        lastStatusNote = "Apagado"
    }

    func generatePairCode() {
        if !isRunning { start() }
        let challenge = engine.issuePairCode()
        pairCode = challenge.code
        lastStatusNote = "Código activo 5 min (un solo uso)"
    }

    func revokeSession() {
        engine.revokeAll()
        pairCode = nil
        pairedOrigin = nil
        lastStatusNote = isRunning ? "Sesión revocada (servidor activo)" : "Apagado"
    }

    nonisolated private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: CompanionTunnelConstants.maxBodyBytes + 4096) { [weak self] data, _, _, _ in
            guard let self, let data, !data.isEmpty else {
                conn.cancel()
                return
            }
            Task { @MainActor in
                let parsed = Self.parseHTTP(data)
                let resp = self.engine.handle(parsed)
                self.syncPublishedState()
                let raw = Self.serializeHTTP(resp)
                conn.send(content: raw, completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
    }

    private func syncPublishedState() {
        pairCode = engine.activeChallenge?.code
        pairedOrigin = engine.activeSession?.origin
        acceptedCount = engine.audit.acceptedRequests
        rejectedCount = engine.audit.rejectedRequests
        lastRejectCode = engine.audit.lastRejectCode
    }

    private static func parseHTTP(_ data: Data) -> CompanionHTTPRequest {
        let sep = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: sep) else {
            return CompanionHTTPRequest(method: "GET", path: "/", origin: nil, authorization: nil, body: Data())
        }
        let headStr = String(decoding: data[..<range.lowerBound], as: UTF8.self)
        let body = Data(data[range.upperBound...])
        let lines = headStr.components(separatedBy: "\r\n")
        let reqParts = (lines.first ?? "").split(separator: " ")
        let method = reqParts.count > 0 ? String(reqParts[0]) : "GET"
        let path = reqParts.count > 1 ? String(reqParts[1]) : "/"
        var origin: String?
        var auth: String?
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if name == "origin" { origin = val }
                else if name == "authorization" { auth = val }
            }
        }
        return CompanionHTTPRequest(method: method, path: path, origin: origin, authorization: auth, body: body)
    }

    private static func serializeHTTP(_ resp: CompanionHTTPResponse) -> Data {
        let reason: String
        switch resp.status {
        case 200: reason = "OK"
        case 204: reason = "No Content"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        case 409: reason = "Conflict"
        case 413: reason = "Payload Too Large"
        default: reason = "Error"
        }
        var head = "HTTP/1.1 \(resp.status) \(reason)\r\n"
        head += "Content-Length: \(resp.body.count)\r\n"
        head += "Connection: close\r\n"
        for (k, v) in resp.headers {
            head += "\(k): \(v)\r\n"
        }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(resp.body)
        return out
    }
}
