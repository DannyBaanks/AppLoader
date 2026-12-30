#ifndef APPLOADER_CONTAINER_HOST_H
#define APPLOADER_CONTAINER_HOST_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Converts a guest Mach-O executable (`MH_EXECUTE`) to `MH_DYLIB` using upstream
/// LiveContainer's `LCPatchExecSlice` + `LCPatchAddRPath`, with external tweak injection
/// disabled by default (`inject_tweaks = false`).
/// Returns 0 on success, -1 if encrypted (FairPlay), -2 on other error.
int al_patch_macho_for_container(
    const char *exec_path,
    bool inject_tweaks,
    char *err_buf,
    size_t err_cap
);

/// Runs the in-process JIT-less diagnostic by `dlopen`ing a signed `TestJITLess.dylib`
/// and verifying that its constructor set `LC_JITLESS_TEST_LOADED=1`.
/// Returns 0 on PASS, non-zero on failure.
int al_run_jitless_dylib_test(
    const char *signed_dylib_path,
    char *detail_buf,
    size_t detail_cap
);

/// Resolves the embedded `LiveProcess.appex` bundle identifier if installed & discoverable
/// by PlugInKit (`NSExtension`). Returns true if found.
bool al_liveprocess_bundle_id(char *out_buf, size_t out_cap);

/// Callback invoked when the LiveProcess kernel-isolation audit completes.
typedef void (*al_audit_callback_t)(
    bool extension_available,
    bool sandbox_blocked,
    bool keychain_blocked,
    bool jitless_in_extension_ok,
    int child_pid,
    const char *report_json,
    void *ctx
);

/// Spawns `LiveProcess.appex` in audit probe mode to empirically verify:
/// 1) `LiveProcess` runs in a separate PID / kernel sandbox that cannot open `private_admin_dir`
/// 2) `LiveProcess` cannot read AppLoader's `keychain_service` item
/// 3) (Optional) `LiveProcess` can `dlopen` a Rust-signed `TestJITLess.dylib` (JIT-less in extension).
void al_run_liveprocess_security_audit(
    const char *private_admin_dir,
    const char *keychain_service,
    const char *signed_test_dylib_path,
    al_audit_callback_t callback,
    void *ctx
);

/// Callback invoked for guest scene lifecycle events.
typedef void (*al_scene_event_callback_t)(
    int event_kind, // 0 = started (pid > 0), 1 = error, 2 = exited
    int pid,
    const char *message,
    void *ctx
);

/// Creates a retained `UIViewController*` (returned as `void*`, transfer ownership via CFBridgingRelease / Unmanaged)
/// that launches `guest_folder_name` inside an isolated `LiveProcess.appex` instance using
/// Security-Scoped Bookmarks restricted ONLY to `guest_bundle_path` and `guest_data_path`.
void *al_create_guest_scene_controller(
    const char *guest_folder_name,
    const char *data_uuid,
    const char *lc_home_path,
    const char *guest_bundle_path,
    const char *guest_data_path,
    bool jitless_enabled,
    al_scene_event_callback_t callback,
    void *ctx
);

/// Replaces the bookmarks made from the paths with ones lent by the main AppLoader.
/// `plist` is a serialized array of NSData. Call before the controller appears.
void al_set_guest_bookmarks(void *controller_ptr, const void *plist, size_t length);

/// Terminates the guest `LiveProcess.appex` hosted by `controller_ptr`.
void al_terminate_guest_scene_controller(void *controller_ptr);

#ifdef __cplusplus
}
#endif

#endif /* APPLOADER_CONTAINER_HOST_H */
