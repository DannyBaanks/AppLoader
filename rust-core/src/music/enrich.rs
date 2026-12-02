//! Orquestación de metadatos: del nombre de archivo al archivo etiquetado.
//!
//! Este módulo es el único que conoce el flujo completo:
//! `parse` → `providers` → `consensus` → `tagwrite`, con un manifiesto JSON de
//! reversión. La UI nunca escribe archivos: pide un `plan`, lo revisa y luego
//! pide `apply` con las decisiones que haya tomado.

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use super::{
    consensus::{Resolved, ensure_cover, resolve},
    parse::parse_file_stem,
    providers::{CoverStore, MetaCache, MetaQuery, Provider, ProviderTrack, fetch_all},
    tagwrite::{self, ExistingTags, TagFields},
};

/// Progreso del análisis de metadatos, igual que `MusicDownloadProgress`:
/// la UI pinta la misma barra ASCII que usa la descarga.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MetaProgress {
    pub current: usize,
    pub total: usize,
    pub file: String,
    pub status: String,
    pub message: Option<String>,
}

/// Ajustes del etiquetado, tal como llegan desde la UI.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TagSettings {
    /// Consultar proveedores en red (por defecto sí).
    #[serde(default = "default_true")]
    pub online: bool,
    /// Proveedores activos por `id` (`itunes`, `deezer`, `musicbrainz`).
    #[serde(default = "default_providers")]
    pub providers: Vec<String>,
    /// Escribir los tags dentro del archivo.
    #[serde(default = "default_true")]
    pub write_tags: bool,
    /// Embeber la portada elegida.
    #[serde(default = "default_true")]
    pub embed_cover: bool,
    /// Renombrar el archivo a `Artista - Título.ext`.
    #[serde(default = "default_true")]
    pub rename_files: bool,
    /// Puntaje mínimo para aceptar un candidato.
    #[serde(default = "default_min_score")]
    pub min_score: u8,
    /// Candidatos a pedir por proveedor.
    #[serde(default = "default_limit")]
    pub limit: usize,
}

fn default_true() -> bool {
    true
}
fn default_providers() -> Vec<String> {
    Provider::all().iter().map(|p| p.id().to_string()).collect()
}
fn default_min_score() -> u8 {
    45
}
fn default_limit() -> usize {
    5
}

impl Default for TagSettings {
    fn default() -> Self {
        TagSettings {
            online: true,
            providers: default_providers(),
            write_tags: true,
            embed_cover: true,
            rename_files: true,
            min_score: default_min_score(),
            limit: default_limit(),
        }
    }
}

impl TagSettings {
    pub fn active_providers(&self) -> Vec<Provider> {
        if !self.online {
            return Vec::new();
        }
        let mut out: Vec<Provider> = self
            .providers
            .iter()
            .filter_map(|id| Provider::parse(id))
            .collect();
        out.sort_by_key(|p| p.priority());
        out.dedup();
        out
    }
}

/// Una portada expuesta a la UI.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CoverOption {
    /// Clave estable para que la UI elija (`itunes:https://…`).
    pub key: String,
    pub provider: String,
    pub url: String,
    /// Data URL `data:image/jpeg;base64,…` para pintarla en la vista previa.
    pub preview: Option<String>,
    pub width: u32,
    /// Proveedores que devolvieron esta misma imagen.
    pub same_as: Vec<String>,
}

/// Fila de la vista previa: qué pasaría con este archivo.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PlanRow {
    pub id: String,
    pub path: String,
    pub file_name: String,
    /// Nombre que quedaría tras renombrar.
    pub proposed_name: String,
    pub changed: bool,
    pub parsed_artist: Option<String>,
    pub parsed_title: String,
    pub parsed_track: Option<u32>,
    /// Anotaciones descartadas del nombre (`Prod. X`, `LETRA`).
    pub dropped: Vec<String>,
    pub parse_confidence: u8,
    pub alternatives: Vec<PlanAlternative>,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub year: Option<u32>,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub genre: Option<String>,
    pub covers: Vec<CoverOption>,
    /// Clave de la portada que se escribiría si no se cambia nada.
    pub chosen_cover: Option<String>,
    pub providers: Vec<String>,
    pub confidence: u8,
    pub notes: Vec<String>,
    /// Ya tenía tags de música antes (no es solo `encoder=Lavf`).
    pub already_tagged: bool,
    /// Portada ya embebida en el archivo, como data URL (si la hay).
    pub current_cover: Option<String>,
    /// Hay algo que escribir o renombrar.
    pub needs_write: bool,
    pub status: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PlanAlternative {
    pub artist: Option<String>,
    pub title: String,
    pub score: u8,
}

/// Resultado de aplicar el plan.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ApplyResult {
    pub tagged: usize,
    pub renamed: usize,
    pub skipped: usize,
    pub failed: usize,
    pub errors: Vec<String>,
    pub manifest: String,
    /// Rutas finales, para refrescar la lista de la UI.
    pub files: Vec<String>,
}

/// Decide el estado de una fila según la evidencia.
fn row_status(changed: bool, resolved: &Resolved, parsed_confidence: u8) -> String {
    if resolved.title.is_none() && resolved.artist.is_none() {
        return "unmatched".to_string();
    }
    if resolved.covers.len() > 1 {
        return "cover_choice".to_string();
    }
    if parsed_confidence < 60 || resolved.confidence < 55 {
        return "review".to_string();
    }
    if changed {
        return "ready".to_string();
    }
    "unchanged".to_string()
}

fn data_url(bytes: &[u8], mime: &str) -> String {
    use base64::Engine;
    let encoded = base64::engine::general_purpose::STANDARD.encode(bytes);
    format!("data:{mime};base64,{encoded}")
}

/// Sanea un nombre de archivo: quita lo que no puede existir en disco.
fn safe_file_name(name: &str) -> String {
    let mut out = String::with_capacity(name.len());
    for ch in name.chars() {
        if matches!(ch, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|') {
            out.push('-');
        } else if !ch.is_control() {
            out.push(ch);
        }
    }
    let trimmed = out.trim().trim_matches('.').trim();
    if trimmed.chars().count() > 150 {
        trimmed
            .chars()
            .take(150)
            .collect::<String>()
            .trim_end()
            .to_string()
    } else {
        trimmed.to_string()
    }
}

/// Nombre final propuesto. `Artist - Title.ext`; si no hay artista, el título.
pub fn proposed_file_name(resolved: &Resolved, fallback_title: &str, ext: &str) -> String {
    let title = resolved
        .title
        .as_deref()
        .filter(|t| !t.trim().is_empty())
        .unwrap_or(fallback_title);
    let base = match resolved.artist.as_deref().filter(|a| !a.trim().is_empty()) {
        Some(artist) => format!("{artist} - {title}"),
        None => title.to_string(),
    };
    let base = safe_file_name(&base);
    if ext.is_empty() {
        base
    } else {
        format!("{base}.{ext}")
    }
}

/// Construye los campos de tag a partir del consenso y las decisiones.
pub fn fields_from(
    resolved: &Resolved,
    parsed_title: &str,
    include_cover: Option<&(Vec<u8>, String)>,
) -> TagFields {
    TagFields {
        title: Some(
            resolved
                .title
                .clone()
                .filter(|t| !t.trim().is_empty())
                .unwrap_or_else(|| parsed_title.to_string()),
        ),
        artist: resolved.artist.clone(),
        album: resolved.album.clone(),
        album_artist: resolved
            .album_artist
            .clone()
            .or_else(|| resolved.artist.clone()),
        year: resolved.year,
        date: resolved.date.clone(),
        track_number: resolved.track_number,
        disc_number: resolved.disc_number,
        genre: resolved.genre.clone(),
        cover: include_cover.cloned(),
        ..Default::default()
    }
}

/// Entrada de una fila para planificar.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PlanRequest {
    pub path: String,
    /// Título original de YouTube cuando el archivo viene de una descarga.
    pub title: Option<String>,
    /// Canal de YouTube, si se conoce: pista para el artista.
    pub channel: Option<String>,
    pub duration_secs: Option<f64>,
}

/// Genera el plan completo y los consensos, para que `apply` no repita red.
/// No escribe nada en los archivos.
pub async fn build_plan(
    on_progress: Option<&(dyn Fn(MetaProgress) + Send + Sync)>,
    requests: &[PlanRequest],
    settings: &TagSettings,
    cache: Option<&MetaCache>,
    covers: &CoverStore,
) -> (Vec<PlanRow>, Vec<(String, Resolved)>) {
    let providers = settings.active_providers();
    let mut rows = Vec::with_capacity(requests.len());
    let mut resolved_out: Vec<(String, Resolved)> = Vec::with_capacity(requests.len());
    let total = requests.len();

    for (index, request) in requests.iter().enumerate() {
        let path = PathBuf::from(&request.path);
        let file_name = path
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_else(|| request.path.clone());
        let stem = path
            .file_stem()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_else(|| file_name.clone());
        let ext = path
            .extension()
            .map(|e| e.to_string_lossy().to_string())
            .unwrap_or_default();

        let parsed = parse_file_stem(&stem);
        let existing: Option<ExistingTags> = tagwrite::read(&path);
        let already_tagged = existing.as_ref().map(|e| e.has_any_tag).unwrap_or(false);
        let current_cover = existing
            .as_ref()
            .and_then(|e| e.fields.cover.as_ref())
            .map(|(bytes, mime)| data_url(bytes, mime));

        // La duración de la playlist es la única pista antes de descargar; el
        // scoring la usa para descartar otra grabación.
        let duration = request.duration_secs;
        // Si el archivo ya tenía tags, su álbum desambigua mejor que una
        // búsqueda a ciegas.
        let known_album = existing
            .as_ref()
            .filter(|e| e.has_any_tag)
            .and_then(|e| e.fields.album.clone());

        let query = match request.title.as_deref() {
            Some(title) if !title.trim().is_empty() => {
                let from_title = super::parse::parse_youtube(title, request.channel.as_deref());
                MetaQuery {
                    title: from_title.title.clone(),
                    artist: from_title.artist.clone().or(parsed.artist.clone()),
                    album: known_album,
                    duration_secs: duration,
                }
            }
            _ => {
                let mut query = MetaQuery::from_parsed(&parsed, duration);
                query.album = known_album;
                query
            }
        };

        let candidates: Vec<(Provider, Vec<ProviderTrack>)> = if providers.is_empty() {
            Vec::new()
        } else {
            fetch_all(&providers, &query, cache, settings.limit).await
        };
        let mut resolved = resolve(&parsed, duration, &candidates, settings.min_score);

        // Deezer no da año ni pista en la búsqueda, solo en el detalle del
        // álbum. Si el consenso se quedó sin año, se pide una vez.
        if resolved.year.is_none() {
            if let Some(album_id) = candidates
                .iter()
                .filter(|(provider, _)| *provider == Provider::Deezer)
                .flat_map(|(_, tracks)| tracks.iter())
                .find_map(|track| track.external_id.clone())
            {
                if let Some(detail) = super::providers::deezer_album(&album_id).await {
                    resolved.year = detail.year;
                    if resolved.date.is_none() {
                        resolved.date = detail.date.clone();
                    }
                    if resolved.genre.is_none() {
                        resolved.genre = detail.genre.clone();
                    }
                }
            }
        }

        // Descargar las portadas únicas: hace falta para agruparlas por parecido
        // real y para poder embeberlas y mostrarlas.
        for candidate in resolved.covers.iter_mut() {
            ensure_cover(covers, candidate).await;
        }
        resolved.covers = super::consensus::group_covers(std::mem::take(&mut resolved.covers));

        let cover_options: Vec<CoverOption> = resolved
            .covers
            .iter()
            .map(|cover| CoverOption {
                key: cover.key(),
                provider: cover.provider.id().to_string(),
                url: cover.url.clone(),
                preview: cover
                    .bytes
                    .as_deref()
                    .map(|bytes| data_url(bytes, &cover.mime)),
                width: cover.width,
                same_as: cover.same_as.iter().map(|p| p.id().to_string()).collect(),
            })
            .collect();
        let chosen_cover = cover_options.first().map(|c| c.key.clone());

        let proposed_name = proposed_file_name(&resolved, &parsed.title, &ext);
        // «Cambió» incluye tags nuevos, no solo el nombre: un archivo puede
        // llamarse bien y no tener ni artista ni portada.
        // Conservar la portada que el archivo ya tenía si no hay ninguna nueva:
        // reescribir tags sin portada la borraría.
        let existing_cover = existing
            .as_ref()
            .filter(|e| e.has_any_tag)
            .and_then(|e| e.fields.cover.clone());
        let new_fields = fields_from(
            &resolved,
            &parsed.title,
            existing_cover.as_ref().filter(|_| cover_options.is_empty()),
        );
        let tags_needed = super::consensus::needs_tag_write(existing.as_ref(), &new_fields);
        let changed = proposed_name != file_name || tags_needed;
        let status = row_status(changed, &resolved, parsed.confidence);

        // Barra de progreso: archivo a archivo.
        if let Some(cb) = on_progress {
            cb(MetaProgress {
                current: index + 1,
                total,
                file: file_name.clone(),
                status: "done".into(),
                message: None,
            });
        }
        resolved_out.push((request.path.clone(), resolved.clone()));
        rows.push(PlanRow {
            id: request.path.clone(),
            path: request.path.clone(),
            file_name,
            proposed_name,
            changed,
            parsed_artist: parsed.artist.clone(),
            parsed_title: parsed.title.clone(),
            parsed_track: parsed.track,
            dropped: parsed.dropped.clone(),
            parse_confidence: parsed.confidence,
            alternatives: parsed
                .alternatives
                .iter()
                .map(|alt| PlanAlternative {
                    artist: alt.artist.clone(),
                    title: alt.title.clone(),
                    score: alt.score,
                })
                .collect(),
            album: resolved.album.clone(),
            album_artist: resolved.album_artist.clone(),
            year: resolved.year,
            track_number: resolved.track_number.or(parsed.track),
            disc_number: resolved.disc_number,
            genre: resolved.genre.clone(),
            covers: cover_options,
            chosen_cover,
            providers: resolved.providers.clone(),
            confidence: resolved.confidence,
            notes: resolved.notes.clone(),
            already_tagged,
            current_cover,
            needs_write: changed,
            status,
        });
    }
    (rows, resolved_out)
}

/// Decisión del usuario sobre una fila.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RowDecision {
    /// Ruta de la fila; se valida contra `PlanRow::path`.
    pub path: String,
    /// `None` = usar la portada propuesta. `Some("")` = sin portada.
    pub cover: Option<String>,
    /// Nombre final elegido; `None` = el propuesto.
    pub file_name: Option<String>,
    /// Campos corregidos a mano.
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub year: Option<u32>,
    pub track_number: Option<u32>,
}

/// Manifiesto: qué se cambió en cada archivo, con el estado previo completo.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ManifestEntry {
    pub path_before: String,
    pub path_after: String,
    pub tags_before: TagFields,
    pub had_tags_before: bool,
    pub tags_after: TagFields,
    pub cover_after: Option<String>,
    pub applied_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Manifest {
    pub version: u32,
    pub created_at: String,
    pub entry_count: usize,
    pub entries: Vec<ManifestEntry>,
}

/// Resultado de aplicar una sola fila.
pub struct ApplyOutcome {
    pub tagged: bool,
    pub renamed: bool,
    pub error: Option<String>,
    pub final_path: String,
    pub manifest: Option<ManifestEntry>,
}

/// Aplica una fila: escribe tags y renombra si hace falta.
///
/// El manifiesto se construye con el estado previo leído **antes** de escribir,
/// para que un fallo posterior siga siendo reversible.
pub fn apply_row(
    row: &PlanRow,
    decision: &RowDecision,
    settings: &TagSettings,
    resolved: &Resolved,
    cover_bytes: Option<(Vec<u8>, String)>,
) -> ApplyOutcome {
    let path_before = PathBuf::from(&row.path);
    let existed = tagwrite::read(&path_before);
    let tags_before = existed
        .as_ref()
        .map(|e| e.fields.clone())
        .unwrap_or_default();
    let had_tags = existed.as_ref().map(|e| e.has_any_tag).unwrap_or(false);

    // Los campos respetan la decisión manual.
    let mut fields = fields_from(resolved, &row.parsed_title, None);
    if let Some(title) = decision.title.clone() {
        fields.title = Some(title);
    }
    if let Some(artist) = decision.artist.clone() {
        fields.artist = Some(artist);
        if fields.album_artist.is_none() {
            fields.album_artist = fields.artist.clone();
        }
    }
    if let Some(album) = decision.album.clone() {
        fields.album = Some(album);
    }
    if decision.year.is_some() {
        fields.year = decision.year;
        fields.date = None;
    }
    if decision.track_number.is_some() {
        fields.track_number = decision.track_number;
    }
    if settings.embed_cover {
        fields.cover = cover_bytes;
    }

    let mut tagged = false;
    let mut error: Option<String> = None;

    if settings.write_tags && !fields.is_empty() {
        match tagwrite::write(&path_before, &fields) {
            Ok(()) => tagged = true,
            Err(e) => error = Some(format!("{}: {e}", row.file_name)),
        }
    }

    // Renombrar solo si los tags se escribieron bien (o si no se pedían).
    let mut final_path = row.path.clone();
    let mut renamed = false;
    if settings.rename_files && error.is_none() {
        let target_name = decision
            .file_name
            .clone()
            .filter(|name| !name.trim().is_empty())
            .unwrap_or_else(|| row.proposed_name.clone());
        let target_name = safe_file_name(&target_name);
        let directory = path_before
            .parent()
            .map(|p| p.to_path_buf())
            .unwrap_or_else(|| PathBuf::from("."));
        let mut target = directory.join(&target_name);
        if target != path_before {
            // Nunca se sobrescribe: `(1)`, `(2)`, …
            let mut counter = 1;
            while target.exists() {
                let stem = Path::new(&target_name)
                    .file_stem()
                    .map(|s| s.to_string_lossy().to_string())
                    .unwrap_or_default();
                let ext = Path::new(&target_name)
                    .extension()
                    .map(|e| e.to_string_lossy().to_string())
                    .unwrap_or_default();
                let candidate = if ext.is_empty() {
                    format!("{stem} ({counter})")
                } else {
                    format!("{stem} ({counter}).{ext}")
                };
                target = directory.join(candidate);
                counter += 1;
                if counter > 50 {
                    break;
                }
            }
            match std::fs::rename(&path_before, &target) {
                Ok(()) => {
                    renamed = true;
                    final_path = target.to_string_lossy().to_string();
                }
                Err(e) => {
                    error = Some(format!("{}: no se pudo renombrar: {e}", row.file_name));
                }
            }
        }
    }

    let manifest = ManifestEntry {
        path_before: row.path.clone(),
        path_after: final_path.clone(),
        tags_before,
        had_tags_before: had_tags,
        tags_after: fields,
        cover_after: decision
            .cover
            .clone()
            .or_else(|| row.chosen_cover.clone()),
        applied_at: chrono::Utc::now().to_rfc3339(),
    };

    ApplyOutcome {
        tagged,
        renamed,
        error,
        final_path,
        manifest: Some(manifest),
    }
}

/// Escribe el manifiesto junto a la biblioteca.
pub fn write_manifest(dir: &Path, manifest: &Manifest) -> Result<String, String> {
    std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let stamp = chrono::Utc::now().format("%Y%m%d-%H%M%S").to_string();
    let path = dir.join(format!("isymusic-manifest-{stamp}.json"));
    let json = serde_json::to_vec_pretty(manifest).map_err(|e| e.to_string())?;
    std::fs::write(&path, json).map_err(|e| e.to_string())?;
    Ok(path.to_string_lossy().to_string())
}

/// Revierte una entrada del manifiesto: restaura tags y nombre.
pub fn revert_entry(entry: &ManifestEntry) -> Result<(), String> {
    let current = PathBuf::from(&entry.path_after);
    if !current.exists() {
        return Err(format!("no existe {}", entry.path_after));
    }
    if entry.had_tags_before {
        tagwrite::write(&current, &entry.tags_before)?;
    }
    let before = PathBuf::from(&entry.path_before);
    if before != current && !before.exists() {
        std::fs::rename(&current, &before).map_err(|e| e.to_string())?;
    }
    Ok(())
}

/// Busca la portada elegida dentro del plan ya resuelto.
///
/// Es la vía preferente en `apply`: los bytes ya están en memoria del consenso
/// y solo si faltan se pide a la caché de red.
pub fn pick_cover(resolved: &Resolved, key: Option<&str>) -> Option<(Vec<u8>, String)> {
    let key = key?;
    if key.trim().is_empty() {
        return None;
    }
    let candidate = resolved.covers.iter().find(|c| c.key() == key)?;
    candidate
        .bytes
        .as_ref()
        .map(|bytes| (bytes.clone(), candidate.mime.clone()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn resolved_with(artist: &str, title: &str) -> Resolved {
        Resolved {
            title: Some(title.into()),
            artist: Some(artist.into()),
            ..Default::default()
        }
    }

    #[test]
    fn proposed_name_is_artist_dash_title() {
        let resolved = resolved_with("Cráneo", "Fly Chill");
        assert_eq!(
            proposed_file_name(&resolved, "Fly Chill", "m4a"),
            "Cráneo - Fly Chill.m4a"
        );
    }

    #[test]
    fn proposed_name_without_artist_uses_title() {
        let resolved = Resolved {
            title: Some("Alone".into()),
            ..Default::default()
        };
        assert_eq!(proposed_file_name(&resolved, "Alone", "m4a"), "Alone.m4a");
    }

    #[test]
    fn invalid_characters_are_replaced() {
        let resolved = resolved_with("AC/DC", "Back: In Black");
        assert_eq!(
            proposed_file_name(&resolved, "x", "mp3"),
            "AC-DC - Back- In Black.mp3"
        );
    }

    #[test]
    fn long_names_are_truncated_by_chars() {
        let title = "á".repeat(300);
        let resolved = resolved_with("Artist", &title);
        let name = proposed_file_name(&resolved, &title, "m4a");
        assert!(name.chars().count() <= 160, "{}", name.chars().count());
    }

    #[test]
    fn settings_defaults_are_online() {
        let settings = TagSettings::default();
        assert!(settings.online);
        assert_eq!(settings.active_providers().len(), 3);
    }

    #[test]
    fn offline_disables_providers() {
        let settings = TagSettings {
            online: false,
            ..TagSettings::default()
        };
        assert!(settings.active_providers().is_empty());
    }

    #[test]
    fn provider_subset_is_respected_and_sorted() {
        let settings = TagSettings {
            providers: vec!["deezer".into(), "itunes".into()],
            ..TagSettings::default()
        };
        assert_eq!(
            settings.active_providers(),
            vec![Provider::Itunes, Provider::Deezer]
        );
    }

    #[test]
    fn status_marks_unmatched_and_cover_choice() {
        let empty = Resolved::default();
        assert_eq!(row_status(false, &empty, 80), "unmatched");
        let mut one_cover = resolved_with("A", "B");
        one_cover.covers = vec![];
        one_cover.confidence = 80;
        assert_eq!(row_status(true, &one_cover, 80), "ready");
        // Confianza baja => a revisar, aunque haya match.
        one_cover.confidence = 30;
        assert_eq!(row_status(true, &one_cover, 80), "review");
    }

    #[test]
    fn pick_cover_returns_none_for_unknown_keys() {
        let resolved = resolved_with("A", "B");
        assert!(pick_cover(&resolved, None).is_none());
        assert!(pick_cover(&resolved, Some("")).is_none());
        assert!(pick_cover(&resolved, Some("itunes:nope")).is_none());
    }
}
