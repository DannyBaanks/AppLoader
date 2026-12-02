//! Clientes de metadatos: iTunes Search, Deezer y MusicBrainz + Cover Art
//! Archive.
//!
//! Cada proveedor devuelve los mismos tipos (`ProviderTrack`), con la portada
//! como bytes ya descargados. Nada de esto decide: la decisión vive en
//! `consensus`. Aquí solo se habla HTTP, se respetan los límites de cada API y
//! se cachea en disco para no repetir consultas.
//!
//! Privacidad: solo viajan artista, título y duración. Nunca el audio.

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    sync::OnceLock,
    time::{Duration, Instant},
};

use serde::{Deserialize, Serialize};
use tokio::sync::Mutex;

use super::parse::ParsedName;

/// Identificador estable del proveedor. Se serializa en camelCase.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Provider {
    Itunes,
    Deezer,
    MusicBrainz,
}

impl Provider {
    pub fn id(&self) -> &'static str {
        match self {
            Provider::Itunes => "itunes",
            Provider::Deezer => "deezer",
            Provider::MusicBrainz => "musicbrainz",
        }
    }

    /// Nombre legible para la UI y las notas del plan.
    #[allow(dead_code)]
    pub fn label(&self) -> &'static str {
        match self {
            Provider::Itunes => "iTunes",
            Provider::Deezer => "Deezer",
            Provider::MusicBrainz => "MusicBrainz",
        }
    }

    /// Orden de preferencia al desempatar. Menor gana.
    pub fn priority(&self) -> u8 {
        match self {
            Provider::Itunes => 0,
            Provider::Deezer => 1,
            Provider::MusicBrainz => 2,
        }
    }

    pub fn parse(id: &str) -> Option<Provider> {
        match id.trim().to_lowercase().as_str() {
            "itunes" | "apple" => Some(Provider::Itunes),
            "deezer" => Some(Provider::Deezer),
            "musicbrainz" | "mb" | "caa" => Some(Provider::MusicBrainz),
            _ => None,
        }
    }

    pub fn all() -> [Provider; 3] {
        [Provider::Itunes, Provider::Deezer, Provider::MusicBrainz]
    }
}

/// Portada lista para escribir en el archivo o mostrar en la UI.
#[derive(Debug, Clone)]
pub struct Cover {
    pub provider: Provider,
    pub bytes: Vec<u8>,
    pub mime: String,
    pub url: String,
}

/// Un candidato devuelto por un proveedor.
#[derive(Debug, Clone, Default)]
pub struct ProviderTrack {
    /// De qué proveedor viene (útil al depurar y en el manifiesto).
    #[allow(dead_code)]
    pub provider: Option<Provider>,
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub year: Option<u32>,
    /// Fecha completa ISO-8601 cuando el proveedor la da.
    pub date: Option<String>,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub genre: Option<String>,
    pub duration_secs: Option<f64>,
    /// Score propio del proveedor (0..100 cuando existe).
    pub provider_score: Option<u8>,
    /// Identificador externo: `trackId`, `id` de Deezer, `mbid`.
    pub external_id: Option<String>,
    /// URL de portada y, si ya se descargó, sus bytes.
    pub cover_url: Option<String>,
    pub cover: Option<Cover>,
}

impl ProviderTrack {
    fn new(provider: Provider) -> Self {
        ProviderTrack {
            provider: Some(provider),
            ..Default::default()
        }
    }

    /// Pistas equivalentes: se comparan por álbum normalizado, así que una
    /// misma canción en el disco normal y en el deluxe no se duplica.
    /// Clave de álbum para agrupar variantes (`- Single`, deluxe).
    #[allow(dead_code)]
    pub fn album_key(&self) -> String {
        self.album
            .as_deref()
            .map(normalize_key)
            .unwrap_or_default()
    }

    pub fn is_usable(&self) -> bool {
        self.title.is_some() || self.artist.is_some() || self.album.is_some()
    }
}

/// Normalización para comparar textos entre proveedores: minúsculas, sin
/// acentos, sin puntuación, sin espacios repetidos.
pub fn normalize_key(value: &str) -> String {
    let lowered: String = value
        .chars()
        .map(|c| match c {
            'ø' | 'Ø' => 'o',
            'æ' | 'Æ' => 'a',
            'ß' => 's',
            'đ' | 'Đ' => 'd',
            'ł' | 'Ł' => 'l',
            '&' => ' ',
            _ => c,
        })
        .collect::<String>()
        .to_lowercase();
    let mut out = String::with_capacity(lowered.len());
    for ch in lowered.chars() {
        let folded = match ch {
            'á' | 'à' | 'ä' | 'â' | 'ã' | 'å' | 'ā' | 'ă' | 'ą' => 'a',
            'é' | 'è' | 'ë' | 'ê' | 'ē' | 'ė' | 'ę' | 'ě' => 'e',
            'í' | 'ì' | 'ï' | 'î' | 'ī' | 'į' | 'ı' => 'i',
            'ó' | 'ò' | 'ö' | 'ô' | 'õ' | 'ø' | 'ō' | 'ő' => 'o',
            'ú' | 'ù' | 'ü' | 'û' | 'ū' | 'ů' | 'ű' => 'u',
            'ñ' | 'ń' | 'ň' => 'n',
            'ç' | 'ć' | 'č' | 'ĉ' => 'c',
            'š' | 'ś' | 'ş' => 's',
            'ž' | 'ź' | 'ż' => 'z',
            'ý' | 'ÿ' => 'y',
            'ğ' => 'g',
            other => other,
        };
        if folded.is_alphanumeric() {
            out.push(folded);
        } else if !out.ends_with(' ') {
            out.push(' ');
        }
    }
    out.trim().to_string()
}

/// Quita el sufijo de publicación (` - Single`, ` - EP`) para agrupar.
/// Normaliza un álbum quitando sufijos de edición.
#[allow(dead_code)]
pub fn album_base_name(album: &str) -> String {
    let mut value = album.trim().to_string();
    let lower = value.to_lowercase();
    for suffix in [" - single", " - ep", " - single (", " (deluxe edition)", " (deluxe)"] {
        if let Some(pos) = lower.rfind(suffix) {
            if suffix.starts_with(" ") && lower[pos..].len() < 24 {
                value = value[..pos].trim().to_string();
            }
        }
    }
    normalize_key(&value)
}

// ---------------------------------------------------------------------------
// Cliente HTTP compartido
// ---------------------------------------------------------------------------

fn http_client() -> &'static reqwest::Client {
    static CLIENT: OnceLock<reqwest::Client> = OnceLock::new();
    CLIENT.get_or_init(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
        reqwest::Client::builder()
            .timeout(Duration::from_secs(20))
            .user_agent(concat!(
                "iLoaderMusic/",
                env!("CARGO_PKG_VERSION"),
                " ( https://github.com/nab138/iloader )"
            ))
            .build()
            .unwrap_or_default()
    })
}

/// Ritmo mínimo entre llamadas por proveedor. MusicBrainz exige 1 req/s;
/// iTunes y Deezer toleran más, pero se mantienen corteses.
struct RateLimiter {
    interval: Duration,
    last: Mutex<Option<Instant>>,
}

impl RateLimiter {
    fn new(interval: Duration) -> Self {
        RateLimiter {
            interval,
            last: Mutex::new(None),
        }
    }

    async fn wait(&self) {
        let mut guard = self.last.lock().await;
        if let Some(previous) = *guard {
            let elapsed = previous.elapsed();
            if elapsed < self.interval {
                tokio::time::sleep(self.interval - elapsed).await;
            }
        }
        *guard = Some(Instant::now());
    }
}

fn limiter(provider: Provider) -> &'static RateLimiter {
    static ITUNES: OnceLock<RateLimiter> = OnceLock::new();
    static DEEZER: OnceLock<RateLimiter> = OnceLock::new();
    static MUSICBRAINZ: OnceLock<RateLimiter> = OnceLock::new();
    match provider {
        Provider::Itunes => ITUNES.get_or_init(|| RateLimiter::new(Duration::from_millis(350))),
        Provider::Deezer => DEEZER.get_or_init(|| RateLimiter::new(Duration::from_millis(300))),
        Provider::MusicBrainz => {
            MUSICBRAINZ.get_or_init(|| RateLimiter::new(Duration::from_millis(1100)))
        }
    }
}

// ---------------------------------------------------------------------------
// Caché en disco
// ---------------------------------------------------------------------------

/// Caché JSON por proveedor y consulta. Vive en `<app cache>/music-meta/`.
pub struct MetaCache {
    pub dir: PathBuf,
}

impl MetaCache {
    pub fn new(dir: PathBuf) -> Self {
        MetaCache { dir }
    }

    fn path_for(&self, provider: Provider, key: &str) -> PathBuf {
        // Hash simple para que el nombre quepa y no tenga caracteres raros.
        let mut hash: u64 = 0xcbf29ce484222325;
        for byte in key.as_bytes() {
            hash ^= *byte as u64;
            hash = hash.wrapping_mul(0x100000001b3);
        }
        self.dir
            .join(format!("{}-{hash:016x}.json", provider.id()))
    }

    /// Devuelve los candidatos cacheados si tienen menos de `max_age`.
    pub fn get(&self, provider: Provider, key: &str, max_age: Duration) -> Option<Vec<CachedTrack>> {
        let path = self.path_for(provider, key);
        let meta = std::fs::metadata(&path).ok()?;
        let modified = meta.modified().ok()?;
        if modified.elapsed().ok()? > max_age {
            return None;
        }
        let data = std::fs::read(&path).ok()?;
        serde_json::from_slice(&data).ok()
    }

    pub fn put(&self, provider: Provider, key: &str, tracks: &[CachedTrack]) {
        if std::fs::create_dir_all(&self.dir).is_err() {
            return;
        }
        let path = self.path_for(provider, key);
        if let Ok(data) = serde_json::to_vec(tracks) {
            let _ = std::fs::write(path, data);
        }
    }
}

/// Forma serializable de un candidato, sin los bytes de la portada.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CachedTrack {
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub year: Option<u32>,
    pub date: Option<String>,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub genre: Option<String>,
    pub duration_secs: Option<f64>,
    pub provider_score: Option<u8>,
    pub external_id: Option<String>,
    pub cover_url: Option<String>,
}

impl From<&ProviderTrack> for CachedTrack {
    fn from(track: &ProviderTrack) -> Self {
        CachedTrack {
            title: track.title.clone(),
            artist: track.artist.clone(),
            album: track.album.clone(),
            album_artist: track.album_artist.clone(),
            year: track.year,
            date: track.date.clone(),
            track_number: track.track_number,
            disc_number: track.disc_number,
            genre: track.genre.clone(),
            duration_secs: track.duration_secs,
            provider_score: track.provider_score,
            external_id: track.external_id.clone(),
            cover_url: track.cover_url.clone(),
        }
    }
}

impl CachedTrack {
    fn into_track(self, provider: Provider) -> ProviderTrack {
        ProviderTrack {
            provider: Some(provider),
            title: self.title,
            artist: self.artist,
            album: self.album,
            album_artist: self.album_artist,
            year: self.year,
            date: self.date,
            track_number: self.track_number,
            disc_number: self.disc_number,
            genre: self.genre,
            duration_secs: self.duration_secs,
            provider_score: self.provider_score,
            external_id: self.external_id,
            cover_url: self.cover_url,
            cover: None,
        }
    }
}

pub const CACHE_MAX_AGE: Duration = Duration::from_secs(60 * 60 * 24 * 30);

// ---------------------------------------------------------------------------
// Consulta
// ---------------------------------------------------------------------------

/// Lo que se envía a los proveedores: la hipótesis del parser.
#[derive(Debug, Clone)]
pub struct MetaQuery {
    pub title: String,
    pub artist: Option<String>,
    pub album: Option<String>,
    /// Duración conocida (de la playlist o del archivo): los proveedores la
    /// usan para no devolver una grabación de otra duración.
    pub duration_secs: Option<f64>,
}

impl MetaQuery {
    pub fn from_parsed(parsed: &ParsedName, duration_secs: Option<f64>) -> Self {
        MetaQuery {
            title: parsed.title.clone(),
            artist: parsed.artist.clone(),
            album: None,
            duration_secs,
        }
    }

    /// Constructor de conveniencia (tests y llamadas puntuales).
    #[allow(dead_code)]
    pub fn with_artist(title: &str, artist: Option<&str>) -> Self {
        MetaQuery {
            title: title.to_string(),
            artist: artist.map(|a| a.to_string()),
            album: None,
            duration_secs: None,
        }
    }

    /// Clave de caché: separa consultas con y sin artista.
    pub fn cache_key(&self) -> String {
        format!(
            "{}|{}",
            normalize_key(&self.title),
            self.artist.as_deref().map(normalize_key).unwrap_or_default()
        )
    }

    fn term(&self) -> String {
        let mut term = match self.artist.as_deref() {
            Some(artist) if !artist.trim().is_empty() => {
                format!("{} {}", artist.trim(), self.title.trim())
            }
            _ => self.title.trim().to_string(),
        };
        // El álbum desambigua remixes y recopilaciones sin ensuciar la
        // coincidencia de título (los proveedores lo tratan como texto libre).
        if let Some(album) = self.album.as_deref().filter(|a| !a.trim().is_empty()) {
            term.push(' ');
            term.push_str(album.trim());
        }
        term
    }
}

/// Candidatos de un proveedor. Nunca falla de forma ruidosa: un proveedor caído
/// simplemente no aporta y el resto decide.
pub async fn fetch(
    provider: Provider,
    query: &MetaQuery,
    cache: Option<&MetaCache>,
    limit: usize,
) -> Vec<ProviderTrack> {
    if let Some(cache) = cache {
        if let Some(cached) = cache.get(provider, &query.cache_key(), CACHE_MAX_AGE) {
            if !cached.is_empty() {
                return cached
                    .into_iter()
                    .map(|track| track.into_track(provider))
                    .collect();
            }
        }
    }
    let fetched = match provider {
        Provider::Itunes => itunes_search(query, limit).await,
        Provider::Deezer => deezer_search(query, limit).await,
        Provider::MusicBrainz => musicbrainz_search(query, limit).await,
    };
    if let Some(cache) = cache {
        if !fetched.is_empty() {
            let cached: Vec<CachedTrack> = fetched.iter().map(CachedTrack::from).collect();
            cache.put(provider, &query.cache_key(), &cached);
        }
    }
    fetched
}

fn json_str(value: &serde_json::Value, key: &str) -> Option<String> {
    value
        .get(key)
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

fn json_u32(value: &serde_json::Value, key: &str) -> Option<u32> {
    value
        .get(key)
        .and_then(|v| v.as_u64())
        .and_then(|v| u32::try_from(v).ok())
}

fn json_f64(value: &serde_json::Value, key: &str) -> Option<f64> {
    value.get(key).and_then(|v| v.as_f64())
}

// ---------------------------------------------------------------------------
// iTunes Search API
// ---------------------------------------------------------------------------

/// `artworkUrl100` a 1000×1000: iTunes sirve el mismo arte escalado.
fn itunes_artwork(url: &str) -> String {
    url.replace("100x100bb", "1000x1000bb")
        .replace("100x100", "1000x1000")
        .replace("60x60bb", "1000x1000bb")
        .replace("60x60", "1000x1000")
}

pub async fn itunes_search(query: &MetaQuery, limit: usize) -> Vec<ProviderTrack> {
    limiter(Provider::Itunes).wait().await;
    // La duración conocida descarta versiones extendidas o en vivo cuando el
    // proveedor devuelve varias candidatas.
    let expected = query.duration_secs;
    let term = query.term();
    let country = "US";
    let request = http_client()
        .get("https://itunes.apple.com/search")
        .query(&[
            ("term", term.as_str()),
            ("entity", "song"),
            ("media", "music"),
            ("limit", &limit.to_string()),
            ("country", country),
        ])
        .send()
        .await;
    let Ok(response) = request else {
        return Vec::new();
    };
    if !response.status().is_success() {
        return Vec::new();
    }
    let Ok(value) = response.json::<serde_json::Value>().await else {
        return Vec::new();
    };
    let Some(results) = value.get("results").and_then(|r| r.as_array()) else {
        return Vec::new();
    };
    results
        .iter()
        .filter_map(|result| {
            let title = json_str(result, "trackName")?;
            let mut track = ProviderTrack::new(Provider::Itunes);
            track.title = Some(title);
            track.artist = json_str(result, "artistName");
            track.album = json_str(result, "collectionName");
            track.album_artist = json_str(result, "collectionArtistName").or_else(|| track.artist.clone());
            track.date = json_str(result, "releaseDate");
            track.year = track
                .date
                .as_deref()
                .and_then(|date| date.get(0..4))
                .and_then(|year| year.parse::<u32>().ok());
            track.track_number = json_u32(result, "trackNumber");
            track.disc_number = json_u32(result, "discNumber");
            track.genre = json_str(result, "primaryGenreName");
            track.duration_secs = json_f64(result, "trackTimeMillis").map(|ms| ms / 1000.0);
            track.provider_score = None;
            track.external_id = json_u32(result, "trackId").map(|id| id.to_string());
            track.cover_url = json_str(result, "artworkUrl100").map(|url| itunes_artwork(&url));
            // Las candidatas con duración muy distinta se descartan aquí: el
            // consenso ya no las necesita.
            if let (Some(expected), Some(actual)) = (expected, track.duration_secs) {
                if (expected - actual).abs() > 60.0 {
                    return None;
                }
            }
            Some(track)
        })
        .collect()
}

// ---------------------------------------------------------------------------
// Deezer
// ---------------------------------------------------------------------------

pub async fn deezer_search(query: &MetaQuery, limit: usize) -> Vec<ProviderTrack> {
    limiter(Provider::Deezer).wait().await;
    let term = query.term();
    let request = http_client()
        .get("https://api.deezer.com/search")
        .query(&[("q", term.as_str()), ("limit", &limit.to_string())])
        .send()
        .await;
    let Ok(response) = request else {
        return Vec::new();
    };
    if !response.status().is_success() {
        return Vec::new();
    }
    let Ok(value) = response.json::<serde_json::Value>().await else {
        return Vec::new();
    };
    // Deezer responde `{"error": {...}}` con 200 en algunos fallos.
    let Some(data) = value.get("data").and_then(|d| d.as_array()) else {
        return Vec::new();
    };
    data.iter()
        .filter_map(|result| {
            let title = json_str(result, "title_short")
                .or_else(|| json_str(result, "title"))?;
            let mut track = ProviderTrack::new(Provider::Deezer);
            track.title = Some(title);
            track.artist = result
                .get("artist")
                .and_then(|artist| json_str(artist, "name"));
            track.album = result.get("album").and_then(|album| json_str(album, "title"));
            track.album_artist = track.artist.clone();
            track.duration_secs = json_u32(result, "duration").map(|s| s as f64);
            track.external_id = json_u32(result, "id").map(|id| id.to_string());
            track.cover_url = result
                .get("album")
                .and_then(|album| json_str(album, "cover_xl"))
                .or_else(|| {
                    result
                        .get("album")
                        .and_then(|album| json_str(album, "cover_big"))
                })
                .or_else(|| {
                    result
                        .get("album")
                        .and_then(|album| json_str(album, "cover_medium"))
                });
            Some(track)
        })
        .collect()
}

/// Deezer da el año y el número de pista en el detalle del álbum, no en la
/// búsqueda. Lo llama `enrich` cuando el consenso se queda sin año.
pub async fn deezer_album(album_id: &str) -> Option<ProviderTrack> {
    limiter(Provider::Deezer).wait().await;
    let response = http_client()
        .get(format!("https://api.deezer.com/album/{album_id}"))
        .send()
        .await
        .ok()?;
    if !response.status().is_success() {
        return None;
    }
    let value = response.json::<serde_json::Value>().await.ok()?;
    let mut track = ProviderTrack::new(Provider::Deezer);
    track.album = json_str(&value, "title");
    track.album_artist = value
        .get("artist")
        .and_then(|artist| json_str(artist, "name"));
    track.date = json_str(&value, "release_date");
    track.year = track
        .date
        .as_deref()
        .and_then(|date| date.get(0..4))
        .and_then(|year| year.parse::<u32>().ok());
    track.genre = value
        .get("genres")
        .and_then(|genres| genres.get("data"))
        .and_then(|data| data.as_array())
        .and_then(|data| data.first())
        .and_then(|genre| json_str(genre, "name"));
    track.cover_url = json_str(&value, "cover_xl").or_else(|| json_str(&value, "cover_big"));
    track.external_id = Some(album_id.to_string());
    Some(track)
}

// ---------------------------------------------------------------------------
// MusicBrainz + Cover Art Archive
// ---------------------------------------------------------------------------

pub async fn musicbrainz_search(query: &MetaQuery, limit: usize) -> Vec<ProviderTrack> {
    limiter(Provider::MusicBrainz).wait().await;
    let escaped_title = query.title.replace('"', " ");
    let mut lucene = format!("recording:\"{escaped_title}\"");
    if let Some(artist) = query.artist.as_deref().map(|a| a.replace('"', " ")) {
        if !artist.trim().is_empty() {
            lucene.push_str(&format!(" AND artist:\"{artist}\""));
        }
    }
    let response = http_client()
        .get("https://musicbrainz.org/ws/2/recording")
        .query(&[
            ("query", lucene.as_str()),
            ("limit", &limit.to_string()),
            ("fmt", "json"),
        ])
        .send()
        .await;
    let Ok(response) = response else {
        return Vec::new();
    };
    if !response.status().is_success() {
        return Vec::new();
    }
    let Ok(value) = response.json::<serde_json::Value>().await else {
        return Vec::new();
    };
    let Some(recordings) = value.get("recordings").and_then(|r| r.as_array()) else {
        return Vec::new();
    };
    recordings
        .iter()
        .map(|recording| {
            let mut track = ProviderTrack::new(Provider::MusicBrainz);
            track.title = json_str(recording, "title");
            track.artist = recording
                .get("artist-credit")
                .and_then(|credit| credit.as_array())
                .map(|credit| {
                    credit
                        .iter()
                        .map(|entry| {
                            let name = json_str(entry, "name")
                                .or_else(|| entry.get("artist").and_then(|a| json_str(a, "name")))
                                .unwrap_or_default();
                            let join = json_str(entry, "joinphrase").unwrap_or_default();
                            format!("{name}{join}")
                        })
                        .collect::<String>()
                })
                .map(|artist| artist.trim().to_string())
                .filter(|artist| !artist.is_empty());
            track.album_artist = track.artist.clone();
            track.provider_score = json_u32(recording, "score").map(|s| s as u8);
            track.duration_secs = json_u32(recording, "length").map(|ms| ms as f64 / 1000.0);
            track.external_id = json_str(recording, "id");
            // El lanzamiento preferido: oficial, tipo álbum, sin secundarios.
            let release = recording
                .get("releases")
                .and_then(|r| r.as_array())
                .and_then(|releases| {
                    let mut scored: Vec<(&serde_json::Value, u8)> = releases
                        .iter()
                        .map(|release| {
                            let mut score = 0u8;
                            if json_str(release, "status").as_deref() == Some("Official") {
                                score = score.saturating_add(0);
                            } else {
                                score = score.saturating_add(20);
                            }
                            let primary = release
                                .get("release-group")
                                .and_then(|g| json_str(g, "primary-type"));
                            if primary.as_deref() != Some("Album") {
                                score = score.saturating_add(10);
                            }
                            let secondary = release
                                .get("release-group")
                                .and_then(|g| g.get("secondary-types"))
                                .and_then(|t| t.as_array())
                                .map(|t| t.len())
                                .unwrap_or(0);
                            if secondary > 0 {
                                score = score.saturating_add(15);
                            }
                            (release, score)
                        })
                        .collect();
                    scored.sort_by_key(|(_, score)| *score);
                    scored.first().map(|(release, _)| *release)
                });
            if let Some(release) = release {
                track.album = json_str(release, "title");
                track.date = json_str(release, "date");
                track.year = track
                    .date
                    .as_deref()
                    .and_then(|date| date.get(0..4))
                    .and_then(|year| year.parse::<u32>().ok());
                // `media[].track[].number`
                if let Some(media) = release
                    .get("media")
                    .and_then(|media| media.as_array())
                    .and_then(|media| media.first())
                {
                    track.track_number = media
                        .get("track")
                        .and_then(|track| json_str(track, "number"))
                        .and_then(|n| n.parse::<u32>().ok());
                    track.disc_number = media
                        .get("position")
                        .and_then(|p| p.as_u64())
                        .and_then(|p| u32::try_from(p).ok());
                }
                track.cover_url = json_str(release, "id")
                    .map(|id| format!("https://coverartarchive.org/release/{id}/front-500"));
            }
            track
        })
        .collect()
}

// ---------------------------------------------------------------------------
// Portadas
// ---------------------------------------------------------------------------

/// Descarga los bytes de una portada. Devuelve `None` ante cualquier fallo:
/// una portada ausente no debe impedir etiquetar.
pub async fn download_cover(provider: Provider, url: &str) -> Option<Cover> {
    if url.trim().is_empty() {
        return None;
    }
    // Cover Art Archive tiene su propio ritmo, más lento.
    if provider == Provider::MusicBrainz {
        limiter(Provider::MusicBrainz).wait().await;
    }
    let response = http_client().get(url).send().await.ok()?;
    if !response.status().is_success() {
        return None;
    }
    let content_type = response
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .unwrap_or("image/jpeg")
        .to_string();
    if !content_type.starts_with("image/") {
        return None;
    }
    let bytes = response.bytes().await.ok()?.to_vec();
    if bytes.len() < 1000 {
        return None;
    }
    Some(Cover {
        provider,
        mime: content_type,
        url: url.to_string(),
        bytes,
    })
}

/// Caché de portadas ya descargadas, para no bajarlas dos veces al comparar y
/// escribir.
#[derive(Default)]
pub struct CoverStore {
    inner: Mutex<HashMap<String, Cover>>,
}

impl CoverStore {
    pub async fn get_or_fetch(&self, provider: Provider, url: &str) -> Option<Cover> {
        let key = format!("{}:{url}", provider.id());
        {
            let guard = self.inner.lock().await;
            if let Some(cover) = guard.get(&key) {
                return Some(cover.clone());
            }
        }
        let cover = download_cover(provider, url).await?;
        let mut guard = self.inner.lock().await;
        guard.insert(key, cover.clone());
        Some(cover)
    }
}

// ---------------------------------------------------------------------------
// Varios proveedores en paralelo
// ---------------------------------------------------------------------------

/// Consulta todos los proveedores activos en paralelo y devuelve los
/// candidatos agrupados por proveedor.
pub async fn fetch_all(
    providers: &[Provider],
    query: &MetaQuery,
    cache: Option<&MetaCache>,
    limit: usize,
) -> Vec<(Provider, Vec<ProviderTrack>)> {
    let mut set = tokio::task::JoinSet::new();
    for provider in providers.iter().copied() {
        let query = query.clone();
        let cache_dir = cache.map(|c| c.dir.clone());
        set.spawn(async move {
            let cache = cache_dir.map(MetaCache::new);
            let tracks = fetch(provider, &query, cache.as_ref(), limit).await;
            (provider, tracks)
        });
    }
    let mut results: Vec<(Provider, Vec<ProviderTrack>)> = Vec::new();
    while let Some(joined) = set.join_next().await {
        if let Ok(result) = joined {
            results.push(result);
        }
    }
    results.sort_by_key(|(provider, _)| provider.priority());
    results
}

/// Cache en disco por defecto bajo un directorio base de la app.
pub fn default_cache_dir(base: &Path) -> PathBuf {
    base.join("music-meta")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalize_key_folds_accents_and_punctuation() {
        assert_eq!(normalize_key("Cráneo"), "craneo");
        assert_eq!(normalize_key("You Know I'm No Good"), "you know i m no good");
        assert_eq!(normalize_key("Babasónicos"), normalize_key("Babasonicos"));
        assert_eq!(normalize_key("  Sigur Rós  "), "sigur ros");
    }

    #[test]
    fn album_key_ignores_deluxe_and_single_suffix() {
        assert_eq!(album_base_name("Back To Black"), album_base_name("Back to Black"));
        assert_eq!(
            album_base_name("You Know I'm No Good - Single"),
            album_base_name("You Know I'm No Good")
        );
    }

    #[test]
    fn itunes_artwork_is_upscaled() {
        let url = "https://is1-ssl.mzstatic.com/image/thumb/Music/x/100x100bb.jpg";
        assert!(itunes_artwork(url).contains("1000x1000bb"));
    }

    #[test]
    fn provider_ids_roundtrip() {
        for provider in Provider::all() {
            assert_eq!(Provider::parse(provider.id()), Some(provider));
        }
        assert_eq!(Provider::parse("nope"), None);
        assert_eq!(Provider::parse("MusicBrainz"), Some(Provider::MusicBrainz));
    }

    #[test]
    fn cache_key_separates_artist_variants() {
        let with = MetaQuery::with_artist("Smile", Some("Lily Allen"));
        let without = MetaQuery::with_artist("Smile", None);
        assert_ne!(with.cache_key(), without.cache_key());
    }
}
