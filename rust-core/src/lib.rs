pub mod icon;
pub mod music;

use std::{
    ffi::{CStr, CString, c_char, c_void},
    fs,
    io::Read,
    net::IpAddr,
    path::{Path, PathBuf},
    sync::{Mutex, OnceLock},
};

use apple_codesign_quick::{MachOSigningConfig, RustCryptoCmsSigner, sign_macho_file};
use futures::FutureExt;
use idevice::{
    IdeviceService,
    afc::{AfcClient, opcode::AfcFopenMode},
    heartbeat::HeartbeatClient,
    installation_proxy::InstallationProxyClient,
    lockdown::LockdownClient,
    misagent::MisagentClient,
    pairing_file::PairingFile,
    provider::TcpProvider,
};
use isideload::{
    AnisetteStorage,
    anisette::remote_v3::{ANISETTE_STATE_KEY, RemoteV3AnisetteProvider},
    auth::apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse},
    dev::{
        app_ids::AppIdsApi,
        certificates::CertificatesApi,
        developer_session::DeveloperSession,
    },
    sideload::{
        SideloaderBuilder,
        builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior},
        cert_identity::{APPLE_ROOT, APPLE_WWDR_G3_CERTIFICATE_DER, CertificateIdentity},
        sideloader::Sideloader,
    },
    util::{
        callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox},
        fs_storage::FsStorage,
        storage::SideloadingStorage,
    },
};
use serde::Serialize;
use tokio::runtime::Runtime;
use x509_cert::{Certificate as X509Certificate, der::Decode};
use zip::{CompressionMethod, ZipArchive, ZipWriter, write::SimpleFileOptions};

pub type TfaCallback = extern "C" fn(
    method_json: *const c_char,
    out_buf: *mut c_char,
    out_cap: usize,
    ctx: *mut c_void,
) -> bool;

pub type ProgressCallback =
    extern "C" fn(progress: f32, stage: *const c_char, ctx: *mut c_void);

#[derive(Clone, Copy)]
struct SendPtr(*mut c_void);
unsafe impl Send for SendPtr {}
unsafe impl Sync for SendPtr {}

type AppSideloader = Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>;

struct CoreState {
    storage_dir: Option<PathBuf>,
    sideloader: Option<AppSideloader>,
    team_id: Option<String>,
    team_name: Option<String>,
}

static RUNTIME: OnceLock<Runtime> = OnceLock::new();
static STATE: OnceLock<Mutex<CoreState>> = OnceLock::new();

fn runtime() -> Result<&'static Runtime, String> {
    if let Some(rt) = RUNTIME.get() {
        return Ok(rt);
    }
    let _ = rustls::crypto::ring::default_provider().install_default();
    let rt = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .worker_threads(2)
        .thread_name("iloader-core")
        .build()
        .map_err(|e| format!("Failed to create Tokio runtime: {e}"))?;
    let _ = RUNTIME.set(rt);
    RUNTIME
        .get()
        .ok_or_else(|| "Tokio runtime unavailable".to_string())
}

fn state() -> &'static Mutex<CoreState> {
    STATE.get_or_init(|| {
        Mutex::new(CoreState {
            storage_dir: None,
            sideloader: None,
            team_id: None,
            team_name: None,
        })
    })
}

fn get_storage_dir() -> Result<PathBuf, String> {
    let guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
    let dir = guard
        .storage_dir
        .clone()
        .unwrap_or_else(|| std::env::temp_dir().join("iloader-ios-storage"));
    fs::create_dir_all(&dir).map_err(|e| format!("Cannot create storage dir: {e}"))?;
    Ok(dir)
}

/// Guarda el error completo de firma (con toda la cadena de contexto de rootcause) en
/// `<storage>/last_sign_error.txt`: la alerta de la UI lo trunca y el syslog no lleva los
/// logs de Rust. Devuelve `msg` (lo que ve la UI) para propagarlo.
fn record_sign_error(msg: String, full: &str) -> String {
    if let Ok(dir) = get_storage_dir() {
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        let _ = fs::write(dir.join("last_sign_error.txt"), format!("unix={stamp}\n{msg}\n\n{full}\n"));
    }
    msg
}

/// Nombre de máquina con el que AppLoader registra su certificado si no hay identidad compartida.
const DEFAULT_MACHINE_NAME: &str = "iLoaderIOS";
/// Carpeta (dentro del storage de Rust) donde la PC deja la identidad de firma compartida:
/// `key.pem` (PKCS#8) y `machine_name.txt`. Ruta en el iPhone:
/// `Documents/iLoaderIOS/rust-storage/shared_identity/`.
const SHARED_IDENTITY_DIR: &str = "shared_identity";

/// Nombre de máquina para buscar/crear el certificado: el de la identidad compartida si existe.
fn signing_machine_name() -> String {
    get_storage_dir()
        .ok()
        .and_then(|d| fs::read_to_string(d.join(SHARED_IDENTITY_DIR).join("machine_name.txt")).ok())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| DEFAULT_MACHINE_NAME.to_string())
}

/// Cuenta gratis = 2 certificados; con iloader, el daemon de la PC y AppLoader había 3
/// firmadores revocándose entre sí. Si la PC dejó su identidad en `shared_identity/`,
/// AppLoader adopta esa llave como la suya (isideload la guarda en `{sha256(email)}/key`,
/// PKCS#8 DER) y usa el mismo nombre de máquina: `CertificateIdentity::retrieve` encuentra
/// entonces el certificado del daemon y no pide uno nuevo. La llave propia anterior se
/// conserva como `key.own` (no se borra). Devuelve el nombre de máquina adoptado.
pub fn adopt_shared_identity(storage: &Path, email: &str) -> Result<Option<String>, String> {
    use rsa::pkcs8::{DecodePrivateKey, EncodePrivateKey};
    use sha2::{Digest, Sha256};
    let dir = storage.join(SHARED_IDENTITY_DIR);
    let Ok(pem) = fs::read_to_string(dir.join("key.pem")) else {
        return Ok(None);
    };
    let machine = fs::read_to_string(dir.join("machine_name.txt"))
        .map(|s| s.trim().to_string())
        .ok()
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "shared_identity/key.pem sin machine_name.txt".to_string())?;
    let key = rsa::RsaPrivateKey::from_pkcs8_pem(&pem)
        .map_err(|e| format!("shared_identity/key.pem no es una llave RSA PKCS#8: {e}"))?;
    let der = key.to_pkcs8_der().map_err(|e| format!("PKCS#8 DER: {e}"))?;

    let email_hash: String = Sha256::digest(email.as_bytes()).iter().map(|b| format!("{b:02x}")).collect();
    let key_dir = storage.join(&email_hash);
    fs::create_dir_all(&key_dir).map_err(|e| format!("Cannot create key dir: {e}"))?;
    let key_path = key_dir.join("key");
    let current = fs::read(&key_path).ok();
    if current.as_deref() != Some(der.as_bytes()) {
        if let Some(old) = current
            && !key_dir.join("key.own").exists()
        {
            fs::write(key_dir.join("key.own"), old).map_err(|e| format!("backup key.own: {e}"))?;
        }
        fs::write(&key_path, der.as_bytes()).map_err(|e| format!("write key: {e}"))?;
    }
    Ok(Some(machine))
}

/// Builds anteriores decodificaban mal `iloader_version` y nunca llegaban a `iloader_init`,
/// así que isideload guardó llave/anisette en el respaldo de `/tmp`. Copia (sin borrar el
/// origen) lo que falte en el storage real: estados de Anisette y carpetas `{sha256(email)}`.
/// Nunca sobrescribe; `staging` y `last_sign_error.txt` no se copian.
pub fn migrate_fallback_storage(from: &Path, to: &Path) -> Result<usize, String> {
    fn copy_tree(src: &Path, dst: &Path, n: &mut usize) -> std::io::Result<()> {
        if src.is_dir() {
            fs::create_dir_all(dst)?;
            for e in fs::read_dir(src)? {
                let e = e?;
                copy_tree(&e.path(), &dst.join(e.file_name()), n)?;
            }
        } else if !dst.exists() {
            fs::copy(src, dst)?;
            *n += 1;
        }
        Ok(())
    }
    if from == to || !from.is_dir() {
        return Ok(0);
    }
    let mut n = 0;
    for e in fs::read_dir(from).map_err(|e| e.to_string())? {
        let e = e.map_err(|e| e.to_string())?;
        let name = e.file_name().to_string_lossy().to_string();
        let is_hash = name.len() == 64 && name.bytes().all(|b| b.is_ascii_hexdigit());
        if name == ANISETTE_STATE_KEY || name == "anisette_state" || is_hash {
            copy_tree(&e.path(), &to.join(&name), &mut n).map_err(|e| e.to_string())?;
        }
    }
    Ok(n)
}

fn make_storage() -> Result<Box<dyn SideloadingStorage>, String> {
    Ok(Box::new(FsStorage::new(get_storage_dir()?)))
}

#[derive(Serialize)]
struct ApiResponse<T: Serialize> {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    data: Option<T>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

fn into_c_json<T: Serialize>(res: Result<T, String>) -> *mut c_char {
    let payload = match res {
        Ok(data) => ApiResponse {
            ok: true,
            data: Some(data),
            error: None,
        },
        Err(err) => ApiResponse::<T> {
            ok: false,
            data: None,
            error: Some(err),
        },
    };
    let json = serde_json::to_string(&payload)
        .unwrap_or_else(|_| "{\"ok\":false,\"error\":\"Serialization failure\"}".to_string());
    CString::new(json)
        .unwrap_or_else(|_| CString::new("{\"ok\":false,\"error\":\"Interior NUL\"}").unwrap())
        .into_raw()
}

fn cstr_to_string(ptr: *const c_char, name: &str) -> Result<String, String> {
    if ptr.is_null() {
        return Err(format!("Missing required argument: {name}"));
    }
    let s = unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .map_err(|_| format!("Invalid UTF-8 in {name}"))?;
    Ok(s.to_string())
}

fn emit_progress(cb: Option<ProgressCallback>, ctx: SendPtr, progress: f32, stage: &str) {
    if let Some(f) = cb
        && let Ok(c_stage) = CString::new(stage)
    {
        f(progress.clamp(0.0, 1.0), c_stage.as_ptr(), ctx.0);
    }
}

// ---------------- IPA inspection, FairPlay detection & safe extraction ----------------

const MAX_IPA_ENTRIES: usize = 50_000;
const MAX_IPA_UNPACKED_BYTES: u64 = 3 * 1024 * 1024 * 1024; // 3 GiB decompression guard

/// Validates a relative ZIP entry path against traversal, absolute paths, and null bytes.
pub fn is_safe_zip_rel_path(rel: &str) -> bool {
    if rel.is_empty() || rel.starts_with('/') || rel.starts_with('\\') || rel.contains('\0') {
        return false;
    }
    for comp in Path::new(rel).components() {
        match comp {
            std::path::Component::ParentDir
            | std::path::Component::RootDir
            | std::path::Component::Prefix(_) => return false,
            std::path::Component::Normal(_) | std::path::Component::CurDir => {}
        }
    }
    true
}

/// Inspects a Mach-O header (thin 64-bit, thin 32-bit, or FAT) for `LC_ENCRYPTION_INFO` (0x21)
/// or `LC_ENCRYPTION_INFO_64` (0x2C) with `cryptid != 0` (FairPlay DRM). Read-only check.
pub fn is_macho_fairplay_encrypted(bytes: &[u8]) -> bool {
    fn check_slice(slice: &[u8]) -> bool {
        if slice.len() < 32 {
            return false;
        }
        let magic = u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]);
        let (ncmds, header_size) = match magic {
            0xfeed_facf => (
                u32::from_le_bytes([slice[16], slice[17], slice[18], slice[19]]) as usize,
                32usize,
            ),
            0xfeed_face => (
                u32::from_le_bytes([slice[16], slice[17], slice[18], slice[19]]) as usize,
                28usize,
            ),
            _ => return false,
        };
        let mut offset = header_size;
        for _ in 0..ncmds.min(4096) {
            if offset + 8 > slice.len() {
                break;
            }
            let cmd = u32::from_le_bytes([
                slice[offset],
                slice[offset + 1],
                slice[offset + 2],
                slice[offset + 3],
            ]);
            let cmdsize = u32::from_le_bytes([
                slice[offset + 4],
                slice[offset + 5],
                slice[offset + 6],
                slice[offset + 7],
            ]) as usize;
            if cmdsize < 8 || offset + cmdsize > slice.len() {
                break;
            }
            // LC_ENCRYPTION_INFO (0x21) or LC_ENCRYPTION_INFO_64 (0x2C): cryptid at offset+16
            if (cmd == 0x21 || cmd == 0x2c) && cmdsize >= 20 {
                let cryptid = u32::from_le_bytes([
                    slice[offset + 16],
                    slice[offset + 17],
                    slice[offset + 18],
                    slice[offset + 19],
                ]);
                if cryptid != 0 {
                    return true;
                }
            }
            offset += cmdsize;
        }
        false
    }

    if bytes.len() < 8 {
        return false;
    }
    let be_magic = u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
    if be_magic == 0xcafe_babe {
        let nfat = u32::from_be_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]) as usize;
        for i in 0..nfat.min(16) {
            let entry_off = 8 + i * 20;
            if entry_off + 20 > bytes.len() {
                break;
            }
            let slice_off = u32::from_be_bytes([
                bytes[entry_off + 8],
                bytes[entry_off + 9],
                bytes[entry_off + 10],
                bytes[entry_off + 11],
            ]) as usize;
            let slice_size = u32::from_be_bytes([
                bytes[entry_off + 12],
                bytes[entry_off + 13],
                bytes[entry_off + 14],
                bytes[entry_off + 15],
            ]) as usize;
            if slice_off < bytes.len() {
                let end = slice_off.saturating_add(slice_size).min(bytes.len());
                if check_slice(&bytes[slice_off..end]) {
                    return true;
                }
            }
        }
        false
    } else {
        check_slice(bytes)
    }
}

fn is_macho_magic_file(path: &Path) -> bool {
    let Ok(mut f) = fs::File::open(path) else {
        return false;
    };
    let mut magic = [0u8; 4];
    if f.read_exact(&mut magic).is_err() {
        return false;
    }
    matches!(
        magic,
        [0xcf, 0xfa, 0xed, 0xfe]
            | [0xce, 0xfa, 0xed, 0xfe]
            | [0xca, 0xfe, 0xba, 0xbe]
            | [0xca, 0xfe, 0xba, 0xbf]
    )
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct IpaMetadata {
    pub app_name: String,
    pub bundle_id: String,
    pub version: String,
    pub short_version: String,
    pub min_os: String,
    pub executable: String,
    pub size_bytes: u64,
    pub estimated_unpacked_bytes: u64,
    pub has_extensions: bool,
    pub extension_names: Vec<String>,
    pub is_encrypted_fairplay: bool,
    pub app_loader_payload_sha256: String,
}

pub fn inspect_ipa_file(path: &Path) -> Result<IpaMetadata, String> {
    let meta = fs::metadata(path).map_err(|e| format!("Cannot read IPA: {e}"))?;
    if !meta.is_file() {
        return Err("IPA path is not a regular file".to_string());
    }
    let file = fs::File::open(path).map_err(|e| format!("Cannot open IPA: {e}"))?;
    let mut archive = ZipArchive::new(file).map_err(|e| format!("Invalid IPA archive: {e}"))?;
    if archive.len() > MAX_IPA_ENTRIES {
        return Err(format!("IPA excede el límite seguro de entradas ({MAX_IPA_ENTRIES})"));
    }

    let mut info_plist_name: Option<String> = None;
    let mut app_prefix: Option<String> = None;
    let mut extension_names: Vec<String> = Vec::new();
    let mut total_unpacked: u64 = 0;

    for i in 0..archive.len() {
        let entry = archive
            .by_index(i)
            .map_err(|e| format!("ZIP entry error: {e}"))?;
        let name = entry.name().to_string();
        if !is_safe_zip_rel_path(&name) {
            return Err(format!("Ruta ZIP insegura rechazada: {name}"));
        }
        total_unpacked = total_unpacked.saturating_add(entry.size());
        if total_unpacked > MAX_IPA_UNPACKED_BYTES {
            return Err("El IPA descomprimido excede el límite seguro (3 GB)".to_string());
        }
        let parts: Vec<&str> = name.split('/').collect();
        if parts.len() == 3
            && parts[0] == "Payload"
            && parts[1].ends_with(".app")
            && parts[2] == "Info.plist"
            && info_plist_name.is_none()
        {
            info_plist_name = Some(name.clone());
            app_prefix = Some(format!("Payload/{}/", parts[1]));
        }
        if parts.len() >= 4
            && parts[0] == "Payload"
            && parts[1].ends_with(".app")
            && parts[2] == "PlugIns"
            && parts[3].ends_with(".appex")
        {
            let ext = parts[3].to_string();
            if !extension_names.contains(&ext) {
                extension_names.push(ext);
            }
        }
    }

    let plist_entry_name =
        info_plist_name.ok_or_else(|| "No Payload/*.app/Info.plist found in IPA".to_string())?;
    let mut plist_entry = archive
        .by_name(&plist_entry_name)
        .map_err(|e| format!("Cannot open Info.plist: {e}"))?;
    if plist_entry.size() > 4 * 1024 * 1024 {
        return Err("Info.plist exceeds 4 MB limit".to_string());
    }
    let mut buf = Vec::with_capacity(plist_entry.size() as usize);
    plist_entry
        .read_to_end(&mut buf)
        .map_err(|e| format!("Cannot read Info.plist: {e}"))?;
    drop(plist_entry);

    let val: plist::Value =
        plist::from_bytes(&buf).map_err(|e| format!("Invalid Info.plist: {e}"))?;
    let dict = val
        .as_dictionary()
        .ok_or_else(|| "Info.plist root is not a dictionary".to_string())?;

    let get_str = |k: &str| {
        dict.get(k)
            .and_then(|v| v.as_string())
            .unwrap_or_default()
            .to_string()
    };

    let bundle_id = get_str("CFBundleIdentifier");
    if bundle_id.is_empty() {
        return Err("Info.plist is missing CFBundleIdentifier".to_string());
    }
    let app_name = {
        let display = get_str("CFBundleDisplayName");
        if !display.is_empty() {
            display
        } else {
            let name = get_str("CFBundleName");
            if !name.is_empty() {
                name
            } else {
                bundle_id.clone()
            }
        }
    };
    let executable = get_str("CFBundleExecutable");

    // Read-only FairPlay encryption check on main Mach-O executable header
    let mut is_encrypted_fairplay = false;
    if let Some(prefix) = &app_prefix
        && !executable.is_empty()
    {
        let exec_entry_name = format!("{prefix}{executable}");
        if let Ok(mut exec_entry) = archive.by_name(&exec_entry_name) {
            let mut header_buf = vec![0u8; (exec_entry.size() as usize).min(256 * 1024)];
            if exec_entry.read_exact(&mut header_buf).is_ok() {
                is_encrypted_fairplay = is_macho_fairplay_encrypted(&header_buf);
            }
        }
    }

    Ok(IpaMetadata {
        app_name,
        bundle_id,
        version: get_str("CFBundleVersion"),
        short_version: get_str("CFBundleShortVersionString"),
        min_os: get_str("MinimumOSVersion"),
        executable,
        size_bytes: meta.len(),
        estimated_unpacked_bytes: total_unpacked,
        has_extensions: !extension_names.is_empty(),
        extension_names,
        is_encrypted_fairplay,
        app_loader_payload_sha256: get_str("AppLoaderPayloadSHA256"),
    })
}

/// isideload 0.5.2 (`Application::update_bundle_id`) exige que todo bundle de `PlugIns/`
/// tenga un CFBundleIdentifier prefijado por el de la app principal, y si no aborta con
/// `Extension … is not part of the main app bundle identifier`. Los `.xctest` de los runners
/// XCTest (WebDriverAgentRunner-Runner: app `com.facebook.WebDriverAgentRunner.xctrunner`,
/// test bundle `com.facebook.WebDriverAgentRunner`) no lo cumplen nunca. XCTest localiza el
/// `.xctest` por ruta (`testBundleURL`), no por ID, así que reescribir su ID a
/// `{main}.{nombre}` es inocuo. Solo toca `.xctest`; los `.appex` ajenos siguen fallando
/// (cambiarles el ID sí rompe apps reales).
///
/// Devuelve `Some(ruta)` con un IPA nuevo en `out_dir` si hubo que reescribir algo,
/// `None` si el IPA ya era aceptable (se firma el original).
pub fn normalize_xctest_plugin_ids(ipa: &Path, out_dir: &Path) -> Result<Option<PathBuf>, String> {
    let file = fs::File::open(ipa).map_err(|e| format!("Cannot open IPA: {e}"))?;
    let mut archive = ZipArchive::new(file).map_err(|e| format!("Invalid IPA archive: {e}"))?;

    let read_plist = |archive: &mut ZipArchive<fs::File>, name: &str| -> Result<plist::Dictionary, String> {
        let mut entry = archive.by_name(name).map_err(|e| format!("ZIP entry {name}: {e}"))?;
        let mut buf = Vec::new();
        std::io::Read::read_to_end(&mut entry, &mut buf).map_err(|e| format!("read {name}: {e}"))?;
        plist::from_bytes::<plist::Dictionary>(&buf).map_err(|e| format!("plist {name}: {e}"))
    };

    let names: Vec<String> = archive.file_names().map(str::to_string).collect();
    let Some(main_plist) = names.iter().find(|n| {
        let p: Vec<&str> = n.split('/').collect();
        p.len() == 3 && p[0] == "Payload" && p[1].ends_with(".app") && p[2] == "Info.plist"
    }) else {
        return Ok(None);
    };
    let app = main_plist.split('/').nth(1).unwrap_or_default().to_string();
    let main_id = read_plist(&mut archive, main_plist)?
        .get("CFBundleIdentifier")
        .and_then(|v| v.as_string())
        .map(str::to_string)
        .ok_or_else(|| "El Info.plist principal no tiene CFBundleIdentifier".to_string())?;

    let mut rewrites: Vec<(String, Vec<u8>)> = Vec::new();
    for name in &names {
        let p: Vec<&str> = name.split('/').collect();
        if !(p.len() == 5
            && p[0] == "Payload"
            && p[1] == app
            && p[2] == "PlugIns"
            && p[3].ends_with(".xctest")
            && p[4] == "Info.plist")
        {
            continue;
        }
        let mut dict = read_plist(&mut archive, name)?;
        let Some(id) = dict.get("CFBundleIdentifier").and_then(|v| v.as_string()).map(str::to_string) else {
            continue;
        };
        if id.starts_with(&format!("{main_id}.")) {
            continue;
        }
        let stem: String = p[3]
            .trim_end_matches(".xctest")
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() || c == '-' { c } else { '-' })
            .collect();
        dict.insert("CFBundleIdentifier".into(), plist::Value::String(format!("{main_id}.{stem}")));
        let mut out = Vec::new();
        plist::to_writer_xml(&mut out, &dict).map_err(|e| format!("plist write {name}: {e}"))?;
        rewrites.push((name.clone(), out));
    }
    if rewrites.is_empty() {
        return Ok(None);
    }

    fs::create_dir_all(out_dir).map_err(|e| format!("Cannot create staging dir: {e}"))?;
    let out_path = out_dir.join("iLoaderNormalized.ipa");
    let out_file = fs::File::create(&out_path).map_err(|e| format!("Cannot create IPA: {e}"))?;
    let mut zip = ZipWriter::new(out_file);
    for i in 0..archive.len() {
        let entry = archive.by_index_raw(i).map_err(|e| format!("ZIP entry error: {e}"))?;
        if let Some((name, data)) = rewrites.iter().find(|(n, _)| n == entry.name()) {
            let opts = SimpleFileOptions::default()
                .compression_method(CompressionMethod::Deflated)
                .unix_permissions(0o644);
            drop(entry);
            zip.start_file(name, opts).map_err(|e| format!("zip start_file failed: {e}"))?;
            std::io::Write::write_all(&mut zip, data).map_err(|e| format!("zip write failed: {e}"))?;
        } else {
            zip.raw_copy_file(entry).map_err(|e| format!("zip raw copy failed: {e}"))?;
        }
    }
    zip.finish().map_err(|e| format!("zip finish failed: {e}"))?;
    Ok(Some(out_path))
}

/// Empaqueta un directorio `<App>.app` firmado en un archivo `.ipa` (`Payload/<App>.app/...`).
pub fn zip_app_bundle_to_ipa(app_dir: &Path, out_ipa_path: &Path) -> Result<(), String> {
    let app_folder_name = app_dir
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| "Invalid .app directory name".to_string())?;
    if !app_folder_name.ends_with(".app") {
        return Err(format!("Expected .app directory, got {app_folder_name}"));
    }
    if let Some(parent) = out_ipa_path.parent()
        && !parent.as_os_str().is_empty()
    {
        fs::create_dir_all(parent).map_err(|e| format!("Cannot create output dir: {e}"))?;
    }

    let file = fs::File::create(out_ipa_path).map_err(|e| format!("Cannot create IPA: {e}"))?;
    let mut zip = ZipWriter::new(file);

    fn add_dir_recursive(
        zip: &mut ZipWriter<fs::File>,
        root: &Path,
        current: &Path,
        prefix: &str,
    ) -> Result<(), String> {
        let entries = fs::read_dir(current).map_err(|e| format!("read_dir failed: {e}"))?;
        for entry_res in entries {
            let entry = entry_res.map_err(|e| format!("dir entry error: {e}"))?;
            let path = entry.path();
            let rel = path
                .strip_prefix(root)
                .map_err(|e| format!("strip_prefix failed: {e}"))?;
            let zip_path = format!("{}/{}", prefix, rel.to_string_lossy().replace('\\', "/"));
            let meta = fs::symlink_metadata(&path)
                .map_err(|e| format!("symlink_metadata failed: {e}"))?;

            if meta.is_dir() {
                let opts = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
                zip.add_directory(format!("{zip_path}/"), opts)
                    .map_err(|e| format!("zip add_directory failed: {e}"))?;
                add_dir_recursive(zip, root, &path, prefix)?;
            } else if meta.is_file() {
                #[cfg(unix)]
                let mode = {
                    use std::os::unix::fs::PermissionsExt;
                    meta.permissions().mode()
                };
                #[cfg(not(unix))]
                let mode = 0o644;

                let opts = SimpleFileOptions::default()
                    .compression_method(CompressionMethod::Deflated)
                    .compression_level(Some(1))
                    .unix_permissions(mode);
                zip.start_file(&zip_path, opts)
                    .map_err(|e| format!("zip start_file failed: {e}"))?;
                let mut f = fs::File::open(&path).map_err(|e| format!("open file failed: {e}"))?;
                std::io::copy(&mut f, zip).map_err(|e| format!("zip copy failed: {e}"))?;
            }
        }
        Ok(())
    }

    let prefix = format!("Payload/{app_folder_name}");
    zip.add_directory(
        "Payload/",
        SimpleFileOptions::default().compression_method(CompressionMethod::Stored),
    )
    .map_err(|e| format!("zip Payload/ failed: {e}"))?;
    zip.add_directory(
        format!("{prefix}/"),
        SimpleFileOptions::default().compression_method(CompressionMethod::Stored),
    )
    .map_err(|e| format!("zip app dir failed: {e}"))?;
    add_dir_recursive(&mut zip, app_dir, app_dir, &prefix)?;
    zip.finish().map_err(|e| format!("zip finish failed: {e}"))?;
    Ok(())
}

// ---------------- Pairing & Device Probe ----------------

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PairingSummary {
    udid: String,
    host_id: String,
    system_buid: String,
    wifi_mac: String,
    has_escrow_bag: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DeviceProbeInfo {
    name: String,
    udid: String,
    product_type: String,
    ios_version: String,
    host_ip: String,
}

fn load_pairing(path: &str) -> Result<(PairingFile, Vec<u8>), String> {
    let raw = fs::read(path).map_err(|e| format!("No se pudo leer el pairing file: {e}"))?;
    let pairing = PairingFile::from_bytes(&raw)
        .map_err(|e| format!("Pairing file inválido (.mobiledevicepairing): {e}"))?;
    Ok((pairing, raw))
}

fn make_tcp_provider(pairing: PairingFile, host_ip: &str) -> Result<TcpProvider, String> {
    let ip_str = if host_ip.trim().is_empty() {
        "10.7.0.1"
    } else {
        host_ip.trim()
    };
    let addr: IpAddr = ip_str
        .parse()
        .map_err(|e| format!("IP loopback inválida '{ip_str}': {e}"))?;
    Ok(TcpProvider {
        addr,
        scope_id: None,
        pairing_file: pairing,
        label: "iloader-ios".to_string(),
    })
}

async fn probe_device_async(pairing_path: &str, host_ip: &str) -> Result<DeviceProbeInfo, String> {
    let (pairing, _) = load_pairing(pairing_path)?;
    let provider = make_tcp_provider(pairing.clone(), host_ip)?;
    let ip_label = provider.addr.to_string();

    let mut lockdown = tokio::time::timeout(
        std::time::Duration::from_secs(8),
        LockdownClient::connect(&provider),
    )
    .await
    .map_err(|_| {
        format!(
            "Tiempo agotado conectando a {ip_label}:62078. Verifica que LocalDevVPN (o StosVPN) esté activo con Wi-Fi encendido."
        )
    })?
    .map_err(|e| {
        format!(
            "No se pudo conectar a lockdownd en {ip_label}: {e}. Verifica que LocalDevVPN (o StosVPN) esté activo."
        )
    })?;

    lockdown
        .start_session(&pairing)
        .await
        .map_err(|e| format!("El pairing file fue rechazado por el iPhone: {e}"))?;

    let read_val = |v: Result<plist::Value, idevice::IdeviceError>| -> String {
        v.ok()
            .and_then(|val| val.as_string().map(|s| s.to_string()))
            .unwrap_or_default()
    };

    let name = read_val(lockdown.get_value(Some("DeviceName"), None).await);
    let udid = read_val(lockdown.get_value(Some("UniqueDeviceID"), None).await);
    let product_type = read_val(lockdown.get_value(Some("ProductType"), None).await);
    let ios_version = read_val(lockdown.get_value(Some("ProductVersion"), None).await);

    Ok(DeviceProbeInfo {
        name,
        udid,
        product_type,
        ios_version,
        host_ip: ip_label,
    })
}

// ---------------- FFI exports ----------------

#[unsafe(no_mangle)]
pub extern "C" fn iloader_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_version() -> *mut c_char {
    #[derive(Serialize)]
    struct Ver {
        version: &'static str,
        engine: &'static str,
    }
    into_c_json(Ok(Ver {
        version: env!("CARGO_PKG_VERSION"),
        engine: "isideload-1.0.2 (login) + 0.5.2 (firma) + idevice-0.1.68",
    }))
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_init(storage_dir: *const c_char) -> *mut c_char {
    let res = (|| -> Result<String, String> {
        let dir = cstr_to_string(storage_dir, "storage_dir")?;
        let path = PathBuf::from(&dir);
        fs::create_dir_all(&path).map_err(|e| format!("No se pudo crear storage_dir: {e}"))?;
        let _ = migrate_fallback_storage(&std::env::temp_dir().join("iloader-ios-storage"), &path);
        let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
        guard.storage_dir = Some(path);
        let _ = runtime()?;
        Ok(dir)
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_inspect_ipa(ipa_path: *const c_char) -> *mut c_char {
    let res = (|| -> Result<IpaMetadata, String> {
        let p = cstr_to_string(ipa_path, "ipa_path")?;
        inspect_ipa_file(Path::new(&p))
    })();
    into_c_json(res)
}

/// Empaqueta una carpeta `.app` sin firmar como `.ipa`.
#[unsafe(no_mangle)]
pub extern "C" fn iloader_zip_app(app_dir: *const c_char, out_ipa: *const c_char) -> *mut c_char {
    let res = (|| -> Result<bool, String> {
        let app = cstr_to_string(app_dir, "app_dir")?;
        let out = cstr_to_string(out_ipa, "out_ipa")?;
        zip_app_bundle_to_ipa(Path::new(&app), Path::new(&out))?;
        Ok(true)
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_inspect_pairing(pairing_path: *const c_char) -> *mut c_char {
    let res = (|| -> Result<PairingSummary, String> {
        let p = cstr_to_string(pairing_path, "pairing_path")?;
        let (pf, _) = load_pairing(&p)?;
        Ok(PairingSummary {
            udid: pf.udid.unwrap_or_default(),
            host_id: pf.host_id,
            system_buid: pf.system_buid,
            wifi_mac: pf.wifi_mac_address,
            has_escrow_bag: pf.escrow_bag.is_some(),
        })
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_probe_device(
    pairing_path: *const c_char,
    host_ip: *const c_char,
) -> *mut c_char {
    let res = (|| -> Result<DeviceProbeInfo, String> {
        let p = cstr_to_string(pairing_path, "pairing_path")?;
        let ip = if host_ip.is_null() {
            "10.7.0.1".to_string()
        } else {
            cstr_to_string(host_ip, "host_ip")?
        };
        let rt = runtime()?;
        rt.block_on(probe_device_async(&p, &ip))
    })();
    into_c_json(res)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LoginInfo {
    email: String,
    team_id: String,
    team_name: String,
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_login(
    email: *const c_char,
    password: *const c_char,
    anisette_url: *const c_char,
    auto_revoke_max_certs: bool,
    tfa_cb: Option<TfaCallback>,
    tfa_ctx: *mut c_void,
) -> *mut c_char {
    let ctx = SendPtr(tfa_ctx);
    let res = (|| -> Result<LoginInfo, String> {
        let email_s = cstr_to_string(email, "email")?.trim().to_lowercase();
        let pass_s = cstr_to_string(password, "password")?;
        let raw_anisette = if anisette_url.is_null() {
            "https://mac-ani.jkcoxson.com".to_string()
        } else {
            let s = cstr_to_string(anisette_url, "anisette_url")?.trim().to_string();
            if s.is_empty() {
                "https://mac-ani.jkcoxson.com".to_string()
            } else {
                s
            }
        };
        let anisette_s = if raw_anisette.starts_with("http://") || raw_anisette.starts_with("https://") {
            raw_anisette
        } else {
            format!("https://{raw_anisette}")
        };

        let storage_for_anisette = Box::new(AnisetteStorage::new(get_storage_dir()?));
        let storage_for_sideloader = make_storage()?;
        let rt = runtime()?;

        let (sideloader, team_id, team_name) = rt.block_on(async move {
            let tfa_closure = move |params: TwoFactorCallbackParams| {
                let cb = tfa_cb;
                let cb_ctx = ctx;
                async move {
                    let cb_ctx = cb_ctx;
                    let Some(callback) = cb else {
                        return Ok(TwoFactorCallbackResponse::Abort);
                    };
                    let params_json = serde_json::to_string(&params).unwrap_or_else(|_| "{}".to_string());
                    let c_params = CString::new(params_json).unwrap_or_else(|_| CString::new("{}").unwrap());
                    let mut buf = vec![0u8; 64];
                    let ok = callback(
                        c_params.as_ptr(),
                        buf.as_mut_ptr() as *mut c_char,
                        buf.len(),
                        cb_ctx.0,
                    );
                    if !ok {
                        return Ok(TwoFactorCallbackResponse::Abort);
                    }
                    let c_out = unsafe { CStr::from_ptr(buf.as_ptr() as *const c_char) };
                    let code = c_out.to_string_lossy().trim().to_string();
                    if code.is_empty() {
                        Ok(TwoFactorCallbackResponse::Abort)
                    } else {
                        Ok(TwoFactorCallbackResponse::SubmitCode(code))
                    }
                }
                .boxed()
            };

            let provider = RemoteV3AnisetteProvider::default_provider()
                .map_err(|e| format!("Error inicializando Anisette: {e}"))?
                .set_storage(storage_for_anisette)
                .set_url(&anisette_s);

            let mut account = AppleAccount::builder(&email_s)
                .anisette_provider(provider)
                .login(&pass_s, Box::new(tfa_closure))
                .await
                .map_err(|e| format!("Error al iniciar sesión en Apple ID: {e}"))?;

            let dev_session = DeveloperSession::from_account(&mut account)
                .await
                .map_err(|e| format!("Error creando DeveloperSession: {e}"))?;

            let max_certs = if auto_revoke_max_certs {
                MaxCertsBehavior::Revoke
            } else {
                MaxCertsBehavior::Error
            };

            let machine_name = adopt_shared_identity(&get_storage_dir()?, &email_s)?
                .unwrap_or_else(signing_machine_name);
            let mut sideloader: AppSideloader = SideloaderBuilder::new(dev_session, email_s.clone())
                .machine_name(machine_name)
                .storage(storage_for_sideloader)
                .extensions_behavior(ExtensionsBehaviorSelection::Fixed(
                    ExtensionsBehavior::ReuseMain,
                ))
                .max_certs_behavior(max_certs)
                .build();

            let team = sideloader
                .get_team()
                .await
                .map_err(|e| format!("No se pudo obtener el equipo Developer: {e}"))?;

            let team_name = team.name.unwrap_or_else(|| team.team_id.clone());
            Ok::<_, String>((sideloader, team.team_id, team_name))
        })?;

        let email_out = sideloader.get_email().to_string();
        let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
        guard.sideloader = Some(sideloader);
        guard.team_id = Some(team_id.clone());
        guard.team_name = Some(team_name.clone());

        Ok(LoginInfo {
            email: email_out,
            team_id,
            team_name,
        })
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_logged_in_as() -> *mut c_char {
    let res = (|| -> Result<Option<LoginInfo>, String> {
        let guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
        Ok(guard.sideloader.as_ref().map(|s| LoginInfo {
            email: s.get_email().to_string(),
            team_id: guard.team_id.clone().unwrap_or_default(),
            team_name: guard.team_name.clone().unwrap_or_default(),
        }))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_logout() -> *mut c_char {
    let res = (|| -> Result<bool, String> {
        let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
        guard.sideloader = None;
        guard.team_id = None;
        guard.team_name = None;
        Ok(true)
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_reset_anisette() -> *mut c_char {
    let res = (|| -> Result<bool, String> {
        let dir = get_storage_dir()?;
        if dir.exists() {
            for entry in fs::read_dir(&dir).map_err(|e| format!("read_dir failed: {e}"))? {
                let entry = entry.map_err(|e| format!("dir entry failed: {e}"))?;
                let name = entry.file_name().to_string_lossy().to_lowercase();
                if name.contains("anisette") || name.contains("adi") {
                    let _ = fs::remove_file(entry.path());
                }
            }
        }
        Ok(true)
    })();
    into_c_json(res)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CertInfo {
    name: String,
    certificate_id: String,
    serial_number: String,
    machine_name: String,
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_list_certificates() -> *mut c_char {
    let res = (|| -> Result<Vec<CertInfo>, String> {
        let mut sl = {
            let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
            guard
                .sideloader
                .take()
                .ok_or_else(|| "Inicia sesión con tu Apple ID primero".to_string())?
        };
        let rt = runtime()?;
        let out = rt.block_on(async {
            let team = sl.get_team().await.map_err(|e| format!("get_team: {e}"))?;
            let certs = sl
                .get_dev_session()
                .list_all_development_certs(&team, None)
                .await
                .map_err(|e| format!("list_all_development_certs: {e}"))?;
            Ok::<_, String>(
                certs
                    .into_iter()
                    .map(|c| CertInfo {
                        name: c.name.unwrap_or_default(),
                        certificate_id: c.certificate_id.unwrap_or_default(),
                        serial_number: c.serial_number.unwrap_or_default(),
                        machine_name: c.machine_name.unwrap_or_default(),
                    })
                    .collect(),
            )
        });
        if let Ok(mut guard) = state().lock() {
            guard.sideloader = Some(sl);
        }
        out
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_revoke_certificate(serial_number: *const c_char) -> *mut c_char {
    let res = (|| -> Result<bool, String> {
        let serial = cstr_to_string(serial_number, "serial_number")?;
        let mut sl = {
            let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
            guard
                .sideloader
                .take()
                .ok_or_else(|| "Inicia sesión con tu Apple ID primero".to_string())?
        };
        let rt = runtime()?;
        let out = rt.block_on(async {
            let team = sl.get_team().await.map_err(|e| format!("get_team: {e}"))?;
            sl.get_dev_session()
                .revoke_development_cert(&team, &serial, None)
                .await
                .map_err(|e| format!("revoke_development_cert: {e}"))?;
            Ok::<_, String>(true)
        });
        if let Ok(mut guard) = state().lock() {
            guard.sideloader = Some(sl);
        }
        out
    })();
    into_c_json(res)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct AppIdItem {
    app_id_id: String,
    name: String,
    identifier: String,
    expiration_date: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct AppIdsPayload {
    available_quantity: i64,
    max_quantity: i64,
    app_ids: Vec<AppIdItem>,
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_list_app_ids() -> *mut c_char {
    let res = (|| -> Result<AppIdsPayload, String> {
        let mut sl = {
            let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
            guard
                .sideloader
                .take()
                .ok_or_else(|| "Inicia sesión con tu Apple ID primero".to_string())?
        };
        let rt = runtime()?;
        let out = rt.block_on(async {
            let team = sl.get_team().await.map_err(|e| format!("get_team: {e}"))?;
            let resp = sl
                .get_dev_session()
                .list_app_ids(&team, None)
                .await
                .map_err(|e| format!("list_app_ids: {e}"))?;
            Ok::<_, String>(AppIdsPayload {
                available_quantity: resp.available_quantity.unwrap_or(0) as i64,
                max_quantity: resp.max_quantity.unwrap_or(0) as i64,
                app_ids: resp
                    .app_ids
                    .into_iter()
                    .map(|a| AppIdItem {
                        app_id_id: a.app_id_id,
                        name: a.name,
                        identifier: a.identifier,
                        expiration_date: a
                            .expiration_date
                            .map(|d| format!("{d:?}"))
                            .unwrap_or_default(),
                    })
                    .collect(),
            })
        });
        if let Ok(mut guard) = state().lock() {
            guard.sideloader = Some(sl);
        }
        out
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_delete_app_id(app_id_id: *const c_char) -> *mut c_char {
    let res = (|| -> Result<bool, String> {
        let id = cstr_to_string(app_id_id, "app_id_id")?;
        let mut sl = {
            let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
            guard
                .sideloader
                .take()
                .ok_or_else(|| "Inicia sesión con tu Apple ID primero".to_string())?
        };
        let rt = runtime()?;
        let out = rt.block_on(async {
            let team = sl.get_team().await.map_err(|e| format!("get_team: {e}"))?;
            sl.get_dev_session()
                .delete_app_id(&team, &id, None)
                .await
                .map_err(|e| format!("delete_app_id: {e}"))?;
            Ok::<_, String>(true)
        });
        if let Ok(mut guard) = state().lock() {
            guard.sideloader = Some(sl);
        }
        out
    })();
    into_c_json(res)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SignResult {
    signed_ipa_path: String,
    app_name: String,
    bundle_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    expires_at: Option<String>,
}

fn parse_mobileprovision_expiration(raw: &[u8]) -> Option<String> {
    let start = raw
        .windows(6)
        .position(|w| w == b"<plist")
        .or_else(|| raw.windows(5).position(|w| w == b"<?xml"))?;
    let end_rel = raw[start..]
        .windows(8)
        .position(|w| w == b"</plist>")?;
    let xml_slice = &raw[start..start + end_rel + 8];
    let val: plist::Value = plist::from_bytes(xml_slice).ok()?;
    let dict = val.as_dictionary()?;
    let date = dict.get("ExpirationDate")?.as_date()?;
    Some(date.to_xml_format())
}

fn extract_app_dir_expiration(app_dir: &Path) -> Option<String> {
    let mp = app_dir.join("embedded.mobileprovision");
    let raw = fs::read(mp).ok()?;
    parse_mobileprovision_expiration(&raw)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_sign_ipa(
    ipa_path: *const c_char,
    out_ipa_path: *const c_char,
    increased_memory_limit: bool,
    progress_cb: Option<ProgressCallback>,
    progress_ctx: *mut c_void,
) -> *mut c_char {
    let ctx = SendPtr(progress_ctx);
    let res = (|| -> Result<SignResult, String> {
        let src = cstr_to_string(ipa_path, "ipa_path")?;
        let dst = cstr_to_string(out_ipa_path, "out_ipa_path")?;
        let meta = inspect_ipa_file(Path::new(&src))?;

        let mut sl = {
            let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
            guard
                .sideloader
                .take()
                .ok_or_else(|| "Inicia sesión con tu Apple ID primero".to_string())?
        };

        let rt = runtime()?;
        emit_progress(progress_cb, ctx, 0.05, "Preparando firma del IPA…");

        let signed_res = rt.block_on(async {
            let cb_fn = move |p: f32| {
                emit_progress(progress_cb, ctx, (p * 0.80).clamp(0.05, 0.85), "Firmando binarios y perfil…");
                std::future::ready(())
            };
            let normalized = normalize_xctest_plugin_ids(Path::new(&src), &get_storage_dir()?.join("staging"))?;
            let sign_src = normalized.clone().unwrap_or_else(|| PathBuf::from(&src));
            let signed = sl
                .sign_app(sign_src, None, increased_memory_limit, Some(cb_fn), None, None)
                .await;
            if let Some(p) = &normalized {
                let _ = fs::remove_file(p);
            }
            let (signed_app_dir, _special) =
                signed.map_err(|e| record_sign_error(format!("Error al firmar IPA: {e}"), &format!("{e:?}")))?;

            let expires_at = extract_app_dir_expiration(&signed_app_dir);
            emit_progress(progress_cb, ctx, 0.90, "Empaquetando IPA firmado…");
            zip_app_bundle_to_ipa(&signed_app_dir, Path::new(&dst))?;
            let _ = fs::remove_dir_all(&signed_app_dir);
            emit_progress(progress_cb, ctx, 1.0, "IPA firmado listo");
            Ok::<_, String>(expires_at)
        });

        if let Ok(mut guard) = state().lock() {
            guard.sideloader = Some(sl);
        }
        let expires_at = signed_res?;

        let final_meta = inspect_ipa_file(Path::new(&dst)).unwrap_or(meta);
        Ok(SignResult {
            signed_ipa_path: dst,
            app_name: final_meta.app_name,
            bundle_id: final_meta.bundle_id,
            expires_at,
        })
    })();
    into_c_json(res)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct InstallResult {
    installed: bool,
    app_name: String,
    bundle_id: String,
    device_name: String,
    device_udid: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    expires_at: Option<String>,
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_install_ipa(
    ipa_path: *const c_char,
    pairing_path: *const c_char,
    host_ip: *const c_char,
    increased_memory_limit: bool,
    progress_cb: Option<ProgressCallback>,
    progress_ctx: *mut c_void,
) -> *mut c_char {
    let ctx = SendPtr(progress_ctx);
    let res = (|| -> Result<InstallResult, String> {
        let src = cstr_to_string(ipa_path, "ipa_path")?;
        let pair_p = cstr_to_string(pairing_path, "pairing_path")?;
        let ip = if host_ip.is_null() {
            "10.7.0.1".to_string()
        } else {
            cstr_to_string(host_ip, "host_ip")?
        };
        let meta = inspect_ipa_file(Path::new(&src))?;
        let (pairing, pairing_bytes) = load_pairing(&pair_p)?;
        let provider = make_tcp_provider(pairing, &ip)?;

        let mut sl = {
            let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
            guard
                .sideloader
                .take()
                .ok_or_else(|| "Inicia sesión con tu Apple ID primero".to_string())?
        };

        let rt = runtime()?;
        emit_progress(progress_cb, ctx, 0.05, "Conectando al iPhone vía túnel loopback…");

        let install_res = rt.block_on(async {
            let dev = probe_device_async(&pair_p, &ip).await?;
            emit_progress(progress_cb, ctx, 0.10, "Firmando app con Apple ID…");
            let cb_fn = move |p: f32| {
                emit_progress(
                    progress_cb,
                    ctx,
                    (0.10 + p * 0.30).clamp(0.10, 0.40),
                    "Firmando Mach-O y perfil…",
                );
                std::future::ready(())
            };
            let normalized = normalize_xctest_plugin_ids(Path::new(&src), &get_storage_dir()?.join("staging"))?;
            let sign_src = normalized.clone().unwrap_or_else(|| PathBuf::from(&src));
            let signed = sl
                .sign_app(
                    sign_src,
                    None,
                    increased_memory_limit,
                    Some(cb_fn),
                    Some(&pairing_bytes),
                    Some(dev.udid.as_str()),
                )
                .await;
            if let Some(p) = &normalized {
                let _ = fs::remove_file(p);
            }
            let (signed_app_dir, _special) =
                signed.map_err(|e| record_sign_error(format!("Error al firmar app: {e}"), &format!("{e:?}")))?;

            // A different team produces a different bundle ID. Never install a
            // second AppLoader or lose LiveProcess during an in-place update.
            if meta.bundle_id == "dev.isyco.iloaderios" {
                let host = std::env::current_exe().map_err(|e| e.to_string())?;
                let running = host.parent().ok_or("No se encontró el paquete actual")?;
                let read_info = |dir: &Path| plist::Value::from_file(dir.join("Info.plist"))
                    .map_err(|e| format!("No se pudo validar AppLoader: {e}"));
                let old = read_info(running)?;
                let new = read_info(&signed_app_dir)?;
                let field = |p: &plist::Value, k: &str| p.as_dictionary()
                    .and_then(|d| d.get(k)).and_then(|v| v.as_string()).unwrap_or_default().to_owned();
                let id = field(&old, "CFBundleIdentifier");
                if id.is_empty() || field(&new, "CFBundleIdentifier") != id
                    || field(&new, "AppLoaderPayloadSHA256") != meta.app_loader_payload_sha256
                    || !signed_app_dir.join("PlugIns/LiveProcess.appex/LiveProcess").is_file()
                {
                    return Err("La firma no conserva la identidad de AppLoader o LiveProcess. Revisa la cuenta y el IPA unificado.".into());
                }
            }
            let expires_at = extract_app_dir_expiration(&signed_app_dir);
            emit_progress(progress_cb, ctx, 0.42, "Empaquetando IPA firmado…");
            let staging_dir = get_storage_dir()?.join("staging");
            fs::create_dir_all(&staging_dir)
                .map_err(|e| format!("No se pudo crear staging dir: {e}"))?;
            let staged_ipa = staging_dir.join("iLoaderStaging.ipa");
            let _ = fs::remove_file(&staged_ipa);
            zip_app_bundle_to_ipa(&signed_app_dir, &staged_ipa)?;
            let _ = fs::remove_dir_all(&signed_app_dir);

            let total_bytes = fs::metadata(&staged_ipa)
                .map(|m| m.len().max(1))
                .unwrap_or(1);

            emit_progress(progress_cb, ctx, 0.46, "Iniciando heartbeat con el iPhone…");
            let hb_client = HeartbeatClient::connect(&provider)
                .await
                .map_err(|e| format!("Error iniciando heartbeat (com.apple.mobile.heartbeat): {e}"))?;
            let hb_task = tokio::spawn(async move {
                let mut hb = hb_client;
                let mut interval = 15u64;
                while let Ok(next) = hb.get_marco(interval + 10).await {
                    interval = next.max(5);
                    if hb.send_polo().await.is_err() {
                        break;
                    }
                }
            });

            let transfer_and_install: Result<(), String> = async {
                emit_progress(progress_cb, ctx, 0.48, "Subiendo IPA al iPhone (64 KB chunks)…");
                let mut afc = AfcClient::connect(&provider)
                    .await
                    .map_err(|e| format!("Error conectando AFC: {e}"))?;
                let _ = afc.mk_dir("PublicStaging").await;
                let remote_ipa = "PublicStaging/iLoaderStaging.ipa";
                let _ = afc.remove(remote_ipa).await;
                let mut remote_file = afc
                    .open(remote_ipa, AfcFopenMode::WrOnly)
                    .await
                    .map_err(|e| format!("Error abriendo staging AFC: {e}"))?;

                let mut local_file = fs::File::open(&staged_ipa)
                    .map_err(|e| format!("No se pudo abrir IPA temporal: {e}"))?;
                // 64 KB chunks to stay well inside iOS LocalDevVPN/StosVPN NEPacketTunnelProvider 50 MB RAM limit
                let mut buf = vec![0u8; 64 * 1024];
                let mut sent: u64 = 0;
                let mut last_pct: u32 = 0;
                loop {
                    let n = local_file
                        .read(&mut buf)
                        .map_err(|e| format!("Error leyendo IPA temporal: {e}"))?;
                    if n == 0 {
                        break;
                    }
                    remote_file
                        .write_entire(&buf[..n])
                        .await
                        .map_err(|e| format!("Error transfiriendo por AFC: {e}"))?;
                    sent += n as u64;
                    let pct = ((sent * 100) / total_bytes) as u32;
                    if pct != last_pct {
                        last_pct = pct;
                        let prog = 0.48 + (sent as f32 / total_bytes as f32) * 0.27;
                        emit_progress(
                            progress_cb,
                            ctx,
                            prog.clamp(0.48, 0.75),
                            "Transfiriendo IPA por túnel local…",
                        );
                    }
                    tokio::task::yield_now().await;
                }
                drop(remote_file);
                let _ = fs::remove_file(&staged_ipa);

                emit_progress(progress_cb, ctx, 0.76, "Instalando app en iOS…");
                let mut instproxy = InstallationProxyClient::connect(&provider)
                    .await
                    .map_err(|e| format!("Error conectando installation_proxy: {e}"))?;
                let mut opts = plist::Dictionary::new();
                opts.insert("PackageType".to_string(), plist::Value::String("Developer".to_string()));
                let install_call = instproxy
                    .install_with_callback(
                        remote_ipa,
                        Some(plist::Value::Dictionary(opts)),
                        move |(percentage, _)| {
                            let prog = 0.76 + (percentage as f32 / 100.0) * 0.23;
                            emit_progress(
                                progress_cb,
                                ctx,
                                prog.clamp(0.76, 0.99),
                                "Instalando y verificando en iOS…",
                            );
                            std::future::ready(())
                        },
                        (),
                    )
                    .await
                    .map_err(|e| format!("Error en installation_proxy: {e}"));

                let _ = afc.remove(remote_ipa).await;
                install_call?;
                Ok(())
            }
            .await;

            hb_task.abort();
            let _ = fs::remove_file(&staged_ipa);
            transfer_and_install?;
            emit_progress(progress_cb, ctx, 1.0, "Instalación completada");
            Ok::<_, String>((dev, expires_at))
        });

        if let Ok(mut guard) = state().lock() {
            guard.sideloader = Some(sl);
        }
        let (dev, expires_at) = install_res?;

        Ok(InstallResult {
            installed: true,
            app_name: meta.app_name,
            bundle_id: meta.bundle_id,
            device_name: dev.name,
            device_udid: dev.udid,
            expires_at,
        })
    })();
    into_c_json(res)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct FastRefreshResult {
    refreshed: bool,
    bundle_id: String,
    matched_app_id: String,
    matched_app_ids: Vec<String>,
    profiles_installed: usize,
    device_name: String,
    device_udid: String,
    profile_bytes: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    expires_at: Option<String>,
}

/// Selecciona el App ID principal y todas sus extensiones (`.appex`) registradas en Apple
/// para replicar el flujo de SideStore (`FetchProvisioningProfilesOperation` + `RefreshAppOperation`).
fn select_app_ids_for_fast_refresh(
    all_identifiers: &[String],
    bundle_id: &str,
    team_id: &str,
) -> Vec<String> {
    let bid = bundle_id.trim();
    if bid.is_empty() {
        return Vec::new();
    }
    let suffix_match = format!("{bid}.{team_id}");
    let xtool_match = format!("XTL-{team_id}.{bid}");
    let dot_suffix = format!(".{bid}");

    let main_id = all_identifiers
        .iter()
        .find(|id| id.as_str() == bid)
        .or_else(|| all_identifiers.iter().find(|id| id.as_str() == suffix_match))
        .or_else(|| all_identifiers.iter().find(|id| id.as_str() == xtool_match))
        .or_else(|| all_identifiers.iter().find(|id| id.ends_with(&dot_suffix)))
        .cloned();

    let Some(main_id) = main_id else {
        return Vec::new();
    };

    let main_prefix = format!("{main_id}.");
    let mut selected = vec![main_id.clone()];
    for id in all_identifiers {
        if id == &main_id {
            continue;
        }
        // Extensiones registradas por isideload (`{bid}.{team}.{ext}`) o xtool (`XTL-{team}.{bid}.{ext}`)
        if id.starts_with(&main_prefix) {
            if !selected.contains(id) {
                selected.push(id.clone());
            }
        }
    }
    selected
}

/// Renovación rápida estilo SideStore: verifica certificados activos, descarga únicamente
/// los nuevos perfiles `.mobileprovision` (app principal + extensiones `.appex`, ~10 KB c/u)
/// y los inyecta secuencialmente vía `com.apple.misagent` (~2 segundos) sin re-firmar ni
/// re-subir el `.ipa` completo.
#[unsafe(no_mangle)]
pub extern "C" fn iloader_fast_refresh_profile(
    bundle_id: *const c_char,
    pairing_path: *const c_char,
    host_ip: *const c_char,
) -> *mut c_char {
    let res = (|| -> Result<FastRefreshResult, String> {
        let bid = cstr_to_string(bundle_id, "bundle_id")?.trim().to_string();
        if bid.is_empty() {
            return Err("bundle_id vacío".to_string());
        }
        let pair_p = cstr_to_string(pairing_path, "pairing_path")?;
        let ip = if host_ip.is_null() {
            "10.7.0.1".to_string()
        } else {
            cstr_to_string(host_ip, "host_ip")?
        };
        let (pairing, _raw) = load_pairing(&pair_p)?;
        let provider = make_tcp_provider(pairing, &ip)?;

        let mut sl = {
            let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
            guard
                .sideloader
                .take()
                .ok_or_else(|| "Inicia sesión con tu Apple ID primero".to_string())?
        };

        let rt = runtime()?;
        let out = rt.block_on(async {
            let dev = probe_device_async(&pair_p, &ip).await?;
            let team = sl.get_team().await.map_err(|e| format!("get_team: {e}"))?;

            // Paso estilo SideStore (VerifyCertificateOperation): comprobar que exista al menos
            // un certificado de desarrollo activo en la cuenta antes de refrescar solo el perfil.
            let certs = sl
                .get_dev_session()
                .list_all_development_certs(&team, None)
                .await
                .map_err(|e| format!("list_all_development_certs: {e}"))?;
            if certs.is_empty() {
                return Err(
                    "CERT_MISSING: No hay certificados de desarrollo activos en tu Apple ID; se requiere re-firma completa del IPA."
                        .to_string(),
                );
            }

            let listed = sl
                .get_dev_session()
                .list_app_ids(&team, None)
                .await
                .map_err(|e| format!("list_app_ids: {e}"))?;

            let all_identifiers: Vec<String> = listed
                .app_ids
                .iter()
                .map(|a| a.identifier.clone())
                .collect();
            let target_identifiers = select_app_ids_for_fast_refresh(&all_identifiers, &bid, &team.team_id);
            if target_identifiers.is_empty() {
                return Err(format!(
                    "APP_ID_NOT_FOUND: No se encontró un App ID registrado para {bid}"
                ));
            }

            // Descargar perfil fresco para la app principal y todas sus extensiones registradas
            let mut profiles_to_install: Vec<(String, Vec<u8>)> = Vec::with_capacity(target_identifiers.len());
            let mut main_expires_at: Option<String> = None;
            let mut total_profile_bytes: usize = 0;

            for (idx, target_ident) in target_identifiers.iter().enumerate() {
                let Some(app_id) = listed.app_ids.iter().find(|a| &a.identifier == target_ident) else {
                    continue;
                };
                let profile = sl
                    .get_dev_session()
                    .download_team_provisioning_profile(&team, app_id, None)
                    .await
                    .map_err(|e| {
                        format!("No se pudo descargar el nuevo perfil para {target_ident}: {e}")
                    })?;
                let profile_bytes: Vec<u8> = profile.encoded_profile.into();
                if idx == 0 {
                    main_expires_at = parse_mobileprovision_expiration(&profile_bytes);
                }
                total_profile_bytes += profile_bytes.len();
                profiles_to_install.push((target_ident.clone(), profile_bytes));
            }

            if profiles_to_install.is_empty() {
                return Err(format!(
                    "APP_ID_NOT_FOUND: No se pudieron resolver perfiles para {bid}"
                ));
            }

            let hb_client = HeartbeatClient::connect(&provider)
                .await
                .map_err(|e| format!("Error iniciando heartbeat: {e}"))?;
            let hb_task = tokio::spawn(async move {
                let mut hb = hb_client;
                let mut interval = 15u64;
                while let Ok(next) = hb.get_marco(interval + 10).await {
                    interval = next.max(5);
                    if hb.send_polo().await.is_err() {
                        break;
                    }
                }
            });

            // Instalar todos los perfiles secuencialmente en la misma sesión misagent
            // (igual que SideStore RefreshAppOperation para evitar BrokenPipe concurrente)
            let mis_res: Result<(), String> = async {
                let mut mis = MisagentClient::connect(&provider)
                    .await
                    .map_err(|e| format!("Error conectando misagent: {e}"))?;
                for (ident, bytes) in &profiles_to_install {
                    mis.install(bytes.clone())
                        .await
                        .map_err(|e| format!("Error instalando perfil ({ident}) en misagent: {e}"))?;
                }
                Ok(())
            }
            .await;

            hb_task.abort();
            mis_res?;

            let installed_ids: Vec<String> = profiles_to_install
                .iter()
                .map(|(ident, _)| ident.clone())
                .collect();
            let primary_id = installed_ids.first().cloned().unwrap_or_default();

            Ok::<_, String>(FastRefreshResult {
                refreshed: true,
                bundle_id: bid,
                matched_app_id: primary_id,
                profiles_installed: installed_ids.len(),
                matched_app_ids: installed_ids,
                device_name: dev.name,
                device_udid: dev.udid,
                profile_bytes: total_profile_bytes,
                expires_at: main_expires_at,
            })
        });

        if let Ok(mut guard) = state().lock() {
            guard.sideloader = Some(sl);
        }
        out
    })();
    into_c_json(res)
}

// ---------------- LiveContainer Guest Extraction & Rust Guest Signing Adapter ----------------

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ExtractedGuestResult {
    app_name: String,
    bundle_id: String,
    version: String,
    short_version: String,
    executable: String,
    executable_path: String,
    dest_app_dir: String,
    unpacked_bytes: u64,
    has_extensions: bool,
    extension_names: Vec<String>,
    is_encrypted_fairplay: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct GuestSignResult {
    signed: bool,
    team_id: String,
    cert_serial: String,
    signed_files_count: usize,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ActiveCertificateStatus {
    has_active_cert: bool,
    team_id: String,
    cert_serial: String,
    machine_name: String,
    active_certs_count: usize,
}

fn extract_guest_ipa_safe(ipa_path: &Path, dest_app_dir: &Path) -> Result<ExtractedGuestResult, String> {
    let meta = inspect_ipa_file(ipa_path)?;
    if meta.is_encrypted_fairplay {
        return Err(
            "IPA cifrado con FairPlay DRM (App Store). AppLoader no elude FairPlay ni DRM."
                .to_string(),
        );
    }

    let file = fs::File::open(ipa_path).map_err(|e| format!("Cannot open IPA: {e}"))?;
    let mut archive = ZipArchive::new(file).map_err(|e| format!("Invalid IPA archive: {e}"))?;

    // Locate the Payload/<Name>.app/ prefix
    let mut app_prefix: Option<String> = None;
    for i in 0..archive.len() {
        let entry = archive.by_index(i).map_err(|e| format!("ZIP entry error: {e}"))?;
        let name = entry.name();
        let parts: Vec<&str> = name.split('/').collect();
        if parts.len() == 3
            && parts[0] == "Payload"
            && parts[1].ends_with(".app")
            && parts[2] == "Info.plist"
        {
            app_prefix = Some(format!("Payload/{}/", parts[1]));
            break;
        }
    }
    let app_prefix = app_prefix.ok_or_else(|| "No Payload/*.app found in IPA".to_string())?;

    // Atomic extraction via sibling `.staging` directory so interrupted imports never corrupt an existing guest
    let parent = dest_app_dir
        .parent()
        .ok_or_else(|| "Invalid dest_app_dir parent".to_string())?;
    fs::create_dir_all(parent).map_err(|e| format!("Cannot create parent dir: {e}"))?;
    let staging_name = format!(
        ".{}.staging_{}",
        dest_app_dir
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("guest"),
        std::process::id()
    );
    let staging_dir = parent.join(staging_name);
    let _ = fs::remove_dir_all(&staging_dir);
    fs::create_dir_all(&staging_dir).map_err(|e| format!("Cannot create staging dir: {e}"))?;

    let mut extracted_bytes: u64 = 0;
    let extract_res: Result<(), String> = (|| {
        for i in 0..archive.len() {
            let mut entry = archive.by_index(i).map_err(|e| format!("ZIP error: {e}"))?;
            let raw_name = entry.name().to_string();
            if !is_safe_zip_rel_path(&raw_name) {
                return Err(format!("Ruta ZIP insegura rechazada: {raw_name}"));
            }
            let Some(rel_in_app) = raw_name.strip_prefix(&app_prefix) else {
                continue;
            };
            if rel_in_app.is_empty() {
                continue;
            }
            if !is_safe_zip_rel_path(rel_in_app) {
                return Err(format!("Ruta interna insegura rechazada: {rel_in_app}"));
            }
            // Strip embedded App Store / old _CodeSignature so fresh JIT-less signatures are clean
            if rel_in_app == "_CodeSignature" || rel_in_app.starts_with("_CodeSignature/") {
                continue;
            }

            let out_path = staging_dir.join(rel_in_app);
            if entry.is_dir() {
                fs::create_dir_all(&out_path)
                    .map_err(|e| format!("Cannot create dir {}: {e}", out_path.display()))?;
                continue;
            }

            extracted_bytes = extracted_bytes.saturating_add(entry.size());
            if extracted_bytes > MAX_IPA_UNPACKED_BYTES {
                return Err("El contenido extraído excede el límite seguro (3 GB)".to_string());
            }

            if let Some(p) = out_path.parent() {
                fs::create_dir_all(p)
                    .map_err(|e| format!("Cannot create parent {}: {e}", p.display()))?;
            }
            let mut out_file = fs::File::create(&out_path)
                .map_err(|e| format!("Cannot create {}: {e}", out_path.display()))?;
            std::io::copy(&mut entry, &mut out_file)
                .map_err(|e| format!("Cannot extract {rel_in_app}: {e}"))?;

            #[cfg(unix)]
            if let Some(mode) = entry.unix_mode() {
                use std::os::unix::fs::PermissionsExt;
                // Preserve user rw(+x), avoid setuid/setgid bits
                let safe_mode = (mode & 0o755) | 0o600;
                let _ = fs::set_permissions(&out_path, fs::Permissions::from_mode(safe_mode));
            }
        }
        Ok(())
    })();

    if let Err(e) = extract_res {
        let _ = fs::remove_dir_all(&staging_dir);
        return Err(e);
    }

    // Swap staging -> dest_app_dir atomically (preserving backup during swap if dest existed)
    let backup_dir = if dest_app_dir.exists() {
        let bk = parent.join(format!(
            ".{}.prev_{}",
            dest_app_dir
                .file_name()
                .and_then(|s| s.to_str())
                .unwrap_or("guest"),
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&bk);
        fs::rename(dest_app_dir, &bk).map_err(|e| format!("Cannot backup previous bundle: {e}"))?;
        Some(bk)
    } else {
        None
    };

    if let Err(e) = fs::rename(&staging_dir, dest_app_dir) {
        if let Some(bk) = backup_dir {
            let _ = fs::rename(bk, dest_app_dir);
        }
        let _ = fs::remove_dir_all(&staging_dir);
        return Err(format!("Cannot commit extracted guest bundle: {e}"));
    }
    if let Some(bk) = backup_dir {
        let _ = fs::remove_dir_all(&bk);
    }

    let exec_path = dest_app_dir.join(&meta.executable);
    if !exec_path.is_file() {
        return Err(format!(
            "No se encontró el ejecutable principal '{}' dentro del paquete extraído",
            meta.executable
        ));
    }

    Ok(ExtractedGuestResult {
        app_name: meta.app_name,
        bundle_id: meta.bundle_id,
        version: meta.version,
        short_version: meta.short_version,
        executable: meta.executable,
        executable_path: exec_path.to_string_lossy().to_string(),
        dest_app_dir: dest_app_dir.to_string_lossy().to_string(),
        unpacked_bytes: extracted_bytes,
        has_extensions: meta.has_extensions,
        extension_names: meta.extension_names,
        is_encrypted_fairplay: false,
    })
}

fn collect_macho_binaries_recursive(dir: &Path, out: &mut Vec<PathBuf>) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let Ok(ft) = entry.file_type() else {
            continue;
        };
        if ft.is_symlink() {
            continue;
        }
        if ft.is_dir() {
            if path.file_name().and_then(|s| s.to_str()) == Some("_CodeSignature") {
                continue;
            }
            collect_macho_binaries_recursive(&path, out);
        } else if ft.is_file() && is_macho_magic_file(&path) {
            out.push(path);
        }
    }
}

fn build_rust_cms_signer(cert_identity: &CertificateIdentity) -> Result<RustCryptoCmsSigner, String> {
    let wwdr = X509Certificate::from_der(APPLE_WWDR_G3_CERTIFICATE_DER)
        .map_err(|e| format!("Error parsing Apple WWDR G3 cert: {e}"))?;
    let root = X509Certificate::from_der(APPLE_ROOT)
        .map_err(|e| format!("Error parsing Apple Root cert: {e}"))?;
    Ok(RustCryptoCmsSigner::new(
        cert_identity.private_key.clone(),
        cert_identity.certificate.clone(),
        vec![wwdr, root],
    ))
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_extract_guest_ipa(
    ipa_path: *const c_char,
    dest_app_dir: *const c_char,
) -> *mut c_char {
    let res = (|| -> Result<ExtractedGuestResult, String> {
        let ipa = cstr_to_string(ipa_path, "ipa_path")?;
        let dest = cstr_to_string(dest_app_dir, "dest_app_dir")?;
        extract_guest_ipa_safe(Path::new(&ipa), Path::new(&dest))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_sign_guest_bundle(
    guest_app_dir: *const c_char,
    host_bundle_id: *const c_char,
) -> *mut c_char {
    let res = (|| -> Result<GuestSignResult, String> {
        let app_dir_str = cstr_to_string(guest_app_dir, "guest_app_dir")?;
        let host_bid = cstr_to_string(host_bundle_id, "host_bundle_id")?;
        let app_dir = PathBuf::from(&app_dir_str);
        if !app_dir.is_dir() {
            return Err("Directorio de aplicación invitada inexistente".to_string());
        }

        let mut sl = {
            let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
            guard
                .sideloader
                .take()
                .ok_or_else(|| "Inicia sesión con tu Apple ID primero para firmar en modo JIT-less".to_string())?
        };
        let storage = make_storage()?;
        let rt = runtime()?;

        let sign_res = rt.block_on(async {
            let team = sl.get_team().await.map_err(|e| format!("get_team: {e}"))?;
            let email = sl.get_email().to_string();
            let cert_identity = CertificateIdentity::retrieve(
                &signing_machine_name(),
                &email,
                sl.get_dev_session(),
                &team,
                storage.as_ref(),
                &MaxCertsBehavior::<MaxCertsCallbackBox>::Error,
            )
            .await
            .map_err(|e| format!("No se pudo recuperar el certificado de firma activo: {e}"))?;

            let signer = build_rust_cms_signer(&cert_identity)?;
            let empty_entitlements = plist::Dictionary::new();
            let mut binaries = Vec::new();
            collect_macho_binaries_recursive(&app_dir, &mut binaries);
            if binaries.is_empty() {
                return Err("No se encontraron binarios Mach-O dentro de la aplicación invitada".to_string());
            }

            for bin in &binaries {
                // AMFI validates standalone JIT-less Mach-O/dylib signatures against installed
                // provisioning profiles by matching TeamID.CodeDirectoryIdentifier against the
                // profile's application-identifier. Non-wildcard free developer profiles only
                // match the exact host bundle identifier (same as LiveContainer's ZSigner).
                let cfg = MachOSigningConfig::new(
                    &host_bid,
                    &team.team_id,
                    &empty_entitlements,
                    Some(&signer),
                );
                sign_macho_file(bin, &cfg)
                    .map_err(|e| format!("Error firmando {}: {e}", bin.display()))?;
            }

            Ok::<_, String>(GuestSignResult {
                signed: true,
                team_id: team.team_id,
                cert_serial: cert_identity.get_serial_number(),
                signed_files_count: binaries.len(),
            })
        });

        if let Ok(mut guard) = state().lock() {
            guard.sideloader = Some(sl);
        }
        sign_res
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_sign_macho_jitless(
    macho_path: *const c_char,
    identifier: *const c_char,
) -> *mut c_char {
    let res = (|| -> Result<GuestSignResult, String> {
        let path_str = cstr_to_string(macho_path, "macho_path")?;
        let ident = cstr_to_string(identifier, "identifier")?;
        let path = PathBuf::from(&path_str);
        if !path.is_file() {
            return Err("Archivo Mach-O inexistente para firma JIT-less".to_string());
        }

        let mut sl = {
            let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
            guard
                .sideloader
                .take()
                .ok_or_else(|| "Inicia sesión con tu Apple ID primero para probar JIT-less".to_string())?
        };
        let storage = make_storage()?;
        let rt = runtime()?;

        let sign_res = rt.block_on(async {
            let team = sl.get_team().await.map_err(|e| format!("get_team: {e}"))?;
            let email = sl.get_email().to_string();
            let cert_identity = CertificateIdentity::retrieve(
                &signing_machine_name(),
                &email,
                sl.get_dev_session(),
                &team,
                storage.as_ref(),
                &MaxCertsBehavior::<MaxCertsCallbackBox>::Error,
            )
            .await
            .map_err(|e| format!("No se pudo recuperar el certificado de firma activo: {e}"))?;

            let signer = build_rust_cms_signer(&cert_identity)?;
            let empty_entitlements = plist::Dictionary::new();
            let cfg = MachOSigningConfig::new(
                &ident,
                &team.team_id,
                &empty_entitlements,
                Some(&signer),
            );
            sign_macho_file(&path, &cfg)
                .map_err(|e| format!("Error firmando dylib JIT-less: {e}"))?;

            Ok::<_, String>(GuestSignResult {
                signed: true,
                team_id: team.team_id,
                cert_serial: cert_identity.get_serial_number(),
                signed_files_count: 1,
            })
        });

        if let Ok(mut guard) = state().lock() {
            guard.sideloader = Some(sl);
        }
        sign_res
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_active_certificate_status() -> *mut c_char {
    let res = (|| -> Result<ActiveCertificateStatus, String> {
        let mut sl = {
            let mut guard = state().lock().map_err(|_| "State lock poisoned".to_string())?;
            guard
                .sideloader
                .take()
                .ok_or_else(|| "Inicia sesión con tu Apple ID primero".to_string())?
        };
        let storage = make_storage()?;
        let rt = runtime()?;

        let out = rt.block_on(async {
            let team = sl.get_team().await.map_err(|e| format!("get_team: {e}"))?;
            let certs = sl
                .get_dev_session()
                .list_all_development_certs(&team, None)
                .await
                .map_err(|e| format!("list_all_development_certs: {e}"))?;
            let email = sl.get_email().to_string();
            match CertificateIdentity::retrieve(
                &signing_machine_name(),
                &email,
                sl.get_dev_session(),
                &team,
                storage.as_ref(),
                &MaxCertsBehavior::<MaxCertsCallbackBox>::Error,
            )
            .await
            {
                Ok(ci) => Ok::<_, String>(ActiveCertificateStatus {
                    has_active_cert: true,
                    team_id: team.team_id,
                    cert_serial: ci.get_serial_number(),
                    machine_name: ci.machine_name,
                    active_certs_count: certs.len(),
                }),
                Err(_) => Ok::<_, String>(ActiveCertificateStatus {
                    has_active_cert: false,
                    team_id: team.team_id,
                    cert_serial: String::new(),
                    machine_name: String::new(),
                    active_certs_count: certs.len(),
                }),
            }
        });

        if let Ok(mut guard) = state().lock() {
            guard.sideloader = Some(sl);
        }
        out
    })();
    into_c_json(res)
}

// ---------------------------------------------------------------------------
// FFI de iLoader Music (parser, consenso multi-proveedor, etiquetado lofty y reversión)
// ---------------------------------------------------------------------------

#[unsafe(no_mangle)]
pub extern "C" fn iloader_music_parse_name(
    name: *const c_char,
    path: *const c_char,
) -> *mut c_char {
    let res = (|| -> Result<music::NameParse, String> {
        let name_str = cstr_to_string(name, "name")?;
        let path_opt = if path.is_null() {
            None
        } else {
            let p = cstr_to_string(path, "path")?;
            if p.is_empty() { None } else { Some(p) }
        };
        Ok(music::parse_name(&name_str, path_opt.as_deref()))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_music_plan_tags(
    requests_json: *const c_char,
    settings_json: *const c_char,
    cache_dir: *const c_char,
    progress_cb: Option<ProgressCallback>,
    progress_ctx: *mut c_void,
) -> *mut c_char {
    let ctx = SendPtr(progress_ctx);
    let res = (|| -> Result<music::PlanResponse, String> {
        let req_raw = cstr_to_string(requests_json, "requests_json")?;
        let requests: Vec<music::enrich::PlanRequest> =
            serde_json::from_str(&req_raw).map_err(|e| format!("requests_json inválido: {e}"))?;
        let settings: music::enrich::TagSettings = if settings_json.is_null() {
            music::enrich::TagSettings::default()
        } else {
            let s = cstr_to_string(settings_json, "settings_json")?;
            if s.trim().is_empty() {
                music::enrich::TagSettings::default()
            } else {
                serde_json::from_str(&s).map_err(|e| format!("settings_json inválido: {e}"))?
            }
        };
        let cache_path: Option<PathBuf> = if cache_dir.is_null() {
            None
        } else {
            let s = cstr_to_string(cache_dir, "cache_dir")?;
            if s.trim().is_empty() { None } else { Some(PathBuf::from(s)) }
        };

        let rt = runtime()?;
        let on_progress = |p: music::enrich::MetaProgress| {
            let frac = if p.total == 0 {
                1.0
            } else {
                (p.current as f32 / p.total as f32).clamp(0.0, 1.0)
            };
            let stage = format!("Analizando {}/{}: {}", p.current, p.total, p.file);
            emit_progress(progress_cb, ctx, frac, &stage);
        };
        let resp = rt.block_on(music::plan_tags(
            &requests,
            &settings,
            cache_path.as_deref(),
            Some(&on_progress),
        ));
        Ok(resp)
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_music_apply_tags(
    rows_json: *const c_char,
    settings_json: *const c_char,
    manifest_dir: *const c_char,
    progress_cb: Option<ProgressCallback>,
    progress_ctx: *mut c_void,
) -> *mut c_char {
    let ctx = SendPtr(progress_ctx);
    let res = (|| -> Result<music::enrich::ApplyResult, String> {
        let rows_raw = cstr_to_string(rows_json, "rows_json")?;
        let rows: Vec<music::ApplyRow> =
            serde_json::from_str(&rows_raw).map_err(|e| format!("rows_json inválido: {e}"))?;
        let settings: music::enrich::TagSettings = if settings_json.is_null() {
            music::enrich::TagSettings::default()
        } else {
            let s = cstr_to_string(settings_json, "settings_json")?;
            if s.trim().is_empty() {
                music::enrich::TagSettings::default()
            } else {
                serde_json::from_str(&s).map_err(|e| format!("settings_json inválido: {e}"))?
            }
        };
        let manifest_dir_str = cstr_to_string(manifest_dir, "manifest_dir")?;
        let manifest_path = PathBuf::from(&manifest_dir_str);

        let rt = runtime()?;
        let on_progress = |p: music::enrich::MetaProgress| {
            let frac = if p.total == 0 {
                1.0
            } else {
                (p.current as f32 / p.total as f32).clamp(0.0, 1.0)
            };
            let stage = format!("Etiquetando {}/{}: {}", p.current, p.total, p.file);
            emit_progress(progress_cb, ctx, frac, &stage);
        };
        let result = rt.block_on(music::apply_tags(
            rows,
            &settings,
            &manifest_path,
            Some(&on_progress),
        ));
        Ok(result)
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_music_list_manifests(manifest_dir: *const c_char) -> *mut c_char {
    let res = (|| -> Result<Vec<music::ManifestSummary>, String> {
        let dir = cstr_to_string(manifest_dir, "manifest_dir")?;
        Ok(music::list_manifests(Path::new(&dir)))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_music_revert_tags(
    manifest_path: *const c_char,
    indices_json: *const c_char,
) -> *mut c_char {
    let res = (|| -> Result<music::RevertResult, String> {
        let path_str = cstr_to_string(manifest_path, "manifest_path")?;
        let indices: Option<Vec<usize>> = if indices_json.is_null() {
            None
        } else {
            let s = cstr_to_string(indices_json, "indices_json")?;
            if s.trim().is_empty() || s.trim() == "null" {
                None
            } else {
                Some(serde_json::from_str(&s).map_err(|e| format!("indices_json inválido: {e}"))?)
            }
        };
        music::revert_tags(Path::new(&path_str), indices.as_deref())
    })();
    into_c_json(res)
}

fn cstr_opt(ptr: *const c_char, name: &str) -> Result<Option<String>, String> {
    if ptr.is_null() {
        return Ok(None);
    }
    let s = cstr_to_string(ptr, name)?;
    if s.trim().is_empty() {
        Ok(None)
    } else {
        Ok(Some(s))
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_yt_resolve(input: *const c_char) -> *mut c_char {
    let res = (|| -> Result<music::youtube::YtPlaylistInfo, String> {
        let query = cstr_to_string(input, "input")?;
        let rt = runtime()?;
        rt.block_on(music::youtube::yt_resolve_input(&query))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_yt_download_audio(
    video_id: *const c_char,
    dest_path: *const c_char,
    progress_cb: Option<ProgressCallback>,
    progress_ctx: *mut c_void,
) -> *mut c_char {
    let ctx = SendPtr(progress_ctx);
    let res = (|| -> Result<music::youtube::YtDownloadResult, String> {
        let vid = cstr_to_string(video_id, "video_id")?;
        let dest = cstr_to_string(dest_path, "dest_path")?;
        let rt = runtime()?;
        let on_progress = |frac: f32, stage: &str| {
            emit_progress(progress_cb, ctx, frac, stage);
        };
        rt.block_on(music::youtube::download_youtube_audio(
            &vid,
            Path::new(&dest),
            Some(&on_progress),
        ))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_yt_write_basic_tags(
    file_path: *const c_char,
    title: *const c_char,
    artist: *const c_char,
    album: *const c_char,
    thumbnail_url: *const c_char,
) -> *mut c_char {
    let res = (|| -> Result<music::youtube::YtBasicTagResult, String> {
        let path = cstr_to_string(file_path, "file_path")?;
        let title_str = cstr_to_string(title, "title")?;
        let artist_opt = cstr_opt(artist, "artist")?;
        let album_opt = cstr_opt(album, "album")?;
        let thumb_opt = cstr_opt(thumbnail_url, "thumbnail_url")?;
        let rt = runtime()?;
        rt.block_on(music::youtube::write_basic_youtube_tags(
            Path::new(&path),
            &title_str,
            artist_opt.as_deref(),
            album_opt.as_deref(),
            thumb_opt.as_deref(),
        ))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_yt_oauth_status(config_dir: *const c_char) -> *mut c_char {
    let res = (|| -> Result<music::youtube::YtOAuthStatus, String> {
        let dir = cstr_to_string(config_dir, "config_dir")?;
        Ok(music::youtube::oauth_status(Path::new(&dir)))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_yt_oauth_import_json(
    config_dir: *const c_char,
    raw_json: *const c_char,
) -> *mut c_char {
    let res = (|| -> Result<music::youtube::YtOAuthStatus, String> {
        let dir = cstr_to_string(config_dir, "config_dir")?;
        let raw = cstr_to_string(raw_json, "raw_json")?;
        music::youtube::oauth_import_client_json(Path::new(&dir), &raw)
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_yt_oauth_save_config(
    config_dir: *const c_char,
    client_id: *const c_char,
    client_secret: *const c_char,
) -> *mut c_char {
    let res = (|| -> Result<music::youtube::YtOAuthStatus, String> {
        let dir = cstr_to_string(config_dir, "config_dir")?;
        let cid = cstr_to_string(client_id, "client_id")?;
        let csec = cstr_to_string(client_secret, "client_secret")?;
        music::youtube::oauth_save_config(Path::new(&dir), &cid, &csec)
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_yt_oauth_begin_login(config_dir: *const c_char) -> *mut c_char {
    let res = (|| -> Result<music::youtube::YtOAuthLoginStart, String> {
        let dir = cstr_to_string(config_dir, "config_dir")?;
        let rt = runtime()?;
        rt.block_on(music::youtube::oauth_begin_login(Path::new(&dir)))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_yt_oauth_wait_login(config_dir: *const c_char) -> *mut c_char {
    let res = (|| -> Result<music::youtube::YtOAuthStatus, String> {
        let dir = cstr_to_string(config_dir, "config_dir")?;
        let rt = runtime()?;
        rt.block_on(music::youtube::oauth_wait_login(Path::new(&dir)))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_yt_oauth_cancel_login() -> *mut c_char {
    let res = (|| -> Result<serde_json::Value, String> {
        let rt = runtime()?;
        rt.block_on(music::youtube::oauth_cancel_login());
        Ok(serde_json::json!({ "cancelled": true }))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_yt_oauth_disconnect(config_dir: *const c_char) -> *mut c_char {
    let res = (|| -> Result<music::youtube::YtOAuthStatus, String> {
        let dir = cstr_to_string(config_dir, "config_dir")?;
        let rt = runtime()?;
        rt.block_on(music::youtube::oauth_disconnect(Path::new(&dir)))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_yt_oauth_list_playlists(config_dir: *const c_char) -> *mut c_char {
    let res = (|| -> Result<Vec<music::youtube::YtPlaylistSummary>, String> {
        let dir = cstr_to_string(config_dir, "config_dir")?;
        let rt = runtime()?;
        rt.block_on(music::youtube::oauth_list_playlists(Path::new(&dir)))
    })();
    into_c_json(res)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_yt_oauth_list_playlist_items(
    config_dir: *const c_char,
    playlist_id: *const c_char,
    title: *const c_char,
) -> *mut c_char {
    let res = (|| -> Result<music::youtube::YtPlaylistInfo, String> {
        let dir = cstr_to_string(config_dir, "config_dir")?;
        let pid = cstr_to_string(playlist_id, "playlist_id")?;
        let title_opt = cstr_opt(title, "title")?;
        let rt = runtime()?;
        rt.block_on(music::youtube::oauth_list_playlist_items(
            Path::new(&dir),
            &pid,
            title_opt.as_deref(),
        ))
    })();
    into_c_json(res)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CStr;

    fn parse_and_free(ptr: *mut c_char) -> serde_json::Value {
        assert!(!ptr.is_null());
        let s = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
        iloader_free_string(ptr);
        serde_json::from_str(&s).unwrap()
    }

    fn bundled_wda_ipa() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../bundledapps/WDA-unsigned.ipa")
    }

    fn zip_entry(ipa: &Path, name: &str) -> Vec<u8> {
        let mut a = ZipArchive::new(fs::File::open(ipa).unwrap()).unwrap();
        let mut e = a.by_name(name).unwrap();
        let mut buf = Vec::new();
        std::io::Read::read_to_end(&mut e, &mut buf).unwrap();
        buf
    }

    /// LC-16: el `.xctest` de WDA tiene un ID fuera del prefijo de la app; isideload lo
    /// rechaza en update_bundle_id. Tras normalizar, isideload lo acepta y el resto del IPA
    /// queda byte a byte igual.
    #[test]
    fn wda_xctest_id_is_normalized_for_isideload() {
        use isideload::sideload::application::Application;
        let src = bundled_wda_ipa();
        let tmp = std::env::temp_dir().join(format!("iloader_wda_norm_{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);

        let main_id = "com.facebook.WebDriverAgentRunner.xctrunner";
        let team_id = format!("{main_id}.P6WK54T96J");

        let mut orig = Application::new(src.clone()).unwrap();
        let err = orig.update_bundle_id(main_id, &team_id).unwrap_err();
        assert!(format!("{err}").contains("not part of the main app bundle identifier"), "{err}");

        let out = normalize_xctest_plugin_ids(&src, &tmp).unwrap().expect("debe reescribir");
        let xc = "Payload/WebDriverAgentRunner-Runner.app/PlugIns/WebDriverAgentRunner.xctest/Info.plist";
        let d: plist::Dictionary = plist::from_bytes(&zip_entry(&out, xc)).unwrap();
        assert_eq!(
            d.get("CFBundleIdentifier").and_then(|v| v.as_string()),
            Some("com.facebook.WebDriverAgentRunner.xctrunner.WebDriverAgentRunner")
        );

        let mut a = ZipArchive::new(fs::File::open(&src).unwrap()).unwrap();
        let names: Vec<String> = a.file_names().map(str::to_string).collect();
        let b = ZipArchive::new(fs::File::open(&out).unwrap()).unwrap();
        assert_eq!(b.len(), a.len());
        for n in names.iter().filter(|n| n.as_str() != xc && !n.ends_with('/')) {
            assert_eq!(zip_entry(&src, n), zip_entry(&out, n), "{n} cambió");
        }

        let mut norm = Application::new(out.clone()).unwrap();
        norm.update_bundle_id(main_id, &team_id).unwrap();
        assert_eq!(norm.bundle.bundle_identifier(), Some(team_id.as_str()));

        // Idempotente: un IPA ya normalizado no se vuelve a reescribir.
        assert!(normalize_xctest_plugin_ids(&out, &tmp.join("again")).unwrap().is_none());
        let _ = fs::remove_dir_all(&tmp);
    }

    /// Copia del respaldo /tmp al storage real: solo lo que falta, sin borrar el origen.
    #[test]
    fn migrates_fallback_storage_without_overwriting() {
        let base = std::env::temp_dir().join(format!("iloader_migr_{}", std::process::id()));
        let (from, to) = (base.join("from"), base.join("to"));
        let h = "a".repeat(64);
        fs::create_dir_all(from.join(&h)).unwrap();
        fs::create_dir_all(from.join("staging")).unwrap();
        fs::write(from.join(&h).join("key"), b"old").unwrap();
        fs::write(from.join("anisette_state"), b"ani").unwrap();
        fs::write(from.join(ANISETTE_STATE_KEY), b"current").unwrap();
        fs::write(from.join("last_sign_error.txt"), b"x").unwrap();
        fs::create_dir_all(to.join("shared_identity")).unwrap();
        assert_eq!(migrate_fallback_storage(&from, &to).unwrap(), 3);
        assert_eq!(fs::read(to.join(ANISETTE_STATE_KEY)).unwrap(), b"current");
        fs::write(to.join(ANISETTE_STATE_KEY), b"keep").unwrap();
        assert_eq!(fs::read(to.join(&h).join("key")).unwrap(), b"old");
        assert!(!to.join("staging").exists() && !to.join("last_sign_error.txt").exists());
        fs::write(to.join("anisette_state"), b"new").unwrap();
        assert_eq!(migrate_fallback_storage(&from, &to).unwrap(), 0);
        assert_eq!(fs::read(to.join("anisette_state")).unwrap(), b"new");
        assert_eq!(fs::read(to.join(ANISETTE_STATE_KEY)).unwrap(), b"keep");
        assert!(from.join(&h).join("key").exists());
        assert_eq!(migrate_fallback_storage(&base.join("nope"), &to).unwrap(), 0);
        fs::remove_dir_all(&base).ok();
    }

    /// La identidad del daemon (key.pem PKCS#8 + «AltStore») queda como la llave de
    /// isideload para ese email; la propia se conserva como key.own; sin carpeta, None.
    #[test]
    fn adopts_shared_identity_from_pc() {
        use rsa::pkcs8::{DecodePrivateKey, EncodePrivateKey};
        use sha2::{Digest, Sha256};
        let tmp = std::env::temp_dir().join(format!("iloader_shared_id_{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();
        let email = "someone@example.com";
        assert_eq!(adopt_shared_identity(&tmp, email).unwrap(), None);

        let hash: String = Sha256::digest(email.as_bytes()).iter().map(|b| format!("{b:02x}")).collect();
        fs::create_dir_all(tmp.join(&hash)).unwrap();
        fs::write(tmp.join(&hash).join("key"), b"own-key").unwrap();

        let mut rng = rand::thread_rng();
        let key = rsa::RsaPrivateKey::new(&mut rng, 1024).unwrap();
        let pem = key.to_pkcs8_pem(Default::default()).unwrap();
        let dir = tmp.join(SHARED_IDENTITY_DIR);
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("key.pem"), pem.as_bytes()).unwrap();
        fs::write(dir.join("machine_name.txt"), "AltStore\n").unwrap();

        assert_eq!(adopt_shared_identity(&tmp, email).unwrap().as_deref(), Some("AltStore"));
        let stored = fs::read(tmp.join(&hash).join("key")).unwrap();
        assert_eq!(rsa::RsaPrivateKey::from_pkcs8_der(&stored).unwrap(), key);
        assert_eq!(fs::read(tmp.join(&hash).join("key.own")).unwrap(), b"own-key");
        // Idempotente: segunda vez no toca key.own.
        assert_eq!(adopt_shared_identity(&tmp, email).unwrap().as_deref(), Some("AltStore"));
        assert_eq!(fs::read(tmp.join(&hash).join("key.own")).unwrap(), b"own-key");
        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn version_and_null_guards() {
        let v = parse_and_free(iloader_version());
        assert_eq!(v["ok"], true);
        assert_eq!(v["data"]["version"], "0.1.0");

        let err = parse_and_free(iloader_inspect_ipa(std::ptr::null()));
        assert_eq!(err["ok"], false);
        assert!(err["error"].as_str().unwrap().contains("Missing"));
    }

    #[test]
    fn zip_and_inspect_ipa_roundtrip() {
        let tmp = std::env::temp_dir().join(format!("iloader_ios_test_{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        let app_dir = tmp.join("Demo.app");
        fs::create_dir_all(&app_dir).unwrap();

        let mut dict = plist::Dictionary::new();
        dict.insert("CFBundleIdentifier".into(), plist::Value::String("dev.isyco.demo".into()));
        dict.insert("CFBundleDisplayName".into(), plist::Value::String("Demo App".into()));
        dict.insert("AppLoaderPayloadSHA256".into(), plist::Value::String("ab".repeat(32)));
        dict.insert("CFBundleShortVersionString".into(), plist::Value::String("1.2.3".into()));
        dict.insert("CFBundleVersion".into(), plist::Value::String("42".into()));
        dict.insert("MinimumOSVersion".into(), plist::Value::String("16.0".into()));
        dict.insert("CFBundleExecutable".into(), plist::Value::String("Demo".into()));
        plist::Value::Dictionary(dict)
            .to_file_binary(app_dir.join("Info.plist"))
            .unwrap();
        fs::write(app_dir.join("Demo"), b"fake-macho").unwrap();

        let ipa_path = tmp.join("Demo.ipa");
        zip_app_bundle_to_ipa(&app_dir, &ipa_path).unwrap();

        let meta = inspect_ipa_file(&ipa_path).unwrap();
        assert_eq!(meta.app_name, "Demo App");
        assert_eq!(meta.bundle_id, "dev.isyco.demo");
        assert_eq!(meta.short_version, "1.2.3");
        assert_eq!(meta.version, "42");
        assert_eq!(meta.min_os, "16.0");
        assert_eq!(meta.executable, "Demo");
        assert!(!meta.is_encrypted_fairplay);
        assert!(!meta.has_extensions);
        assert!(meta.size_bytes > 0);

        let c_path = CString::new(ipa_path.to_str().unwrap()).unwrap();
        let json = parse_and_free(iloader_inspect_ipa(c_path.as_ptr()));
        assert_eq!(json["ok"], true);
        assert_eq!(json["data"]["bundleId"], "dev.isyco.demo");
        assert_eq!(json["data"]["appLoaderPayloadSha256"], "ab".repeat(32));

        // Test safe guest extraction roundtrip
        let extracted_dest = tmp.join("ExtractedGuest.app");
        let extracted = extract_guest_ipa_safe(&ipa_path, &extracted_dest).unwrap();
        assert_eq!(extracted.bundle_id, "dev.isyco.demo");
        assert!(Path::new(&extracted.executable_path).is_file());

        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn zip_traversal_and_fairplay_detection_guards() {
        assert!(is_safe_zip_rel_path("Payload/Demo.app/Info.plist"));
        assert!(!is_safe_zip_rel_path("../evil"));
        assert!(!is_safe_zip_rel_path("Payload/Demo.app/../../escape"));
        assert!(!is_safe_zip_rel_path("/etc/passwd"));
        assert!(!is_safe_zip_rel_path("Payload/\0evil"));

        // Minimal Mach-O 64-bit header + LC_ENCRYPTION_INFO_64 (cmd=0x2c, cmdsize=24)
        let mut macho = vec![0u8; 32 + 24];
        macho[0..4].copy_from_slice(&0xfeed_facfu32.to_le_bytes()); // MH_MAGIC_64
        macho[16..20].copy_from_slice(&1u32.to_le_bytes()); // ncmds = 1
        macho[32..36].copy_from_slice(&0x2cu32.to_le_bytes()); // LC_ENCRYPTION_INFO_64
        macho[36..40].copy_from_slice(&24u32.to_le_bytes()); // cmdsize = 24
        macho[48..52].copy_from_slice(&0u32.to_le_bytes()); // cryptid = 0 (unencrypted)
        assert!(!is_macho_fairplay_encrypted(&macho));

        macho[48..52].copy_from_slice(&1u32.to_le_bytes()); // cryptid = 1 (FairPlay)
        assert!(is_macho_fairplay_encrypted(&macho));
    }

    #[test]
    fn parse_mobileprovision_extracts_real_expiration() {
        let mut fake_cms = vec![0x30, 0x82, 0x05, 0x00, 0x06, 0x09];
        fake_cms.extend_from_slice(
            br#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>AppIDName</key>
    <string>Demo</string>
    <key>ExpirationDate</key>
    <date>2026-12-08T21:15:00Z</date>
</dict>
</plist>"#,
        );
        fake_cms.extend_from_slice(&[0xA0, 0x82, 0x01, 0xFF]);

        let exp = parse_mobileprovision_expiration(&fake_cms).unwrap();
        assert_eq!(exp, "2026-12-08T21:15:00Z");
        assert!(parse_mobileprovision_expiration(b"not a profile").is_none());
    }

    #[test]
    fn fast_refresh_selects_main_and_extension_app_ids() {
        let all = vec![
            "com.google.ios.youtubemusic.TEAM123456".to_string(),
            "com.google.ios.youtubemusic.TEAM123456.ShareExtension".to_string(),
            "com.google.ios.youtubemusic.TEAM123456.Widget".to_string(),
            "com.google.ios.youtubemusic2.TEAM123456".to_string(),
            "XTL-TEAM123456.dev.isyco.iloaderios".to_string(),
            "XTL-TEAM123456.dev.isyco.iloaderios.Widget".to_string(),
        ];

        let ytm = select_app_ids_for_fast_refresh(&all, "com.google.ios.youtubemusic", "TEAM123456");
        assert_eq!(
            ytm,
            vec![
                "com.google.ios.youtubemusic.TEAM123456",
                "com.google.ios.youtubemusic.TEAM123456.ShareExtension",
                "com.google.ios.youtubemusic.TEAM123456.Widget",
            ]
        );

        let self_ids = select_app_ids_for_fast_refresh(&all, "dev.isyco.iloaderios", "TEAM123456");
        assert_eq!(
            self_ids,
            vec![
                "XTL-TEAM123456.dev.isyco.iloaderios",
                "XTL-TEAM123456.dev.isyco.iloaderios.Widget",
            ]
        );

        assert!(select_app_ids_for_fast_refresh(&all, "com.other.missing", "TEAM123456").is_empty());
    }
}
