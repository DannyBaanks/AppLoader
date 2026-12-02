use std::env;
use std::path::PathBuf;

/// Inyecta en tiempo de compilación local las credenciales OAuth de ISyCo Drive Mirror
/// (si existen en `~/.local/share/ISyCoDriveMirror/credentials.json` o en
/// `ILOADER_YT_OAUTH_CREDENTIALS_FILE`) para que el build personal no pida Client ID
/// en el iPhone y sin guardar nunca secretos dentro del repositorio git.
fn main() {
    println!("cargo:rerun-if-env-changed=ILOADER_YT_OAUTH_CREDENTIALS_FILE");
    println!("cargo:rerun-if-env-changed=HOME");

    let cred_path = env::var("ILOADER_YT_OAUTH_CREDENTIALS_FILE")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .map(PathBuf::from)
        .or_else(|| {
            env::var("HOME")
                .ok()
                .map(|h| PathBuf::from(h).join(".local/share/ISyCoDriveMirror/credentials.json"))
        });

    let Some(path) = cred_path else {
        return;
    };
    if !path.is_file() {
        return;
    }
    println!("cargo:rerun-if-changed={}", path.display());

    let Ok(raw) = std::fs::read_to_string(&path) else {
        return;
    };
    if let (Some(cid), Some(csec)) = (
        extract_json_string(&raw, "client_id"),
        extract_json_string(&raw, "client_secret"),
    ) {
        if !cid.is_empty() && !csec.is_empty() {
            println!("cargo:rustc-env=ILOADER_DEFAULT_YT_CLIENT_ID={cid}");
            println!("cargo:rustc-env=ILOADER_DEFAULT_YT_CLIENT_SECRET={csec}");
        }
    }
}

fn extract_json_string(raw: &str, key: &str) -> Option<String> {
    let needle = format!("\"{key}\"");
    let pos = raw.find(&needle)?;
    let rest = &raw[pos + needle.len()..];
    let colon = rest.find(':')?;
    let after_colon = rest[colon + 1..].trim_start();
    let tail = after_colon.strip_prefix('"')?;
    let end = tail.find('"')?;
    Some(tail[..end].to_string())
}
