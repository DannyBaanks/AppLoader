//! Motor de metadatos y etiquetado de iLoader Music portado a iOS (`rust-core`).
//!
//! Reutiliza intactos `parse`, `providers`, `consensus`, `enrich` y `tagwrite`
//! (licencia MIT, `iloader-music`), reemplazando únicamente los comandos Tauri
//! por estado compartido y progreso vía callback C FFI.

pub mod consensus;
pub mod enrich;
#[cfg(test)]
pub mod fixtures;
pub mod parse;
pub mod providers;
pub mod tagwrite;
pub mod youtube;

use std::collections::HashMap;
use std::path::Path;
use std::sync::OnceLock;

use serde::{Deserialize, Serialize};

use consensus::Resolved;
use enrich::{
    ApplyResult, Manifest, ManifestEntry, MetaProgress, PlanRequest, PlanRow, RowDecision,
    TagSettings, apply_row, build_plan, write_manifest,
};
use parse::parse_file_stem;
use providers::{CoverStore, MetaCache, Provider, default_cache_dir};

#[derive(Default)]
pub struct MusicMetaState {
    covers: CoverStore,
    resolved: tokio::sync::Mutex<HashMap<String, Resolved>>,
}

impl MusicMetaState {
    pub fn shared() -> &'static Self {
        static STATE: OnceLock<MusicMetaState> = OnceLock::new();
        STATE.get_or_init(MusicMetaState::default)
    }

    async fn remember(&self, path: String, resolved: Resolved) {
        self.resolved.lock().await.insert(path, resolved);
    }

    async fn recall(&self, path: &str) -> Option<Resolved> {
        self.resolved.lock().await.get(path).cloned()
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PlanResponse {
    pub rows: Vec<PlanRow>,
    pub summary: String,
    pub total: usize,
    pub ready: usize,
    pub review: usize,
    pub unmatched: usize,
    pub cover_choice: usize,
    pub providers_used: Vec<String>,
    pub online: bool,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ApplyRow {
    pub row: PlanRow,
    #[serde(default)]
    pub decision: Option<RowDecision>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ManifestSummary {
    pub path: String,
    pub created_at: String,
    pub entry_count: usize,
    pub file_name: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RevertResult {
    pub reverted: usize,
    pub failed: usize,
    pub errors: Vec<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NameParse {
    pub artist: Option<String>,
    pub title: String,
    pub display: String,
    pub track: Option<u32>,
    pub version: Option<String>,
    pub featured: Vec<String>,
    pub dropped: Vec<String>,
    pub confidence: u8,
    pub alternatives: Vec<String>,
    pub current_cover: Option<String>,
}

fn summarize(rows: &[PlanRow], online: bool) -> PlanResponse {
    let count = |status: &str| rows.iter().filter(|row| row.status == status).count();
    let total = rows.len();
    let ready = count("ready") + count("unchanged");
    let review = count("review");
    let unmatched = count("unmatched");
    let cover_choice = count("cover_choice");
    let mut providers: Vec<String> = rows
        .iter()
        .flat_map(|row| row.providers.iter().cloned())
        .collect();
    providers.sort();
    providers.dedup();
    let summary = if !online {
        format!("{total} archivos · solo lectura local (sin red)")
    } else if unmatched == 0 {
        format!("{total} archivos · {ready} listos · {review} a revisar")
    } else {
        format!(
            "{total} archivos · {ready} listos · {review} a revisar · {unmatched} sin coincidencia"
        )
    };
    PlanResponse {
        rows: rows.to_vec(),
        summary,
        total,
        ready,
        review,
        unmatched,
        cover_choice,
        providers_used: providers,
        online,
    }
}

pub async fn plan_tags(
    files: &[PlanRequest],
    settings: &TagSettings,
    cache_base: Option<&Path>,
    on_progress: Option<&(dyn Fn(MetaProgress) + Send + Sync)>,
) -> PlanResponse {
    let state = MusicMetaState::shared();
    let cache = cache_base.map(|base| MetaCache::new(default_cache_dir(base)));
    let (rows, resolved) = build_plan(on_progress, files, settings, cache.as_ref(), &state.covers).await;
    for (path, item) in resolved {
        state.remember(path, item).await;
    }
    let online = !settings.active_providers().is_empty();
    summarize(&rows, online)
}

async fn fetch_cover_bytes(state: &MusicMetaState, key: &str) -> Option<(Vec<u8>, String)> {
    let (provider_id, url) = key.split_once(':')?;
    let provider = Provider::parse(provider_id)?;
    let cover = state.covers.get_or_fetch(provider, url).await?;
    Some((cover.bytes, cover.mime))
}

pub async fn apply_tags(
    rows: Vec<ApplyRow>,
    settings: &TagSettings,
    manifest_dir: &Path,
    on_progress: Option<&(dyn Fn(MetaProgress) + Send + Sync)>,
) -> ApplyResult {
    let state = MusicMetaState::shared();
    let mut tagged = 0usize;
    let mut renamed = 0usize;
    let mut skipped = 0usize;
    let mut failed = 0usize;
    let mut errors: Vec<String> = Vec::new();
    let mut manifests: Vec<ManifestEntry> = Vec::new();
    let mut files_out: Vec<String> = Vec::new();

    let total = rows.len();
    for (index, item) in rows.into_iter().enumerate() {
        let row = item.row;
        if let Some(decision) = item.decision.as_ref() {
            if !decision.path.is_empty() && decision.path != row.path {
                let message = "la decisión apunta a otro archivo, se omite".to_string();
                errors.push(format!("{}: {message}", row.file_name));
                if let Some(cb) = on_progress {
                    cb(MetaProgress {
                        current: index + 1,
                        total,
                        file: row.file_name.clone(),
                        status: "error".into(),
                        message: Some(message),
                    });
                }
                failed += 1;
                files_out.push(row.path.clone());
                continue;
            }
        }
        let decision = item.decision.unwrap_or(RowDecision {
            path: row.path.clone(),
            cover: None,
            file_name: None,
            title: None,
            artist: None,
            album: None,
            year: None,
            track_number: None,
        });

        let mut resolved = state.recall(&row.path).await.unwrap_or_else(|| Resolved {
            title: Some(row.parsed_title.clone()),
            artist: row.parsed_artist.clone(),
            album: row.album.clone(),
            album_artist: row.album_artist.clone(),
            year: row.year,
            track_number: row.track_number,
            disc_number: row.disc_number,
            genre: row.genre.clone(),
            covers: Vec::new(),
            ..Default::default()
        });
        if decision.title.is_some() {
            resolved.title = decision.title.clone();
        }
        if decision.artist.is_some() {
            resolved.artist = decision.artist.clone();
        }
        if decision.album.is_some() {
            resolved.album = decision.album.clone();
        }
        if decision.year.is_some() {
            resolved.year = decision.year;
        }
        if decision.track_number.is_some() {
            resolved.track_number = decision.track_number;
        }

        let cover_key = decision.cover.clone().or_else(|| row.chosen_cover.clone());
        let cover_bytes = match cover_key.as_deref() {
            None | Some("") => None,
            Some(key) => match enrich::pick_cover(&resolved, Some(key)) {
                Some(bytes) => Some(bytes),
                None => fetch_cover_bytes(state, key).await,
            },
        };

        let outcome = apply_row(&row, &decision, settings, &resolved, cover_bytes);
        if let Some(cb) = on_progress {
            cb(MetaProgress {
                current: index + 1,
                total,
                file: row.file_name.clone(),
                status: if outcome.error.is_some() {
                    "error".into()
                } else {
                    "done".into()
                },
                message: outcome.error.clone(),
            });
        }
        if let Some(error) = outcome.error {
            failed += 1;
            errors.push(error);
        } else {
            if outcome.tagged {
                tagged += 1;
            }
            if outcome.renamed {
                renamed += 1;
            }
            if !outcome.tagged && !outcome.renamed {
                skipped += 1;
            }
        }
        files_out.push(outcome.final_path);
        if let Some(entry) = outcome.manifest {
            manifests.push(entry);
        }
    }

    let manifest = Manifest {
        version: 1,
        created_at: chrono::Utc::now().to_rfc3339(),
        entry_count: manifests.len(),
        entries: manifests,
    };
    let manifest_path = write_manifest(manifest_dir, &manifest).unwrap_or_default();

    ApplyResult {
        tagged,
        renamed,
        skipped,
        failed,
        errors,
        manifest: manifest_path,
        files: files_out,
    }
}

pub fn list_manifests(manifest_dir: &Path) -> Vec<ManifestSummary> {
    let mut out: Vec<ManifestSummary> = Vec::new();
    let Ok(entries) = std::fs::read_dir(manifest_dir) else {
        return out;
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().to_string();
        if !name.starts_with("isymusic-manifest-") || !name.ends_with(".json") {
            continue;
        }
        let Ok(data) = std::fs::read(entry.path()) else {
            continue;
        };
        let Ok(manifest) = serde_json::from_slice::<Manifest>(&data) else {
            continue;
        };
        out.push(ManifestSummary {
            path: entry.path().to_string_lossy().to_string(),
            created_at: manifest.created_at,
            entry_count: manifest.entry_count,
            file_name: name,
        });
    }
    out.sort_by(|a, b| b.created_at.cmp(&a.created_at));
    out
}

pub fn revert_tags(manifest_path: &Path, indices: Option<&[usize]>) -> Result<RevertResult, String> {
    let data = std::fs::read(manifest_path).map_err(|e| e.to_string())?;
    let manifest: Manifest = serde_json::from_slice(&data).map_err(|e| e.to_string())?;
    let mut reverted = 0usize;
    let mut errors: Vec<String> = Vec::new();
    for (index, entry) in manifest.entries.iter().enumerate() {
        if let Some(indices) = indices {
            if !indices.contains(&index) {
                continue;
            }
        }
        match enrich::revert_entry(entry) {
            Ok(()) => reverted += 1,
            Err(e) => errors.push(e),
        }
    }
    let failed = errors.len();
    Ok(RevertResult {
        reverted,
        failed,
        errors,
    })
}

pub fn parse_name(name: &str, path: Option<&str>) -> NameParse {
    let parsed = parse_file_stem(name);
    let current_cover = path.and_then(|p| {
        tagwrite::read_cover(Path::new(p)).map(|(bytes, mime)| data_url(&bytes, &mime))
    });
    NameParse {
        artist: parsed.artist.clone(),
        title: parsed.title.clone(),
        display: parsed.display_name(),
        track: parsed.track,
        version: parsed.version.clone(),
        featured: parsed.featured.clone(),
        dropped: parsed.dropped.clone(),
        confidence: parsed.confidence,
        alternatives: parsed
            .alternatives
            .iter()
            .map(|alt| match alt.artist.as_deref() {
                Some(artist) => format!("{artist} - {} ({})", alt.title, alt.score),
                None => format!("{} ({})", alt.title, alt.score),
            })
            .collect(),
        current_cover,
    }
}

fn data_url(bytes: &[u8], mime: &str) -> String {
    use base64::Engine;
    let encoded = base64::engine::general_purpose::STANDARD.encode(bytes);
    format!("data:{mime};base64,{encoded}")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_name_roundtrips_real_track_shape() {
        let parsed = parse_name("08 Cráneo - Fly Chill (Prod. Rels Beats)", None);
        assert!(parsed.current_cover.is_none());
        assert_eq!(parsed.artist.as_deref(), Some("Cráneo"));
        assert_eq!(parsed.title, "Fly Chill");
        assert_eq!(parsed.display, "Cráneo - Fly Chill");
        assert_eq!(parsed.track, Some(8));
    }
}
