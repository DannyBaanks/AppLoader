import CiLoaderCore
import Foundation
import iLoaderIOSCore

final class TwoFactorBox {
    let handler: (String) -> String?
    init(_ handler: @escaping (String) -> String?) {
        self.handler = handler
    }
}

final class ProgressBox {
    let handler: (Float, String) -> Void
    init(_ handler: @escaping (Float, String) -> Void) {
        self.handler = handler
    }
}

private let cTfaTrampoline: iloader_tfa_callback_t = { methodJsonPtr, outBuf, outCap, ctx in
    guard let ctx, let outBuf, outCap > 1 else { return false }
    let box = Unmanaged<TwoFactorBox>.fromOpaque(ctx).takeUnretainedValue()
    let methodJson = methodJsonPtr.map { String(cString: $0) } ?? "{}"
    guard let code = box.handler(methodJson), !code.isEmpty else {
        return false
    }
    let utf8 = Array(code.utf8)
    let count = min(utf8.count, Int(outCap) - 1)
    for i in 0..<count {
        outBuf[i] = CChar(bitPattern: utf8[i])
    }
    outBuf[count] = 0
    return true
}

private let cProgressTrampoline: iloader_progress_callback_t = { progress, stagePtr, ctx in
    guard let ctx else { return }
    let box = Unmanaged<ProgressBox>.fromOpaque(ctx).takeUnretainedValue()
    let stage = stagePtr.map { String(cString: $0) } ?? ""
    box.handler(progress, stage)
}

enum RustBridge {
    private static func takeString(_ ptr: UnsafeMutablePointer<CChar>?) -> String {
        guard let ptr else { return "{\"ok\":false,\"error\":\"Null pointer from Rust\"}" }
        defer { iloader_free_string(ptr) }
        return String(cString: ptr)
    }

    private struct CoreVersion: Decodable {
        let version: String
        let engine: String
    }

    /// `iloader_version` devuelve `{version, engine}`, no un String: decodificarlo como
    /// String fallaba y, como iba antes de `initialize`, Rust se quedaba sin storage_dir
    /// y guardaba llave, anisette y sesión en `/tmp/iloader-ios-storage` (iOS lo purga).
    static func version() throws -> String {
        let v = try ApiEnvelope<CoreVersion>.decode(takeString(iloader_version()))
        return "\(v.version) (\(v.engine))"
    }

    static func initialize(storageDir: String) throws -> String {
        let json = storageDir.withCString { takeString(iloader_init($0)) }
        return try ApiEnvelope<String>.decode(json)
    }

    static func inspectIPA(path: String) throws -> IpaMetadata {
        let json = path.withCString { takeString(iloader_inspect_ipa($0)) }
        return try ApiEnvelope<IpaMetadata>.decode(json)
    }

    /// Copia a `destDir` los archivos del icono. Lista vacía: el `.ipa` no trae icono.
    static func extractIcon(ipaPath: String, destDir: String) throws -> [String] {
        let json = ipaPath.withCString { ipa in
            destDir.withCString { takeString(iloader_extract_icon(ipa, $0)) }
        }
        return try ApiEnvelope<[String]>.decode(json)
    }

    static func zipApp(_ app: URL, to ipa: URL) throws {
        let json = app.path.withCString { from in
            ipa.path.withCString { takeString(iloader_zip_app(from, $0)) }
        }
        _ = try ApiEnvelope<Bool>.decode(json)
    }

    static func inspectPairing(path: String) throws -> PairingSummary {
        let json = path.withCString { takeString(iloader_inspect_pairing($0)) }
        return try ApiEnvelope<PairingSummary>.decode(json)
    }

    static func probeDevice(pairingPath: String, hostIp: String) throws -> DeviceProbeInfo {
        let json = pairingPath.withCString { pPtr in
            hostIp.withCString { ipPtr in
                takeString(iloader_probe_device(pPtr, ipPtr))
            }
        }
        return try ApiEnvelope<DeviceProbeInfo>.decode(json)
    }

    static func login(
        email: String,
        password: String,
        anisetteUrl: String,
        autoRevokeMaxCerts: Bool,
        tfaHandler: @escaping (String) -> String?
    ) throws -> LoginInfo {
        let box = TwoFactorBox(tfaHandler)
        // Rust puede solicitar 2FA hasta que vuelve la llamada síncrona.
        defer { withExtendedLifetime(box) {} }
        let ctx = Unmanaged.passUnretained(box).toOpaque()
        let json = email.withCString { ePtr in
            password.withCString { pPtr in
                anisetteUrl.withCString { aPtr in
                    takeString(
                        iloader_login(
                            ePtr,
                            pPtr,
                            aPtr,
                            autoRevokeMaxCerts,
                            cTfaTrampoline,
                            ctx
                        )
                    )
                }
            }
        }
        return try ApiEnvelope<LoginInfo>.decode(json)
    }

    static func loggedInAs() throws -> LoginInfo? {
        try ApiEnvelope<LoginInfo>.decodeOptional(takeString(iloader_logged_in_as()))
    }

    static func logout() throws {
        _ = try ApiEnvelope<Bool>.decode(takeString(iloader_logout()))
    }

    static func resetAnisette() throws {
        _ = try ApiEnvelope<Bool>.decode(takeString(iloader_reset_anisette()))
    }

    static func listCertificates() throws -> [CertInfo] {
        try ApiEnvelope<[CertInfo]>.decode(takeString(iloader_list_certificates()))
    }

    static func revokeCertificate(serialNumber: String) throws {
        let json = serialNumber.withCString { takeString(iloader_revoke_certificate($0)) }
        _ = try ApiEnvelope<Bool>.decode(json)
    }

    static func listAppIds() throws -> AppIdsPayload {
        try ApiEnvelope<AppIdsPayload>.decode(takeString(iloader_list_app_ids()))
    }

    static func deleteAppId(appIdId: String) throws {
        let json = appIdId.withCString { takeString(iloader_delete_app_id($0)) }
        _ = try ApiEnvelope<Bool>.decode(json)
    }

    static func signIPA(
        ipaPath: String,
        outIpaPath: String,
        increasedMemoryLimit: Bool,
        onProgress: @escaping (Float, String) -> Void
    ) throws -> SignResult {
        let box = ProgressBox(onProgress)
        let ctx = Unmanaged.passUnretained(box).toOpaque()
        let json = ipaPath.withCString { srcPtr in
            outIpaPath.withCString { dstPtr in
                takeString(
                    iloader_sign_ipa(
                        srcPtr,
                        dstPtr,
                        increasedMemoryLimit,
                        cProgressTrampoline,
                        ctx
                    )
                )
            }
        }
        return try ApiEnvelope<SignResult>.decode(json)
    }

    static func installIPA(
        ipaPath: String,
        pairingPath: String,
        hostIp: String,
        increasedMemoryLimit: Bool,
        onProgress: @escaping (Float, String) -> Void
    ) throws -> InstallResult {
        let box = ProgressBox(onProgress)
        let ctx = Unmanaged.passUnretained(box).toOpaque()
        let json = ipaPath.withCString { ipaPtr in
            pairingPath.withCString { pairPtr in
                hostIp.withCString { ipPtr in
                    takeString(
                        iloader_install_ipa(
                            ipaPtr,
                            pairPtr,
                            ipPtr,
                            increasedMemoryLimit,
                            cProgressTrampoline,
                            ctx
                        )
                    )
                }
            }
        }
        return try ApiEnvelope<InstallResult>.decode(json)
    }

    static func fastRefreshProfile(
        bundleId: String,
        pairingPath: String,
        hostIp: String
    ) throws -> FastRefreshResult {
        let json = bundleId.withCString { bidPtr in
            pairingPath.withCString { pairPtr in
                hostIp.withCString { ipPtr in
                    takeString(iloader_fast_refresh_profile(bidPtr, pairPtr, ipPtr))
                }
            }
        }
        return try ApiEnvelope<FastRefreshResult>.decode(json)
    }

    static func extractGuestIPA(
        ipaPath: String,
        destAppDir: String
    ) throws -> ExtractedGuestInfo {
        let json = ipaPath.withCString { ipaPtr in
            destAppDir.withCString { destPtr in
                takeString(iloader_extract_guest_ipa(ipaPtr, destPtr))
            }
        }
        return try ApiEnvelope<ExtractedGuestInfo>.decode(json)
    }

    static func signGuestBundle(
        guestAppDir: String,
        hostBundleId: String
    ) throws -> GuestSignResult {
        let json = guestAppDir.withCString { dirPtr in
            hostBundleId.withCString { bidPtr in
                takeString(iloader_sign_guest_bundle(dirPtr, bidPtr))
            }
        }
        return try ApiEnvelope<GuestSignResult>.decode(json)
    }

    static func signMachoJITLess(
        machoPath: String,
        identifier: String
    ) throws -> GuestSignResult {
        let json = machoPath.withCString { pathPtr in
            identifier.withCString { idPtr in
                takeString(iloader_sign_macho_jitless(pathPtr, idPtr))
            }
        }
        return try ApiEnvelope<GuestSignResult>.decode(json)
    }

    static func activeCertificateStatus() throws -> ActiveCertificateStatus {
        try ApiEnvelope<ActiveCertificateStatus>.decode(takeString(iloader_active_certificate_status()))
    }

    // MARK: - iLoader Music (metadatos y etiquetado Rust)

    static func musicParseName(name: String, path: String? = nil) throws -> MusicNameParse {
        let json: String = name.withCString { nPtr in
            if let path, !path.isEmpty {
                return path.withCString { pPtr in
                    takeString(iloader_music_parse_name(nPtr, pPtr))
                }
            } else {
                return takeString(iloader_music_parse_name(nPtr, nil))
            }
        }
        return try ApiEnvelope<MusicNameParse>.decode(json)
    }

    static func musicPlanTags(
        requests: [MusicPlanRequest],
        settings: MusicTagSettings,
        cacheDir: String,
        onProgress: @escaping (Float, String) -> Void
    ) throws -> MusicPlanResponse {
        let reqData = try JSONEncoder().encode(requests)
        let setData = try JSONEncoder().encode(settings)
        let reqStr = String(data: reqData, encoding: .utf8) ?? "[]"
        let setStr = String(data: setData, encoding: .utf8) ?? "{}"
        let box = ProgressBox(onProgress)
        let ctx = Unmanaged.passUnretained(box).toOpaque()
        let json = reqStr.withCString { rPtr in
            setStr.withCString { sPtr in
                cacheDir.withCString { cPtr in
                    takeString(iloader_music_plan_tags(rPtr, sPtr, cPtr, cProgressTrampoline, ctx))
                }
            }
        }
        return try ApiEnvelope<MusicPlanResponse>.decode(json)
    }

    static func musicApplyTags(
        rows: [MusicApplyRow],
        settings: MusicTagSettings,
        manifestDir: String,
        onProgress: @escaping (Float, String) -> Void
    ) throws -> MusicApplyResult {
        let rowsData = try JSONEncoder().encode(rows)
        let setData = try JSONEncoder().encode(settings)
        let rowsStr = String(data: rowsData, encoding: .utf8) ?? "[]"
        let setStr = String(data: setData, encoding: .utf8) ?? "{}"
        let box = ProgressBox(onProgress)
        let ctx = Unmanaged.passUnretained(box).toOpaque()
        let json = rowsStr.withCString { rPtr in
            setStr.withCString { sPtr in
                manifestDir.withCString { mPtr in
                    takeString(iloader_music_apply_tags(rPtr, sPtr, mPtr, cProgressTrampoline, ctx))
                }
            }
        }
        return try ApiEnvelope<MusicApplyResult>.decode(json)
    }

    static func musicListManifests(manifestDir: String) throws -> [MusicManifestSummary] {
        let json = manifestDir.withCString { takeString(iloader_music_list_manifests($0)) }
        return try ApiEnvelope<[MusicManifestSummary]>.decode(json)
    }

    static func musicRevertTags(manifestPath: String, indices: [Int]? = nil) throws -> MusicRevertResult {
        let idxStr: String
        if let indices {
            let d = try JSONEncoder().encode(indices)
            idxStr = String(data: d, encoding: .utf8) ?? "null"
        } else {
            idxStr = "null"
        }
        let json = manifestPath.withCString { pPtr in
            idxStr.withCString { iPtr in
                takeString(iloader_music_revert_tags(pPtr, iPtr))
            }
        }
        return try ApiEnvelope<MusicRevertResult>.decode(json)
    }

    // MARK: - Túnel directo YouTube -> iPhone (FFI)

    static func ytResolve(input: String) throws -> YtPlaylistInfo {
        let json = input.withCString { takeString(iloader_yt_resolve($0)) }
        return try ApiEnvelope<YtPlaylistInfo>.decode(json)
    }

    static func ytDownloadAudio(
        videoId: String,
        destPath: String,
        onProgress: @escaping (Float, String) -> Void
    ) throws -> YtDownloadResult {
        let box = ProgressBox(onProgress)
        let ctx = Unmanaged.passUnretained(box).toOpaque()
        let json = videoId.withCString { vPtr in
            destPath.withCString { dPtr in
                takeString(iloader_yt_download_audio(vPtr, dPtr, cProgressTrampoline, ctx))
            }
        }
        return try ApiEnvelope<YtDownloadResult>.decode(json)
    }

    static func ytWriteBasicTags(
        filePath: String,
        title: String,
        artist: String?,
        album: String?,
        thumbnailUrl: String?
    ) throws -> YtBasicTagResult {
        let aStr = artist ?? ""
        let alStr = album ?? ""
        let tStr = thumbnailUrl ?? ""
        let json = filePath.withCString { fPtr in
            title.withCString { tiPtr in
                aStr.withCString { aPtr in
                    alStr.withCString { alPtr in
                        tStr.withCString { thPtr in
                            takeString(iloader_yt_write_basic_tags(fPtr, tiPtr, aPtr, alPtr, thPtr))
                        }
                    }
                }
            }
        }
        return try ApiEnvelope<YtBasicTagResult>.decode(json)
    }

    static func ytOAuthStatus(configDir: String) throws -> YtOAuthStatus {
        let json = configDir.withCString { takeString(iloader_yt_oauth_status($0)) }
        return try ApiEnvelope<YtOAuthStatus>.decode(json)
    }

    static func ytOAuthImportJSON(configDir: String, rawJSON: String) throws -> YtOAuthStatus {
        let json = configDir.withCString { dPtr in
            rawJSON.withCString { jPtr in
                takeString(iloader_yt_oauth_import_json(dPtr, jPtr))
            }
        }
        return try ApiEnvelope<YtOAuthStatus>.decode(json)
    }

    static func ytOAuthSaveConfig(configDir: String, clientId: String, clientSecret: String) throws -> YtOAuthStatus {
        let json = configDir.withCString { dPtr in
            clientId.withCString { idPtr in
                clientSecret.withCString { secPtr in
                    takeString(iloader_yt_oauth_save_config(dPtr, idPtr, secPtr))
                }
            }
        }
        return try ApiEnvelope<YtOAuthStatus>.decode(json)
    }

    static func ytOAuthBeginLogin(configDir: String) throws -> YtOAuthLoginStart {
        let json = configDir.withCString { takeString(iloader_yt_oauth_begin_login($0)) }
        return try ApiEnvelope<YtOAuthLoginStart>.decode(json)
    }

    static func ytOAuthWaitLogin(configDir: String) throws -> YtOAuthStatus {
        let json = configDir.withCString { takeString(iloader_yt_oauth_wait_login($0)) }
        return try ApiEnvelope<YtOAuthStatus>.decode(json)
    }

    static func ytOAuthCancelLogin() {
        _ = takeString(iloader_yt_oauth_cancel_login())
    }

    static func ytOAuthDisconnect(configDir: String) throws -> YtOAuthStatus {
        let json = configDir.withCString { takeString(iloader_yt_oauth_disconnect($0)) }
        return try ApiEnvelope<YtOAuthStatus>.decode(json)
    }

    static func ytOAuthListPlaylists(configDir: String) throws -> [YtPlaylistSummary] {
        let json = configDir.withCString { takeString(iloader_yt_oauth_list_playlists($0)) }
        return try ApiEnvelope<[YtPlaylistSummary]>.decode(json)
    }

    static func ytOAuthListPlaylistItems(
        configDir: String,
        playlistId: String,
        title: String?
    ) throws -> YtPlaylistInfo {
        let tStr = title ?? ""
        let json = configDir.withCString { dPtr in
            playlistId.withCString { pPtr in
                tStr.withCString { tPtr in
                    takeString(iloader_yt_oauth_list_playlist_items(dPtr, pPtr, tPtr))
                }
            }
        }
        return try ApiEnvelope<YtPlaylistInfo>.decode(json)
    }
}
