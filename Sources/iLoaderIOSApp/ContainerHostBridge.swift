import Foundation
import UIKit
#if APPLOADER_LIVECONTAINER
import CContainerHost
#endif

struct JITLessDiagnosticResult: Equatable {
    let passed: Bool
    let detail: String
    let testedAt: Date
}

struct LiveProcessSecurityAuditResult: Equatable {
    let extensionAvailable: Bool
    let sandboxBlocked: Bool
    let keychainBlocked: Bool
    let jitlessInExtensionOK: Bool
    let childPid: Int
    let reportJSON: String
    let auditedAt: Date

    var allSecurityBoundariesHold: Bool {
        extensionAvailable && sandboxBlocked && keychainBlocked
    }
}

enum GuestSceneEvent {
    case started(pid: Int, message: String)
    case error(message: String)
    case exited(message: String)
}

final class GuestSceneCallbackBox {
    let handler: (GuestSceneEvent) -> Void
    init(_ handler: @escaping (GuestSceneEvent) -> Void) {
        self.handler = handler
    }
}

final class GuestSceneHandle {
    private weak var controller: UIViewController?
    private let callbackBox: GuestSceneCallbackBox

    init(controller: UIViewController?, callbackBox: GuestSceneCallbackBox) {
        self.controller = controller
        self.callbackBox = callbackBox
    }

    func terminate() {
        #if APPLOADER_LIVECONTAINER
        if let vc = controller {
            let ptr = Unmanaged.passUnretained(vc).toOpaque()
            al_terminate_guest_scene_controller(ptr)
            controller = nil
        }
        #endif
    }

    deinit {
        terminate()
    }
}

#if APPLOADER_LIVECONTAINER
private final class AuditContinuationBox {
    let continuation: CheckedContinuation<LiveProcessSecurityAuditResult, Never>
    init(_ continuation: CheckedContinuation<LiveProcessSecurityAuditResult, Never>) {
        self.continuation = continuation
    }
}

private let cAuditTrampoline: al_audit_callback_t = { extAvail, sandboxBlk, kcBlk, jitlessOK, pid, jsonPtr, ctx in
    guard let ctx else { return }
    let box = Unmanaged<AuditContinuationBox>.fromOpaque(ctx).takeRetainedValue()
    let json = jsonPtr.map { String(cString: $0) } ?? "{}"
    let res = LiveProcessSecurityAuditResult(
        extensionAvailable: extAvail,
        sandboxBlocked: sandboxBlk,
        keychainBlocked: kcBlk,
        jitlessInExtensionOK: jitlessOK,
        childPid: Int(pid),
        reportJSON: json,
        auditedAt: Date()
    )
    box.continuation.resume(returning: res)
}

private let cSceneEventTrampoline: al_scene_event_callback_t = { kind, pid, msgPtr, ctx in
    guard let ctx else { return }
    let box = Unmanaged<GuestSceneCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
    let msg = msgPtr.map { String(cString: $0) } ?? ""
    switch kind {
    case 0:
        box.handler(.started(pid: Int(pid), message: msg))
    case 2:
        box.handler(.exited(message: msg))
    default:
        box.handler(.error(message: msg))
    }
}
#endif

enum ContainerHostError: Error, LocalizedError {
    case runtimeDisabled
    case fairplayEncrypted(String)
    case patchFailed(String)

    var errorDescription: String? {
        switch self {
        case .runtimeDisabled:
            return "Esta compilación de AppLoader corresponde a la variante nativa sin runtime LiveContainer."
        case .fairplayEncrypted(let msg), .patchFailed(let msg):
            return msg
        }
    }
}

enum ContainerHostBridge {
    static var isRuntimeCompiled: Bool {
        #if APPLOADER_LIVECONTAINER
        return true
        #else
        return false
        #endif
    }

    static func liveProcessBundleId() -> String? {
        #if APPLOADER_LIVECONTAINER
        var buf = [CChar](repeating: 0, count: 256)
        let ok = al_liveprocess_bundle_id(&buf, buf.count)
        guard ok else { return nil }
        let s = String(cString: buf)
        return s.isEmpty ? nil : s
        #else
        return nil
        #endif
    }

    static func patchMachO(execPath: String, injectTweaks: Bool = false) throws -> String {
        #if APPLOADER_LIVECONTAINER
        var errBuf = [CChar](repeating: 0, count: 512)
        let rc = execPath.withCString { ptr in
            al_patch_macho_for_container(ptr, injectTweaks, &errBuf, errBuf.count)
        }
        let detail = String(cString: errBuf)
        if rc == 0 {
            return detail.isEmpty ? "ok" : detail
        }
        if rc == -1 {
            throw ContainerHostError.fairplayEncrypted(
                detail.isEmpty ? "Binario cifrado con FairPlay DRM." : detail
            )
        }
        throw ContainerHostError.patchFailed(
            detail.isEmpty ? "Error parcheando Mach-O para LiveContainer (rc=\(rc))." : detail
        )
        #else
        throw ContainerHostError.runtimeDisabled
        #endif
    }

    static func runJITLessDylibTest(signedDylibPath: String) -> JITLessDiagnosticResult {
        #if APPLOADER_LIVECONTAINER
        var detailBuf = [CChar](repeating: 0, count: 2048)
        let rc = signedDylibPath.withCString { ptr in
            al_run_jitless_dylib_test(ptr, &detailBuf, detailBuf.count)
        }
        let detail = String(cString: detailBuf)
        return JITLessDiagnosticResult(
            passed: rc == 0,
            detail: detail.isEmpty ? (rc == 0 ? "PASS" : "Error rc=\(rc)") : detail,
            testedAt: Date()
        )
        #else
        return JITLessDiagnosticResult(
            passed: false,
            detail: ContainerHostError.runtimeDisabled.localizedDescription,
            testedAt: Date()
        )
        #endif
    }

    static func runSecurityAudit(
        privateAdminDir: String,
        keychainService: String,
        signedTestDylibPath: String?
    ) async -> LiveProcessSecurityAuditResult {
        #if APPLOADER_LIVECONTAINER
        return await withCheckedContinuation { continuation in
            let box = AuditContinuationBox(continuation)
            let ctx = Unmanaged.passRetained(box).toOpaque()
            privateAdminDir.withCString { dirPtr in
                keychainService.withCString { kcPtr in
                    if let dylib = signedTestDylibPath, !dylib.isEmpty {
                        dylib.withCString { dylibPtr in
                            al_run_liveprocess_security_audit(dirPtr, kcPtr, dylibPtr, cAuditTrampoline, ctx)
                        }
                    } else {
                        al_run_liveprocess_security_audit(dirPtr, kcPtr, nil, cAuditTrampoline, ctx)
                    }
                }
            }
        }
        #else
        return LiveProcessSecurityAuditResult(
            extensionAvailable: false,
            sandboxBlocked: false,
            keychainBlocked: false,
            jitlessInExtensionOK: false,
            childPid: 0,
            reportJSON: "{\"error\":\"Runtime LiveContainer desactivado en esta variante\"}",
            auditedAt: Date()
        )
        #endif
    }

    @MainActor
    static func createGuestSceneController(
        guestFolderName: String,
        dataUUID: String,
        lcHomePath: String,
        guestBundlePath: String,
        guestDataPath: String,
        jitlessEnabled: Bool,
        lentBookmarks: [Data]? = nil,
        onEvent: @escaping (GuestSceneEvent) -> Void
    ) -> (controller: UIViewController, handle: GuestSceneHandle)? {
        #if APPLOADER_LIVECONTAINER
        let box = GuestSceneCallbackBox(onEvent)
        let ctx = Unmanaged.passUnretained(box).toOpaque()
        let rawPtr: UnsafeMutableRawPointer? = guestFolderName.withCString { folderPtr in
            dataUUID.withCString { uuidPtr in
                lcHomePath.withCString { homePtr in
                    guestBundlePath.withCString { bundlePtr in
                        guestDataPath.withCString { dataPtr in
                            al_create_guest_scene_controller(
                                folderPtr,
                                uuidPtr,
                                homePtr,
                                bundlePtr,
                                dataPtr,
                                jitlessEnabled,
                                cSceneEventTrampoline,
                                ctx
                            )
                        }
                    }
                }
            }
        }
        guard let rawPtr else { return nil }
        if let lentBookmarks,
           let plist = try? PropertyListSerialization.data(fromPropertyList: lentBookmarks, format: .binary, options: 0) {
            plist.withUnsafeBytes { al_set_guest_bookmarks(rawPtr, $0.baseAddress, $0.count) }
        }
        let vc = Unmanaged<UIViewController>.fromOpaque(rawPtr).takeRetainedValue()
        let handle = GuestSceneHandle(controller: vc, callbackBox: box)
        return (vc, handle)
        #else
        onEvent(.error(message: ContainerHostError.runtimeDisabled.localizedDescription))
        return nil
        #endif
    }
}
