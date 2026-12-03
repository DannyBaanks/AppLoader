import Foundation

// MARK: - M2 Companion Contract (music-provider.v1 sobre Plan B WKScriptMessageHandler)
// Regla de oro (Compose rev.2 §M2):
//   enabled = available && authorized && userEnabled
// Capacidades prohibidas por políticas de YouTube quedan permanentemente en authorized = false
// con reason = "BLOCKED_BY_PROVIDER": ningún mensaje del usuario ni del DOM puede activarlas.

public enum ProviderV1Constants {
    public static let schema = "music-provider.v1"
    public static let maxBodyBytes = 8192
    public static let allowedHost = "dannybaanks.github.io"
    public static let allowedPathPrefix = "/ISyMusic"
}

public struct CapabilityEntry: Equatable {
    public let id: String
    public let available: Bool
    public let authorized: Bool
    public var userEnabled: Bool
    public let reason: String

    public var enabled: Bool { available && authorized && userEnabled }

    public func toDictionary() -> [String: Any] {
        [
            "id": id,
            "available": available,
            "authorized": authorized,
            "user_enabled": userEnabled,
            "enabled": enabled,
            "reason": reason,
        ]
    }
}

public struct HostBridgeMessage {
    public let isMainFrame: Bool
    public let originURL: URL?
    public let body: [String: Any]
    public let rawByteCount: Int

    public init(isMainFrame: Bool, originURL: URL?, body: [String: Any], rawByteCount: Int? = nil) {
        self.isMainFrame = isMainFrame
        self.originURL = originURL
        self.body = body
        if let rawByteCount {
            self.rawByteCount = rawByteCount
        } else {
            self.rawByteCount = (try? JSONSerialization.data(withJSONObject: body))?.count ?? Int.max
        }
    }
}

public struct HostBridgeReply {
    public let payload: [String: Any]
    public let accepted: Bool
    public let openExternalURL: URL?
}

public final class CompanionProviderV1Router {
    public private(set) var capabilities: [String: CapabilityEntry]
    public private(set) var currentGeneration: Int = 0
    public private(set) var lastSeq: Int = 0
    public private(set) var acceptedCount: Int = 0
    public private(set) var rejectedCount: Int = 0
    public private(set) var lastErrorCode: String? = nil

    public init() {
        self.capabilities = [
            "synthetic_ping": CapabilityEntry(
                id: "synthetic_ping", available: true, authorized: true, userEnabled: true, reason: "OK"
            ),
            "official_handoff": CapabilityEntry(
                id: "official_handoff", available: true, authorized: true, userEnabled: true, reason: "OK"
            ),
            "local_background_audio": CapabilityEntry(
                id: "local_background_audio", available: true, authorized: true, userEnabled: false,
                reason: "OPT_IN_OWN_MEDIA_ONLY"
            ),
            // Políticas de YouTube (Compose rev.2 §1): siempre BLOCKED_BY_PROVIDER
            "youtube_background": CapabilityEntry(
                id: "youtube_background", available: false, authorized: false, userEnabled: false,
                reason: "BLOCKED_BY_PROVIDER"
            ),
            "youtube_adblock": CapabilityEntry(
                id: "youtube_adblock", available: false, authorized: false, userEnabled: false,
                reason: "BLOCKED_BY_PROVIDER"
            ),
            "youtube_hidden_player": CapabilityEntry(
                id: "youtube_hidden_player", available: false, authorized: false, userEnabled: false,
                reason: "BLOCKED_BY_PROVIDER"
            ),
        ]
    }

    public func isAllowedOrigin(_ url: URL?) -> Bool {
        guard let url,
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == ProviderV1Constants.allowedHost,
              url.path.hasPrefix(ProviderV1Constants.allowedPathPrefix) else {
            return false
        }
        return true
    }

    public func handle(_ msg: HostBridgeMessage) -> HostBridgeReply {
        let reqId = (msg.body["id"] as? String) ?? ""

        guard msg.isMainFrame, isAllowedOrigin(msg.originURL) else {
            return reject(id: reqId, code: "ORIGIN_DENIED", message: "Origen o frame no autorizado")
        }

        guard msg.rawByteCount <= ProviderV1Constants.maxBodyBytes else {
            return reject(id: reqId, code: "PAYLOAD_TOO_LARGE", message: "Payload supera 8 KB")
        }

        guard !reqId.isEmpty, reqId.count <= 64 else {
            return reject(id: "", code: "BAD_REQUEST", message: "Falta id de solicitud válido")
        }

        guard let schema = msg.body["schema"] as? String,
              (schema == ProviderV1Constants.schema || schema == CompanionTunnelConstants.schema) else {
            return reject(id: reqId, code: "VERSION_MISMATCH", message: "Esquema incompatible")
        }

        guard let op = msg.body["op"] as? String else {
            return reject(id: reqId, code: "BAD_REQUEST", message: "Falta operación")
        }

        if let gen = msg.body["gen"] as? Int {
            if gen < currentGeneration {
                return reject(id: reqId, code: "STALE_GENERATION", message: "Solicitud cancelada por generación anterior")
            }
            currentGeneration = gen
        }

        switch op {
        case "hello", "capabilities.get":
            acceptedCount += 1
            return ok(id: reqId, schema: schema, extra: [
                "op": op,
                "transport": "wkwebview-host",
                "app": "AppLoader",
                "gen": currentGeneration,
                "capabilities": serializedCapabilities(),
            ])

        case "ping":
            let seq = (msg.body["seq"] as? Int) ?? (lastSeq + 1)
            if seq <= lastSeq {
                return reject(id: reqId, code: "REPLAY_DETECTED", message: "Secuencia repetida")
            }
            lastSeq = seq
            acceptedCount += 1
            return ok(id: reqId, schema: schema, extra: [
                "op": "ping",
                "transport": "wkwebview-host",
                "app": "AppLoader",
                "seq": seq,
                "gen": currentGeneration,
                "synthetic": true,
                "pong_ms": Int64(Date().timeIntervalSince1970 * 1000),
                "capabilities": serializedCapabilities(),
            ])

        case "capabilities.setUserPref":
            guard let capId = msg.body["capability"] as? String,
                  let desired = msg.body["user_enabled"] as? Bool,
                  var entry = capabilities[capId] else {
                return reject(id: reqId, code: "UNKNOWN_CAPABILITY", message: "Capacidad desconocida")
            }
            if !entry.authorized {
                return reject(id: reqId, code: "BLOCKED_BY_PROVIDER", message: "Capacidad bloqueada por políticas del proveedor")
            }
            entry.userEnabled = desired
            capabilities[capId] = entry
            acceptedCount += 1
            return ok(id: reqId, schema: schema, extra: [
                "op": op,
                "capability": entry.toDictionary(),
                "capabilities": serializedCapabilities(),
            ])

        case "handoff.official":
            guard capabilities["official_handoff"]?.enabled == true else {
                return reject(id: reqId, code: "CAPABILITY_DISABLED", message: "Handoff oficial desactivado")
            }
            guard let kind = msg.body["kind"] as? String,
                  let targetId = msg.body["target_id"] as? String,
                  let url = validatedOfficialYouTubeURL(kind: kind, id: targetId) else {
                return reject(id: reqId, code: "INVALID_TARGET", message: "ID de YouTube inválido para handoff oficial")
            }
            acceptedCount += 1
            return HostBridgeReply(
                payload: [
                    "id": reqId,
                    "ok": true,
                    "schema": schema,
                    "op": op,
                    "opened_url": url.absoluteString,
                ],
                accepted: true,
                openExternalURL: url
            )

        default:
            return reject(id: reqId, code: "UNKNOWN_OP", message: "Operación no permitida")
        }
    }

    public func validatedOfficialYouTubeURL(kind: String, id: String) -> URL? {
        switch kind {
        case "video":
            guard id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
            return URL(string: "https://www.youtube.com/watch?v=\(id)")
        case "channel":
            guard id.range(of: "^UC[A-Za-z0-9_-]{22}$", options: .regularExpression) != nil else { return nil }
            return URL(string: "https://www.youtube.com/channel/\(id)")
        default:
            return nil
        }
    }

    private func serializedCapabilities() -> [String: Any] {
        var out: [String: Any] = [:]
        for (k, v) in capabilities {
            out[k] = v.toDictionary()
        }
        return out
    }

    private func ok(id: String, schema: String, extra: [String: Any]) -> HostBridgeReply {
        var dict: [String: Any] = [
            "id": id,
            "ok": true,
            "schema": schema,
        ]
        for (k, v) in extra { dict[k] = v }
        return HostBridgeReply(payload: dict, accepted: true, openExternalURL: nil)
    }

    private func reject(id: String, code: String, message: String) -> HostBridgeReply {
        rejectedCount += 1
        lastErrorCode = code
        return HostBridgeReply(
            payload: [
                "id": id,
                "ok": false,
                "schema": ProviderV1Constants.schema,
                "error": code,
                "message": message,
            ],
            accepted: false,
            openExternalURL: nil
        )
    }
}
