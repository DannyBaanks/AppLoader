#ifndef ILOADER_IOS_H
#define ILOADER_IOS_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Callback de código 2FA:
// `method_json` contiene metadata JSON de Apple (p.ej. tipo de método 2FA).
// Debe escribir el código de 6 dígitos (UTF-8 terminado en '\0') en `out_buf` (máximo `out_cap` bytes)
// y devolver true si el usuario proporcionó el código, o false si canceló.
typedef bool (*iloader_tfa_callback_t)(
    const char *method_json,
    char *out_buf,
    uintptr_t out_cap,
    void *ctx
);

// Callback de progreso (0.0 .. 1.0) + etapa legible en UTF-8.
typedef void (*iloader_progress_callback_t)(
    float progress,
    const char *stage,
    void *ctx
);

// Todas las funciones que devuelven `char *` retornan un JSON UTF-8 recién asignado
// que DEBE liberarse con `iloader_free_string`.
void iloader_free_string(char *ptr);

char *iloader_version(void);
char *iloader_init(const char *storage_dir);

char *iloader_inspect_ipa(const char *ipa_path);
/* Copia a dest_dir los archivos del icono; data = lista de nombres, vacía si el .ipa no trae icono. */
char *iloader_extract_icon(const char *ipa_path, const char *dest_dir);
/* Empaqueta una carpeta .app sin firmar como .ipa. */
char *iloader_zip_app(const char *app_dir, const char *out_ipa);
char *iloader_inspect_pairing(const char *pairing_path);
char *iloader_probe_device(const char *pairing_path, const char *host_ip);

char *iloader_login(
    const char *email,
    const char *password,
    const char *anisette_url,
    bool auto_revoke_max_certs,
    iloader_tfa_callback_t tfa_cb,
    void *tfa_ctx
);
char *iloader_logged_in_as(void);
char *iloader_logout(void);
char *iloader_reset_anisette(void);

char *iloader_list_certificates(void);
char *iloader_revoke_certificate(const char *serial_number);

char *iloader_list_app_ids(void);
char *iloader_delete_app_id(const char *app_id_id);

char *iloader_sign_ipa(
    const char *ipa_path,
    const char *out_ipa_path,
    bool increased_memory_limit,
    iloader_progress_callback_t progress_cb,
    void *progress_ctx
);

char *iloader_install_ipa(
    const char *ipa_path,
    const char *pairing_path,
    const char *host_ip,
    bool increased_memory_limit,
    iloader_progress_callback_t progress_cb,
    void *progress_ctx
);

char *iloader_fast_refresh_profile(
    const char *bundle_id,
    const char *pairing_path,
    const char *host_ip
);

char *iloader_extract_guest_ipa(
    const char *ipa_path,
    const char *dest_app_dir
);

char *iloader_sign_guest_bundle(
    const char *guest_app_dir,
    const char *host_bundle_id
);

char *iloader_sign_macho_jitless(
    const char *macho_path,
    const char *identifier
);

char *iloader_active_certificate_status(void);

// Motor de metadatos y etiquetado musical (iLoader Music)
char *iloader_music_parse_name(
    const char *name,
    const char *path
);
char *iloader_music_plan_tags(
    const char *requests_json,
    const char *settings_json,
    const char *cache_dir,
    iloader_progress_callback_t progress_cb,
    void *progress_ctx
);
char *iloader_music_apply_tags(
    const char *rows_json,
    const char *settings_json,
    const char *manifest_dir,
    iloader_progress_callback_t progress_cb,
    void *progress_ctx
);
char *iloader_music_list_manifests(const char *manifest_dir);
char *iloader_music_revert_tags(
    const char *manifest_path,
    const char *indices_json
);

// Túnel directo YouTube -> iPhone (búsqueda, playlists, OAuth2 PKCE, descarga M4A directa)
char *iloader_yt_resolve(const char *input);
char *iloader_yt_download_audio(
    const char *video_id,
    const char *dest_path,
    iloader_progress_callback_t progress_cb,
    void *progress_ctx
);
char *iloader_yt_write_basic_tags(
    const char *file_path,
    const char *title,
    const char *artist,
    const char *album,
    const char *thumbnail_url
);
char *iloader_yt_oauth_status(const char *config_dir);
char *iloader_yt_oauth_import_json(const char *config_dir, const char *raw_json);
char *iloader_yt_oauth_save_config(
    const char *config_dir,
    const char *client_id,
    const char *client_secret
);
char *iloader_yt_oauth_begin_login(const char *config_dir);
char *iloader_yt_oauth_wait_login(const char *config_dir);
char *iloader_yt_oauth_cancel_login(void);
char *iloader_yt_oauth_disconnect(const char *config_dir);
char *iloader_yt_oauth_list_playlists(const char *config_dir);
char *iloader_yt_oauth_list_playlist_items(
    const char *config_dir,
    const char *playlist_id,
    const char *title
);

#ifdef __cplusplus
}
#endif

#endif // ILOADER_IOS_H
