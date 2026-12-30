//! Saca de un `.ipa` lo justo para dibujar su icono, sin descomprimirlo entero.

use std::ffi::c_char;
use std::fs;
use std::io::Read;
use std::path::Path;

use zip::ZipArchive;

use crate::{MAX_IPA_ENTRIES, cstr_to_string, into_c_json, is_safe_zip_rel_path};

const MAX_PLIST: u64 = 4 * 1024 * 1024;
const MAX_PNG: u64 = 8 * 1024 * 1024;
const MAX_CATALOG: u64 = 256 * 1024 * 1024;

/// Nombres de icono que declara un Info.plist, sin `.png`.
fn declared_names(info: &plist::Dictionary) -> Vec<String> {
    let mut names: Vec<String> = Vec::new();
    let mut collect = |dict: &plist::Dictionary| {
        for key in ["CFBundleIconFiles", "CFBundleIconName", "CFBundleIconFile"] {
            match dict.get(key) {
                Some(plist::Value::String(name)) => names.push(name.clone()),
                Some(plist::Value::Array(items)) => {
                    names.extend(items.iter().filter_map(|v| v.as_string()).map(String::from))
                }
                _ => {}
            }
        }
    };
    for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
        if let Some(primary) = info
            .get(key)
            .and_then(|v| v.as_dictionary())
            .and_then(|d| d.get("CFBundlePrimaryIcon"))
            .and_then(|v| v.as_dictionary())
        {
            collect(primary);
        }
    }
    collect(info);
    names
        .iter()
        .map(|n| n.trim_end_matches(".png").to_string())
        .filter(|n| !n.is_empty() && !n.contains('/'))
        .collect()
}

/// Copia a `dest_dir` el `Info.plist` y los PNG del icono, o `Assets.car` si solo está ahí.
/// Una lista vacía significa que el `.ipa` no trae icono.
pub fn extract_icon_files(ipa_path: &Path, dest_dir: &Path) -> Result<Vec<String>, String> {
    let file = fs::File::open(ipa_path).map_err(|e| format!("Cannot open IPA: {e}"))?;
    let mut archive = ZipArchive::new(file).map_err(|e| format!("Invalid IPA archive: {e}"))?;
    if archive.len() > MAX_IPA_ENTRIES {
        return Err(format!(
            "IPA excede el límite seguro de entradas ({MAX_IPA_ENTRIES})"
        ));
    }

    // Solo archivos sueltos en la raíz del `.app`: `Payload/X.app/archivo`.
    let root_files: Vec<(String, String)> = archive
        .file_names()
        .filter(|name| is_safe_zip_rel_path(name))
        .filter_map(|name| match name.split('/').collect::<Vec<_>>()[..] {
            ["Payload", app, file] if app.ends_with(".app") && !file.is_empty() => {
                Some((name.to_string(), file.to_string()))
            }
            _ => None,
        })
        .collect();

    let mut read = |entry: &str, limit: u64| -> Result<Vec<u8>, String> {
        let file = archive
            .by_name(entry)
            .map_err(|e| format!("ZIP entry error: {e}"))?;
        let mut bytes = Vec::new();
        file.take(limit + 1)
            .read_to_end(&mut bytes)
            .map_err(|e| format!("ZIP entry error: {e}"))?;
        if bytes.len() as u64 > limit {
            return Err(format!("{entry} excede el límite seguro"));
        }
        Ok(bytes)
    };

    let (plist_entry, _) = root_files
        .iter()
        .find(|(_, file)| file == "Info.plist")
        .ok_or_else(|| "No Payload/*.app/Info.plist found in IPA".to_string())?;
    let info = read(plist_entry, MAX_PLIST)?;
    let value: plist::Value =
        plist::from_bytes(&info).map_err(|e| format!("Invalid Info.plist: {e}"))?;
    let names = value
        .as_dictionary()
        .map(declared_names)
        .unwrap_or_default();

    let mut limit = MAX_PNG;
    let mut wanted: Vec<&(String, String)> = root_files
        .iter()
        .filter(|(_, file)| {
            file.to_lowercase().ends_with(".png")
                && names.iter().any(|n| file.starts_with(n.as_str()))
        })
        .collect();
    if wanted.is_empty() && !names.is_empty() {
        limit = MAX_CATALOG;
        wanted = root_files
            .iter()
            .filter(|(_, file)| file == "Assets.car")
            .collect();
    }
    if wanted.is_empty() {
        return Ok(Vec::new());
    }

    fs::create_dir_all(dest_dir).map_err(|e| format!("No se pudo crear la carpeta: {e}"))?;
    let write = |name: &str, bytes: &[u8]| {
        fs::write(dest_dir.join(name), bytes)
            .map_err(|e| format!("No se pudo guardar {name}: {e}"))
    };
    write("Info.plist", &info)?;
    let mut saved = Vec::new();
    for (entry, name) in wanted {
        write(name, &read(entry, limit)?)?;
        saved.push(name.clone());
    }
    Ok(saved)
}

#[unsafe(no_mangle)]
pub extern "C" fn iloader_extract_icon(
    ipa_path: *const c_char,
    dest_dir: *const c_char,
) -> *mut c_char {
    let res = (|| -> Result<Vec<String>, String> {
        let ipa = cstr_to_string(ipa_path, "ipa_path")?;
        let dest = cstr_to_string(dest_dir, "dest_dir")?;
        extract_icon_files(Path::new(&ipa), Path::new(&dest))
    })();
    into_c_json(res)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn extract(root: &Path, case: &str, icon: Option<&str>, files: &[&str]) -> (Vec<String>, PathBuf) {
        let app = root.join(case).join("Demo.app");
        fs::create_dir_all(app.join("Sub.bundle")).unwrap();
        let mut dict = plist::Dictionary::new();
        dict.insert(
            "CFBundleIdentifier".into(),
            plist::Value::String("dev.demo".into()),
        );
        if let Some(name) = icon {
            let mut primary = plist::Dictionary::new();
            primary.insert(
                "CFBundleIconFiles".into(),
                plist::Value::Array(vec![plist::Value::String(name.into())]),
            );
            let mut icons = plist::Dictionary::new();
            icons.insert(
                "CFBundlePrimaryIcon".into(),
                plist::Value::Dictionary(primary),
            );
            dict.insert("CFBundleIcons".into(), plist::Value::Dictionary(icons));
        }
        plist::Value::Dictionary(dict)
            .to_file_binary(app.join("Info.plist"))
            .unwrap();
        for file in files {
            fs::write(app.join(file), file.as_bytes()).unwrap();
        }
        let ipa = root.join(format!("{case}.ipa"));
        crate::zip_app_bundle_to_ipa(&app, &ipa).unwrap();
        let dest = root.join(format!("{case}-out"));
        let mut saved = extract_icon_files(&ipa, &dest).unwrap();
        saved.sort();
        (saved, dest)
    }

    #[test]
    fn prefers_loose_png_then_asset_catalog_and_never_guesses() {
        let root = std::env::temp_dir().join(format!("iloader_ios_icon_{}", std::process::id()));
        let all = [
            "AppIcon60x60@2x.png",
            "Otra.png",
            "Assets.car",
            "Sub.bundle/AppIcon60x60@3x.png",
        ];

        let (saved, dest) = extract(&root, "suelto", Some("AppIcon60x60"), &all);
        assert_eq!(saved, ["AppIcon60x60@2x.png"]);
        assert_eq!(fs::read(dest.join(&saved[0])).unwrap(), saved[0].as_bytes());
        assert!(dest.join("Info.plist").is_file());

        let catalog = extract(&root, "catalogo", Some("AppIcon"), &["Otra.png", "Assets.car"]);
        assert_eq!(catalog.0, ["Assets.car"]);
        assert!(extract(&root, "sin-archivo", Some("AppIcon"), &["Otra.png"]).0.is_empty());
        // Sin declarar icono no se adivina ninguno, aunque haya imágenes.
        assert!(extract(&root, "sin-declarar", None, &all).0.is_empty());

        fs::remove_dir_all(&root).unwrap();
    }
}
