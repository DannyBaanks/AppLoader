//! Túnel directo YouTube → iPhone (sin `yt-dlp`, sin Python, sin JS runtime).
//!
//! Combina:
//! - Extractor directo InnerTube (`VISIONOS` + `visitorData` + descarga por
//!   chunks `&range=` de 1 MiB en `itag 140` AAC-LC M4A).
//! - Búsqueda y playlists públicas vía InnerTube (`/youtubei/v1/search` y
//!   `/youtubei/v1/browse`, soportando `lockupViewModel` 2026 y `playlistVideoRenderer`).
//! - YouTube OAuth2 PKCE (`127.0.0.1:42813`) + YouTube Data API v3 (`LM` Me gusta
//!   de YouTube Music, `LL` Videos que me gustan y playlists privadas/públicas),
//!   junto con el clasificador explicable (`music`/`short`/`video`) y `clean_name`
//!   portados de `iloader-music`.
//! - Escritura directa de etiquetas básicas + recorte cuadrado 1:1 de miniatura
//!   como carátula (`lofty` + `image`) para que cada `.m4a` quede listo para ISyMusic.

use std::collections::HashSet;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{Mutex as StdMutex, OnceLock};
use std::time::{Duration, Instant};

use base64::Engine;
use lofty::config::WriteOptions;
use lofty::file::TaggedFileExt;
use lofty::picture::{MimeType, Picture, PictureType};
use lofty::prelude::{Accessor, TagExt};
use lofty::probe::Probe;
use lofty::tag::Tag;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::sync::{Mutex, oneshot};
use tokio::time::timeout;

const VISIONOS_UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
const VISIONOS_CLIENT_NAME: &str = "VISIONOS";
const VISIONOS_CLIENT_NAME_ID: &str = "101";
const VISIONOS_CLIENT_VERSION: &str = "1.02";
const WEB_CLIENT_VERSION: &str = "2.20261101.00.00";
const CHUNK_SIZE_BYTES: u64 = 1024 * 1024; // 1 MiB (&range= evita el throttle de YouTube)

const OAUTH_LOOPBACK_PORT: u16 = 42813;
const OAUTH_AUTHORIZE_URL: &str = "https://accounts.google.com/o/oauth2/v2/auth";
const OAUTH_TOKEN_URL: &str = "https://oauth2.googleapis.com/token";
const OAUTH_REVOKE_URL: &str = "https://oauth2.googleapis.com/revoke";
const OAUTH_SCOPE: &str = "https://www.googleapis.com/auth/youtube.readonly";
const YT_API_BASE: &str = "https://www.googleapis.com/youtube/v3";

const YT_UNAVAILABLE_TITLES: [&str; 4] = [
    "[Private video]",
    "[Deleted video]",
    "Private video",
    "Deleted video",
];

const MUSIC_TOPICS: &[&str] = &[
    "Music",
    "Pop_music",
    "Rock_music",
    "Hip_hop_music",
    "Electronic_music",
    "Rhythm_and_blues",
    "Soul_music",
    "Jazz",
    "Classical_music",
    "Country_music",
    "Reggae",
    "Music_of_Latin_America",
    "Music_of_Asia",
    "Music_of_Africa",
    "Christian_music",
    "Independent_music",
    "Heavy_metal",
    "Blues",
    "Folk_music",
    "Funk",
    "Disco",
    "House_music",
    "Techno",
    "Soundtrack",
    "Opera",
    "Singing",
    "Vocal_music",
];

// ---------------------------------------------------------------------------
// Tipos públicos serializables (JSON <-> SwiftUI)
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TrackKind {
    /// "music" | "short" | "video" | "unknown"
    pub label: String,
    pub confidence: u8,
    pub evidence: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct YtTrackEntry {
    pub id: String,
    pub title: String,
    pub clean_name: String,
    pub url: String,
    pub channel: Option<String>,
    pub duration_secs: Option<f64>,
    pub thumbnail_url: Option<String>,
    pub index: usize,
    pub available: bool,
    pub kind: TrackKind,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct YtPlaylistInfo {
    pub title: String,
    /// "video" | "playlist" | "search"
    pub kind: String,
    pub entries: Vec<YtTrackEntry>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub total: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct YtPlaylistSummary {
    pub id: String,
    pub title: String,
    pub item_count: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct YtOAuthConfig {
    pub client_id: String,
    pub client_secret: String,
    pub refresh_token: Option<String>,
}

impl YtOAuthConfig {
    fn has_credentials(&self) -> bool {
        !self.client_id.trim().is_empty() && !self.client_secret.trim().is_empty()
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct YtOAuthStatus {
    pub has_config: bool,
    pub connected: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct YtOAuthLoginStart {
    pub auth_url: String,
    pub redirect_uri: String,
    pub state: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct YtDownloadResult {
    pub video_id: String,
    pub title: String,
    pub channel: Option<String>,
    pub clean_name: String,
    pub duration_secs: Option<f64>,
    pub thumbnail_url: Option<String>,
    pub mime_type: String,
    pub itag: u32,
    pub bytes_downloaded: u64,
    pub dest_path: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct YtBasicTagResult {
    pub tagged: bool,
    pub cover_embedded: bool,
    pub title: String,
    pub artist: Option<String>,
}

// ---------------------------------------------------------------------------
// Estado compartido (HTTP client, visitorData cache, OAuth token & login)
// ---------------------------------------------------------------------------

struct PendingOAuthLogin {
    verifier: String,
    redirect_uri: String,
    code_rx: oneshot::Receiver<Result<String, String>>,
    cancel_tx: Option<oneshot::Sender<()>>,
}

struct YtSharedState {
    visitor_data: Mutex<Option<(String, Instant)>>,
    access_token: StdMutex<Option<(String, Instant)>>,
    pending_login: Mutex<Option<PendingOAuthLogin>>,
}

impl YtSharedState {
    fn shared() -> &'static Self {
        static STATE: OnceLock<YtSharedState> = OnceLock::new();
        STATE.get_or_init(|| YtSharedState {
            visitor_data: Mutex::new(None),
            access_token: StdMutex::new(None),
            pending_login: Mutex::new(None),
        })
    }
}

fn yt_http_client() -> &'static reqwest::Client {
    static CLIENT: OnceLock<reqwest::Client> = OnceLock::new();
    CLIENT.get_or_init(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
        reqwest::Client::builder()
            .http1_only()
            .timeout(Duration::from_secs(45))
            .user_agent(VISIONOS_UA)
            .build()
            .unwrap_or_default()
    })
}

fn fmt_reqwest_err(e: &reqwest::Error) -> String {
    let mut msg = e.to_string();
    let mut src = std::error::Error::source(e);
    while let Some(cause) = src {
        msg.push_str(" -> ");
        msg.push_str(&cause.to_string());
        src = cause.source();
    }
    msg
}

// ---------------------------------------------------------------------------
// Utilidades: random hex, PKCE, urlencode, URL parser, clean_name, classifier
// ---------------------------------------------------------------------------

fn random_hex(bytes_len: usize) -> String {
    let mut buf = vec![0u8; bytes_len];
    let mut filled = false;
    #[cfg(unix)]
    if let Ok(mut f) = std::fs::File::open("/dev/urandom") {
        use std::io::Read;
        if f.read_exact(&mut buf).is_ok() {
            filled = true;
        }
    }
    if !filled {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let seed = format!("{now}-{}-{bytes_len}", std::process::id());
        let mut h = Sha256::digest(seed.as_bytes()).to_vec();
        for (i, slot) in buf.iter_mut().enumerate() {
            if i >= h.len() {
                h = Sha256::digest(&h).to_vec();
            }
            *slot = h[i % h.len()];
        }
    }
    buf.iter().map(|b| format!("{b:02x}")).collect()
}

fn pkce_pair() -> (String, String) {
    let verifier = random_hex(32); // 64 hex chars
    let digest = Sha256::digest(verifier.as_bytes());
    let challenge = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(digest);
    (verifier, challenge)
}

fn percent_decode(value: &str) -> String {
    let bytes = value.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'%' if i + 2 < bytes.len() => {
                let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).unwrap_or("");
                match u8::from_str_radix(hex, 16) {
                    Ok(byte) => {
                        out.push(byte);
                        i += 3;
                    }
                    Err(_) => {
                        out.push(bytes[i]);
                        i += 1;
                    }
                }
            }
            b'+' => {
                out.push(b' ');
                i += 1;
            }
            byte => {
                out.push(byte);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).to_string()
}

fn urlencode(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for byte in value.bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(byte as char)
            }
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

fn encode_form(pairs: &[(&str, &str)]) -> String {
    pairs
        .iter()
        .map(|(k, v)| format!("{}={}", urlencode(k), urlencode(v)))
        .collect::<Vec<_>>()
        .join("&")
}

pub fn is_youtube_id(value: &str) -> bool {
    value.len() == 11
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum YtInputKind {
    Video(String),
    Playlist(String),
    Search(String),
}

fn query_param(url: &str, key: &str) -> Option<String> {
    let (_, query_and_frag) = url.split_once('?')?;
    let query = query_and_frag.split('#').next().unwrap_or(query_and_frag);
    for pair in query.split('&') {
        if let Some((k, v)) = pair.split_once('=') {
            if k == key && !v.is_empty() {
                return Some(percent_decode(v));
            }
        }
    }
    None
}

/// Clasifica lo que pegó o escribió el usuario: video, playlist o búsqueda libre.
pub fn parse_youtube_input(raw: &str) -> YtInputKind {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return YtInputKind::Search(String::new());
    }
    if is_youtube_id(trimmed) && !trimmed.contains(' ') {
        return YtInputKind::Video(trimmed.to_string());
    }
    if matches!(trimmed, "LM" | "LL")
        || ((trimmed.starts_with("PL")
            || trimmed.starts_with("OLAK5uy_")
            || trimmed.starts_with("RDCLAK5"))
            && !trimmed.contains(' ')
            && trimmed.len() >= 12)
    {
        return YtInputKind::Playlist(trimmed.to_string());
    }

    let lower = trimmed.to_lowercase();
    let looks_like_yt = lower.contains("youtube.com/")
        || lower.contains("youtu.be/")
        || lower.contains("music.youtube.com/");
    if looks_like_yt {
        let list_id = query_param(trimmed, "list");
        let vid_id = query_param(trimmed, "v");

        // /playlist?list=... siempre es playlist
        if lower.contains("/playlist") {
            if let Some(lid) = list_id {
                return YtInputKind::Playlist(lid);
            }
        }
        // youtu.be/<id>
        if let Some(pos) = lower.find("youtu.be/") {
            let after = &trimmed[pos + "youtu.be/".len()..];
            let seg = after.split(&['?', '/', '&', '#'][..]).next().unwrap_or("");
            if is_youtube_id(seg) {
                if let Some(lid) = list_id {
                    if lid.starts_with("PL") || lid.starts_with("OLAK5uy_") {
                        return YtInputKind::Playlist(lid);
                    }
                }
                return YtInputKind::Video(seg.to_string());
            }
        }
        // /shorts/<id> o /live/<id> o /embed/<id>
        for marker in ["/shorts/", "/live/", "/embed/"] {
            if let Some(pos) = lower.find(marker) {
                let after = &trimmed[pos + marker.len()..];
                let seg = after.split(&['?', '/', '&', '#'][..]).next().unwrap_or("");
                if is_youtube_id(seg) {
                    return YtInputKind::Video(seg.to_string());
                }
            }
        }
        // watch?v=...&list=...
        if let Some(lid) = list_id.as_ref() {
            if vid_id.is_none() || lid.starts_with("PL") || lid.starts_with("OLAK5uy_") {
                return YtInputKind::Playlist(lid.clone());
            }
        }
        if let Some(vid) = vid_id {
            if is_youtube_id(&vid) {
                return YtInputKind::Video(vid);
            }
        }
    }

    YtInputKind::Search(trimmed.to_string())
}

// ---------------------------------------------------------------------------
// Limpieza de nombres (portado de iloader-music/src-tauri/src/music.rs)
// ---------------------------------------------------------------------------

fn collapse_ws(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut prev_ws = true;
    for ch in input.chars() {
        if ch.is_whitespace() {
            if !prev_ws {
                out.push(' ');
                prev_ws = true;
            }
        } else {
            out.push(ch);
            prev_ws = false;
        }
    }
    if out.ends_with(' ') {
        out.pop();
    }
    out
}

fn is_junk_content(content: &str) -> bool {
    let lower = content.trim().to_lowercase();
    if lower.is_empty() {
        return true;
    }
    const JUNK: &[&str] = &[
        "official video",
        "official music video",
        "official audio",
        "official lyric video",
        "official visualizer",
        "official mv",
        "music video",
        "lyric video",
        "lyrics",
        "letra",
        "video oficial",
        "audio oficial",
        "visualizer",
        "hd",
        "4k",
        "hq",
        "audio",
        "explicit",
        "clean",
        "mv",
        "m/v",
    ];
    JUNK.iter().any(|k| lower == *k || lower.contains(k))
}

fn strip_junk_brackets(input: &str, open: char, close: char) -> String {
    let mut out = String::with_capacity(input.len());
    let mut chars = input.chars().peekable();
    while let Some(ch) = chars.next() {
        if ch == open {
            let mut inner = String::new();
            let mut closed = false;
            for c in chars.by_ref() {
                if c == close {
                    closed = true;
                    break;
                }
                inner.push(c);
            }
            if closed && is_junk_content(&inner) {
                continue;
            }
            out.push(open);
            out.push_str(&inner);
            if closed {
                out.push(close);
            }
        } else {
            out.push(ch);
        }
    }
    out
}

fn channel_artist(channel: &str) -> Option<String> {
    let mut c = channel.trim();
    if c.is_empty() {
        return None;
    }
    if let Some(stripped) = c.strip_suffix(" - Topic") {
        c = stripped.trim();
    } else if let Some(stripped) = c.strip_suffix("- Topic") {
        c = stripped.trim();
    }
    if let Some(stripped) = c.strip_suffix("VEVO") {
        if !stripped.is_empty() {
            c = stripped.trim();
        }
    }
    if c.is_empty() {
        None
    } else {
        Some(c.to_string())
    }
}

pub fn sanitize_filename(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|c| match c {
            '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' | '\0' => ' ',
            c if c.is_control() => ' ',
            other => other,
        })
        .collect();
    let collapsed = collapse_ws(&cleaned);
    let trimmed = collapsed.trim_matches(|c: char| c == '.' || c == ' ');
    let truncated: String = trimmed.chars().take(120).collect();
    if truncated.is_empty() {
        "track".to_string()
    } else {
        truncated.trim().to_string()
    }
}

/// Genera un nombre limpio `Artista - Título` a partir del título y canal de YouTube.
pub fn clean_name(title: &str, channel: Option<&str>) -> String {
    let mut s = strip_junk_brackets(title, '(', ')');
    s = strip_junk_brackets(&s, '[', ']');
    s = strip_junk_brackets(&s, '【', '】');
    s = collapse_ws(&s);

    let has_separator = s.contains(" - ") || s.contains(" – ") || s.contains(" — ");
    let combined = if has_separator {
        s
    } else if let Some(artist) = channel.and_then(channel_artist) {
        if s.to_lowercase().starts_with(&artist.to_lowercase()) {
            s
        } else {
            format!("{artist} - {s}")
        }
    } else {
        s
    };
    sanitize_filename(&combined)
}

// ---------------------------------------------------------------------------
// Clasificador explicable (portado 1:1 de iloader-music)
// ---------------------------------------------------------------------------

struct TrackFacts<'a> {
    title: &'a str,
    channel: Option<&'a str>,
    category_id: Option<&'a str>,
    topics: &'a [String],
    duration_secs: Option<u64>,
}

fn classify_track(facts: &TrackFacts<'_>) -> TrackKind {
    let mut score: i32 = 0;
    let mut evidence: Vec<String> = Vec::new();

    let channel = facts.channel.unwrap_or("").trim();
    if channel.ends_with("- Topic") {
        score += 5;
        evidence.push("Canal de sello (- Topic)".into());
    }

    let has_music_topic = facts
        .topics
        .iter()
        .any(|topic| MUSIC_TOPICS.contains(&topic.as_str()));
    if has_music_topic {
        score += 4;
        evidence.push("Tema musical en YouTube".into());
    }

    match facts.category_id {
        Some("10") => {
            score += 3;
            evidence.push("Categoría Música".into());
        }
        Some(other) if !other.is_empty() => {
            if has_music_topic {
                evidence.push(format!("Categoría {other} (corregida por el tema)"));
            } else {
                score -= 3;
                evidence.push(format!("Categoría no musical ({other})"));
            }
        }
        _ => {}
    }

    match facts.duration_secs {
        Some(secs) if secs <= 60 => {
            score -= 6;
            evidence.push(format!("Dura {secs}s (clip)"));
        }
        Some(secs) if secs < 90 => {
            score -= 4;
            evidence.push(format!("Dura {secs}s"));
        }
        Some(secs) if secs >= 1200 => {
            score -= 1;
            evidence.push("Más de 20 min".into());
        }
        _ => {}
    }

    let title = facts.title.to_lowercase();
    if title.contains("#shorts") || title.contains(" shorts") {
        score -= 4;
        evidence.push("Marcado como Short".into());
    }
    if title.contains("official audio")
        || title.contains("official video")
        || title.contains("official music video")
        || title.contains("lyric video")
        || title.contains("visualizer")
    {
        score += 1;
        evidence.push("Marcador oficial de música".into());
    }

    let (label, confidence) = if score >= 2 {
        ("music", 70 + ((score - 2) * 4).min(29) as u8)
    } else if let Some(secs) = facts.duration_secs {
        if secs < 90 {
            ("short", 70 + ((-score).max(0) * 4).min(29) as u8)
        } else if score <= -2 {
            ("video", 65 + ((-score - 2) * 4).min(29) as u8)
        } else {
            ("unknown", 50)
        }
    } else if score <= -2 {
        ("video", 65)
    } else {
        ("unknown", 50)
    };

    if evidence.is_empty() {
        evidence.push("Sin señales claras".into());
    }
    TrackKind {
        label: label.into(),
        confidence,
        evidence,
    }
}

fn parse_iso_duration(value: &str) -> Option<u64> {
    let rest = value.strip_prefix('P')?;
    let (days_part, time_part) = match rest.split_once('T') {
        Some((days, time)) => (days, time),
        None => (rest, ""),
    };
    let mut secs: u64 = 0;
    if let Some(days) = days_part.strip_suffix('D') {
        secs += days.parse::<u64>().ok()? * 86_400;
    }
    let mut tail = time_part;
    let take = |suffix: char, mult: u64, tail: &mut &str| -> u64 {
        if let Some(pos) = tail.find(suffix) {
            let digits: String = tail[..pos]
                .chars()
                .rev()
                .take_while(|c| c.is_ascii_digit())
                .collect::<Vec<_>>()
                .into_iter()
                .rev()
                .collect();
            let value = digits.parse::<u64>().unwrap_or(0);
            *tail = &tail[pos + 1..];
            value * mult
        } else {
            0
        }
    };
    secs += take('H', 3600, &mut tail);
    secs += take('M', 60, &mut tail);
    secs += take('S', 1, &mut tail);
    (secs > 0).then_some(secs)
}

fn parse_clock_duration(text: &str) -> Option<f64> {
    let parts: Vec<&str> = text.trim().split(':').collect();
    if parts.is_empty() || parts.len() > 3 {
        return None;
    }
    let mut total: u64 = 0;
    for part in parts {
        let v = part.trim().parse::<u64>().ok()?;
        total = total * 60 + v;
    }
    Some(total as f64)
}

// ---------------------------------------------------------------------------
// InnerTube: visitorData + player (VISIONOS) + search + public playlists
// ---------------------------------------------------------------------------

async fn get_visitor_data(_video_id: &str, force_refresh: bool) -> Result<String, String> {
    let state = YtSharedState::shared();
    if !force_refresh {
        let guard = state.visitor_data.lock().await;
        if let Some((ref vd, ts)) = *guard {
            if ts.elapsed() < Duration::from_secs(25 * 60) {
                return Ok(vd.clone());
            }
        }
    }

    let body = serde_json::json!({
        "context": {
            "client": {
                "clientName": "WEB",
                "clientVersion": WEB_CLIENT_VERSION,
                "hl": "en",
                "gl": "US"
            }
        }
    });
    let resp = yt_http_client()
        .post("https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false")
        .header("User-Agent", VISIONOS_UA)
        .json(&body)
        .send()
        .await
        .map_err(|e| format!("Error obteniendo visitor_id de YouTube: {}", fmt_reqwest_err(&e)))?;
    if !resp.status().is_success() {
        return Err(format!("YouTube visitor_id devolvió HTTP {}", resp.status()));
    }
    let val: serde_json::Value = resp
        .json()
        .await
        .map_err(|e| format!("JSON inválido en visitor_id: {e}"))?;
    let vd = val
        .pointer("/responseContext/visitorData")
        .and_then(|v| v.as_str())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "YouTube visitor_id no incluyó visitorData".to_string())?
        .to_string();

    let mut guard = state.visitor_data.lock().await;
    *guard = Some((vd.clone(), Instant::now()));
    Ok(vd)
}

async fn innertube_player_visionos(
    video_id: &str,
    visitor_data: &str,
) -> Result<serde_json::Value, String> {
    let body = serde_json::json!({
        "videoId": video_id,
        "context": {
            "client": {
                "clientName": VISIONOS_CLIENT_NAME,
                "clientVersion": VISIONOS_CLIENT_VERSION,
                "deviceMake": "Apple",
                "deviceModel": "RealityDevice17,1",
                "hl": "en",
                "osName": "visionOS",
                "osVersion": "26.5.23O471",
                "userAgent": VISIONOS_UA,
                "visitorData": visitor_data
            }
        },
        "contentCheckOk": true,
        "racyCheckOk": true
    });

    let resp = yt_http_client()
        .post("https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
        .header("User-Agent", VISIONOS_UA)
        .header("X-YouTube-Client-Name", VISIONOS_CLIENT_NAME_ID)
        .header("X-YouTube-Client-Version", VISIONOS_CLIENT_VERSION)
        .header("X-Goog-Visitor-Id", visitor_data)
        .header("Origin", "https://www.youtube.com")
        .json(&body)
        .send()
        .await
        .map_err(|e| format!("Error llamando a InnerTube player: {}", fmt_reqwest_err(&e)))?;

    if !resp.status().is_success() {
        return Err(format!("InnerTube player devolvió HTTP {}", resp.status()));
    }
    resp.json::<serde_json::Value>()
        .await
        .map_err(|e| format!("JSON inválido de InnerTube player: {e}"))
}

fn best_thumbnail_from_details(details: &serde_json::Value, video_id: &str) -> String {
    if let Some(arr) = details.pointer("/thumbnail/thumbnails").and_then(|v| v.as_array()) {
        if let Some(best) = arr
            .iter()
            .filter_map(|t| {
                let url = t.get("url")?.as_str()?;
                let w = t.get("width").and_then(|x| x.as_u64()).unwrap_or(0);
                Some((w, url))
            })
            .max_by_key(|(w, _)| *w)
        {
            return best.1.to_string();
        }
    }
    format!("https://i.ytimg.com/vi/{video_id}/hqdefault.jpg")
}

/// Descarga el audio M4A directo de YouTube en chunks de 1 MiB (`&range=`) sin `yt-dlp`.
pub async fn download_youtube_audio(
    video_id: &str,
    dest_path: &Path,
    progress_cb: Option<&(dyn Fn(f32, &str) + Send + Sync)>,
) -> Result<YtDownloadResult, String> {
    if !is_youtube_id(video_id) {
        return Err(format!("ID de YouTube inválido: {video_id}"));
    }

    if let Some(cb) = progress_cb {
        cb(0.03, "Resolviendo stream de YouTube…");
    }

    let mut visitor = get_visitor_data(video_id, false).await?;
    let mut player = innertube_player_visionos(video_id, &visitor).await?;

    let status = player
        .pointer("/playabilityStatus/status")
        .and_then(|v| v.as_str())
        .unwrap_or("UNKNOWN");
    if status != "OK" {
        // Reintentar una vez refrescando visitorData
        visitor = get_visitor_data(video_id, true).await?;
        player = innertube_player_visionos(video_id, &visitor).await?;
    }

    let status = player
        .pointer("/playabilityStatus/status")
        .and_then(|v| v.as_str())
        .unwrap_or("UNKNOWN");
    if status != "OK" {
        let reason = player
            .pointer("/playabilityStatus/reason")
            .and_then(|v| v.as_str())
            .unwrap_or("Video no reproducible o restringido");
        return Err(format!("YouTube ({status}): {reason}"));
    }

    let details = player.get("videoDetails").cloned().unwrap_or_default();
    let title = details
        .get("title")
        .and_then(|v| v.as_str())
        .unwrap_or(video_id)
        .to_string();
    let channel = details
        .get("author")
        .and_then(|v| v.as_str())
        .map(String::from);
    let duration_secs = details
        .get("lengthSeconds")
        .and_then(|v| v.as_str())
        .and_then(|s| s.parse::<f64>().ok());
    let thumbnail_url = Some(best_thumbnail_from_details(&details, video_id));
    let clean = clean_name(&title, channel.as_deref());

    let formats = player
        .pointer("/streamingData/adaptiveFormats")
        .and_then(|v| v.as_array())
        .ok_or_else(|| "YouTube no devolvió adaptiveFormats de audio".to_string())?;

    // Preferir itag 140 (audio/mp4 AAC-LC 128kbps), luego cualquier audio/mp4 con mayor bitrate,
    // y como último recurso cualquier audio/* con URL directa.
    let mut candidates: Vec<(i32, u64, u32, String, String, u64)> = Vec::new();
    for f in formats {
        let Some(url) = f.get("url").and_then(|v| v.as_str()) else {
            continue;
        };
        let mime = f
            .get("mimeType")
            .and_then(|v| v.as_str())
            .unwrap_or("");
        if !mime.starts_with("audio/") {
            continue;
        }
        let itag = f.get("itag").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
        let bitrate = f.get("bitrate").and_then(|v| v.as_u64()).unwrap_or(0);
        let content_length = f
            .get("contentLength")
            .and_then(|v| v.as_str())
            .and_then(|s| s.parse::<u64>().ok())
            .or_else(|| f.get("contentLength").and_then(|v| v.as_u64()))
            .unwrap_or(0);
        let rank = if itag == 140 {
            300
        } else if mime.starts_with("audio/mp4") {
            200
        } else {
            100
        };
        candidates.push((
            rank,
            bitrate,
            itag,
            mime.to_string(),
            url.to_string(),
            content_length,
        ));
    }

    candidates.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| b.1.cmp(&a.1)));
    let (_, _, itag, mime_type, stream_url, content_length) = candidates
        .into_iter()
        .next()
        .ok_or_else(|| "No se encontró un stream de audio directo descargable".to_string())?;

    if let Some(parent) = dest_path.parent() {
        std::fs::create_dir_all(parent)
            .map_err(|e| format!("No se pudo crear carpeta destino: {e}"))?;
    }

    let part_path = PathBuf::from(format!("{}.part", dest_path.display()));
    let mut out_file = std::fs::File::create(&part_path)
        .map_err(|e| format!("No se pudo crear archivo temporal: {e}"))?;

    let mut total_written: u64 = 0;

    if content_length > 0 {
        let mut start: u64 = 0;
        while start < content_length {
            let end = (start + CHUNK_SIZE_BYTES - 1).min(content_length - 1);
            let chunk_url = format!("{stream_url}&range={start}-{end}");

            let mut last_err = String::new();
            let mut chunk_bytes: Option<Vec<u8>> = None;
            for attempt in 0..3 {
                let res = yt_http_client()
                    .get(&chunk_url)
                    .header("User-Agent", VISIONOS_UA)
                    .send()
                    .await;
                match res {
                    Ok(resp) if resp.status().is_success() => match resp.bytes().await {
                        Ok(b) if !b.is_empty() => {
                            chunk_bytes = Some(b.to_vec());
                            break;
                        }
                        Ok(_) => last_err = "Chunk vacío de YouTube".into(),
                        Err(e) => last_err = format!("Error leyendo chunk: {e}"),
                    },
                    Ok(resp) => last_err = format!("HTTP {} al descargar chunk", resp.status()),
                    Err(e) => last_err = format!("Error de red en chunk: {}", fmt_reqwest_err(&e)),
                }
                if attempt < 2 {
                    tokio::time::sleep(Duration::from_millis(350 * (attempt as u64 + 1))).await;
                }
            }

            let bytes = match chunk_bytes {
                Some(b) => b,
                None => {
                    let _ = std::fs::remove_file(&part_path);
                    return Err(last_err);
                }
            };
            out_file
                .write_all(&bytes)
                .map_err(|e| format!("Error escribiendo audio: {e}"))?;
            total_written += bytes.len() as u64;
            start = end + 1;

            if let Some(cb) = progress_cb {
                let frac = (total_written as f32 / content_length as f32).clamp(0.0, 1.0);
                let mb_done = total_written as f64 / (1024.0 * 1024.0);
                let mb_tot = content_length as f64 / (1024.0 * 1024.0);
                cb(
                    0.05 + frac * 0.90,
                    &format!("Descargando {mb_done:.1}/{mb_tot:.1} MB…"),
                );
            }
        }
    } else {
        let resp = yt_http_client()
            .get(&stream_url)
            .header("User-Agent", VISIONOS_UA)
            .send()
            .await
            .map_err(|e| format!("Error descargando stream: {e}"))?;
        if !resp.status().is_success() {
            let _ = std::fs::remove_file(&part_path);
            return Err(format!("YouTube devolvió HTTP {}", resp.status()));
        }
        let bytes = resp
            .bytes()
            .await
            .map_err(|e| format!("Error leyendo audio: {e}"))?;
        out_file
            .write_all(&bytes)
            .map_err(|e| format!("Error escribiendo audio: {e}"))?;
        total_written = bytes.len() as u64;
    }

    out_file
        .flush()
        .map_err(|e| format!("Error cerrando archivo: {e}"))?;
    drop(out_file);

    std::fs::rename(&part_path, dest_path)
        .map_err(|e| format!("No se pudo guardar archivo final: {e}"))?;

    if let Some(cb) = progress_cb {
        cb(1.0, "Descarga completada");
    }

    Ok(YtDownloadResult {
        video_id: video_id.to_string(),
        title,
        channel,
        clean_name: clean,
        duration_secs,
        thumbnail_url,
        mime_type,
        itag,
        bytes_downloaded: total_written,
        dest_path: dest_path.to_string_lossy().to_string(),
    })
}

// ---------------------------------------------------------------------------
// Búsqueda y playlists públicas vía InnerTube (sin OAuth)
// ---------------------------------------------------------------------------

fn collect_key<'a>(value: &'a serde_json::Value, key: &str, out: &mut Vec<&'a serde_json::Value>) {
    match value {
        serde_json::Value::Object(map) => {
            if let Some(v) = map.get(key) {
                out.push(v);
            }
            for v in map.values() {
                collect_key(v, key, out);
            }
        }
        serde_json::Value::Array(arr) => {
            for v in arr {
                collect_key(v, key, out);
            }
        }
        _ => {}
    }
}

fn runs_text(val: Option<&serde_json::Value>) -> String {
    let Some(v) = val else { return String::new() };
    if let Some(s) = v.get("simpleText").and_then(|x| x.as_str()) {
        return s.to_string();
    }
    if let Some(s) = v.get("content").and_then(|x| x.as_str()) {
        return s.to_string();
    }
    if let Some(runs) = v.get("runs").and_then(|x| x.as_array()) {
        return runs
            .iter()
            .filter_map(|r| r.get("text").and_then(|t| t.as_str()))
            .collect::<String>();
    }
    String::new()
}

fn extract_lockup_entry(lockup: &serde_json::Value, idx: usize) -> Option<YtTrackEntry> {
    let id = lockup
        .get("contentId")
        .and_then(|v| v.as_str())
        .filter(|s| is_youtube_id(s))
        .or_else(|| {
            lockup
                .pointer("/rendererContext/commandContext/onTap/innertubeCommand/watchEndpoint/videoId")
                .and_then(|v| v.as_str())
                .filter(|s| is_youtube_id(s))
        })?
        .to_string();

    let meta = lockup.pointer("/metadata/lockupMetadataViewModel")?;
    let title = runs_text(meta.get("title"));
    if title.is_empty() {
        return None;
    }
    let channel = meta
        .pointer("/metadata/contentMetadataViewModel/metadataRows/0/metadataParts/0/text/content")
        .and_then(|v| v.as_str())
        .or_else(|| {
            meta.pointer("/image/decoratedAvatarViewModel/a11yLabel")
                .and_then(|v| v.as_str())
                .and_then(|s| s.strip_prefix("Ir al canal ").or_else(|| s.strip_prefix("Go to channel ")))
        })
        .map(String::from);

    let duration_secs = lockup
        .pointer("/contentImage/thumbnailViewModel/overlays/0/thumbnailBottomOverlayViewModel/badges/0/thumbnailBadgeViewModel/text")
        .and_then(|v| v.as_str())
        .and_then(parse_clock_duration);

    let thumbnail_url = lockup
        .pointer("/contentImage/thumbnailViewModel/image/sources")
        .and_then(|v| v.as_array())
        .and_then(|arr| arr.last())
        .and_then(|s| s.get("url"))
        .and_then(|u| u.as_str())
        .map(String::from)
        .or_else(|| Some(format!("https://i.ytimg.com/vi/{id}/hqdefault.jpg")));

    let kind = classify_track(&TrackFacts {
        title: &title,
        channel: channel.as_deref(),
        category_id: None,
        topics: &[],
        duration_secs: duration_secs.map(|d| d.round() as u64),
    });

    Some(YtTrackEntry {
        clean_name: clean_name(&title, channel.as_deref()),
        url: format!("https://www.youtube.com/watch?v={id}"),
        id,
        title,
        channel,
        duration_secs,
        thumbnail_url,
        index: idx,
        available: true,
        kind,
    })
}

fn extract_legacy_video_entry(v: &serde_json::Value, idx: usize) -> Option<YtTrackEntry> {
    let id = v
        .get("videoId")
        .and_then(|x| x.as_str())
        .filter(|s| is_youtube_id(s))?
        .to_string();
    let title = runs_text(v.get("title"));
    if title.is_empty() {
        return None;
    }
    let channel_raw = {
        let a = runs_text(v.get("ownerText"));
        if !a.is_empty() {
            a
        } else {
            runs_text(v.get("shortBylineText"))
        }
    };
    let channel = if channel_raw.is_empty() {
        None
    } else {
        Some(channel_raw)
    };
    let dur_text = runs_text(v.get("lengthText"));
    let duration_secs = parse_clock_duration(&dur_text);
    let thumbnail_url = v
        .pointer("/thumbnail/thumbnails")
        .and_then(|x| x.as_array())
        .and_then(|arr| arr.last())
        .and_then(|t| t.get("url"))
        .and_then(|u| u.as_str())
        .map(String::from)
        .or_else(|| Some(format!("https://i.ytimg.com/vi/{id}/hqdefault.jpg")));

    let unavailable = YT_UNAVAILABLE_TITLES.contains(&title.as_str());
    let kind = classify_track(&TrackFacts {
        title: &title,
        channel: channel.as_deref(),
        category_id: None,
        topics: &[],
        duration_secs: duration_secs.map(|d| d.round() as u64),
    });

    Some(YtTrackEntry {
        clean_name: clean_name(&title, channel.as_deref()),
        url: format!("https://www.youtube.com/watch?v={id}"),
        id,
        title,
        channel,
        duration_secs,
        thumbnail_url,
        index: idx,
        available: !unavailable,
        kind,
    })
}

pub async fn yt_search(query: &str) -> Result<YtPlaylistInfo, String> {
    let q = query.trim();
    if q.is_empty() {
        return Err("Escribe una canción, artista o enlace de YouTube".to_string());
    }
    let body = serde_json::json!({
        "query": q,
        "context": {
            "client": {
                "clientName": "WEB",
                "clientVersion": WEB_CLIENT_VERSION,
                "hl": "es",
                "gl": "MX"
            }
        }
    });
    let resp = yt_http_client()
        .post("https://www.youtube.com/youtubei/v1/search?prettyPrint=false")
        .header("User-Agent", VISIONOS_UA)
        .json(&body)
        .send()
        .await
        .map_err(|e| format!("Error buscando en YouTube: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("Búsqueda de YouTube devolvió HTTP {}", resp.status()));
    }
    let data: serde_json::Value = resp
        .json()
        .await
        .map_err(|e| format!("JSON inválido en búsqueda de YouTube: {e}"))?;

    let mut renderers = Vec::new();
    collect_key(&data, "videoRenderer", &mut renderers);
    let mut seen = HashSet::new();
    let mut entries = Vec::new();
    for r in renderers {
        if let Some(entry) = extract_legacy_video_entry(r, entries.len() + 1) {
            if seen.insert(entry.id.clone()) {
                entries.push(entry);
            }
        }
        if entries.len() >= 30 {
            break;
        }
    }

    Ok(YtPlaylistInfo {
        title: format!("Resultados: {q}"),
        kind: "search".into(),
        total: Some(entries.len() as u64),
        entries,
    })
}

pub async fn yt_browse_public_playlist(playlist_id: &str) -> Result<YtPlaylistInfo, String> {
    let browse_id = if playlist_id.starts_with("VL") {
        playlist_id.to_string()
    } else {
        format!("VL{playlist_id}")
    };
    let web_ctx = serde_json::json!({
        "client": {
            "clientName": "WEB",
            "clientVersion": WEB_CLIENT_VERSION,
            "hl": "es",
            "gl": "MX"
        }
    });

    let mut entries: Vec<YtTrackEntry> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    let mut playlist_title = format!("Playlist {playlist_id}");
    let mut continuation: Option<String> = None;

    for page in 0..5 {
        let body = if let Some(ref token) = continuation {
            serde_json::json!({
                "continuation": token,
                "context": web_ctx
            })
        } else {
            serde_json::json!({
                "browseId": browse_id,
                "context": web_ctx
            })
        };

        let resp = yt_http_client()
            .post("https://www.youtube.com/youtubei/v1/browse?prettyPrint=false")
            .header("User-Agent", VISIONOS_UA)
            .json(&body)
            .send()
            .await
            .map_err(|e| format!("Error cargando playlist de YouTube: {e}"))?;
        if !resp.status().is_success() {
            if page == 0 {
                return Err(format!(
                    "YouTube devolvió HTTP {} al abrir la playlist (si es privada o Me gusta, conecta tu cuenta Google)",
                    resp.status()
                ));
            }
            break;
        }
        let data: serde_json::Value = resp
            .json()
            .await
            .map_err(|e| format!("JSON inválido de playlist: {e}"))?;

        if page == 0 {
            let mut meta_nodes = Vec::new();
            collect_key(&data, "playlistMetadataRenderer", &mut meta_nodes);
            if let Some(t) = meta_nodes
                .first()
                .and_then(|m| m.get("title"))
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
            {
                playlist_title = t.to_string();
            }
        }

        let before = entries.len();
        let mut legacy = Vec::new();
        collect_key(&data, "playlistVideoRenderer", &mut legacy);
        for item in legacy {
            if let Some(e) = extract_legacy_video_entry(item, entries.len() + 1) {
                if seen.insert(e.id.clone()) {
                    entries.push(e);
                }
            }
        }

        let mut lockups = Vec::new();
        collect_key(&data, "lockupViewModel", &mut lockups);
        for item in lockups {
            if let Some(e) = extract_lockup_entry(item, entries.len() + 1) {
                if seen.insert(e.id.clone()) {
                    entries.push(e);
                }
            }
        }

        let mut cont_cmds = Vec::new();
        collect_key(&data, "continuationCommand", &mut cont_cmds);
        let next_token = cont_cmds
            .iter()
            .filter_map(|c| c.get("token").and_then(|t| t.as_str()))
            .find(|t| !t.is_empty())
            .map(String::from);

        if entries.len() == before || next_token.is_none() {
            break;
        }
        continuation = next_token;
    }

    if entries.is_empty() {
        return Err(
            "No se encontraron pistas en la playlist (puede ser privada — conecta tu cuenta YouTube OAuth)".into(),
        );
    }

    Ok(YtPlaylistInfo {
        title: playlist_title,
        kind: "playlist".into(),
        total: Some(entries.len() as u64),
        entries,
    })
}

pub async fn yt_resolve_single_video(video_id: &str) -> Result<YtPlaylistInfo, String> {
    let visitor = get_visitor_data(video_id, false).await?;
    let player = innertube_player_visionos(video_id, &visitor).await?;
    let details = player.get("videoDetails").cloned().unwrap_or_default();
    let title = details
        .get("title")
        .and_then(|v| v.as_str())
        .unwrap_or(video_id)
        .to_string();
    let channel = details
        .get("author")
        .and_then(|v| v.as_str())
        .map(String::from);
    let duration_secs = details
        .get("lengthSeconds")
        .and_then(|v| v.as_str())
        .and_then(|s| s.parse::<f64>().ok());
    let thumbnail_url = Some(best_thumbnail_from_details(&details, video_id));
    let kind = classify_track(&TrackFacts {
        title: &title,
        channel: channel.as_deref(),
        category_id: None,
        topics: &[],
        duration_secs: duration_secs.map(|d| d.round() as u64),
    });

    let entry = YtTrackEntry {
        clean_name: clean_name(&title, channel.as_deref()),
        url: format!("https://www.youtube.com/watch?v={video_id}"),
        id: video_id.to_string(),
        title: title.clone(),
        channel,
        duration_secs,
        thumbnail_url,
        index: 1,
        available: true,
        kind,
    };

    Ok(YtPlaylistInfo {
        title,
        kind: "video".into(),
        entries: vec![entry],
        total: Some(1),
    })
}

/// Resuelve cualquier entrada del usuario (URL de video, URL de playlist o búsqueda).
pub async fn yt_resolve_input(input: &str) -> Result<YtPlaylistInfo, String> {
    match parse_youtube_input(input) {
        YtInputKind::Video(id) => yt_resolve_single_video(&id).await,
        YtInputKind::Playlist(pid) => yt_browse_public_playlist(&pid).await,
        YtInputKind::Search(q) => yt_search(&q).await,
    }
}

// ---------------------------------------------------------------------------
// YouTube OAuth2 PKCE (127.0.0.1:42813) + YouTube Data API v3
// ---------------------------------------------------------------------------

fn oauth_config_path(config_dir: &Path) -> PathBuf {
    config_dir.join("music_oauth.json")
}

fn embedded_default_oauth() -> Option<(String, String)> {
    let cid = option_env!("ILOADER_DEFAULT_YT_CLIENT_ID")
        .map(str::trim)
        .filter(|s| !s.is_empty())?;
    let csec = option_env!("ILOADER_DEFAULT_YT_CLIENT_SECRET")
        .map(str::trim)
        .filter(|s| !s.is_empty())?;
    Some((cid.to_string(), csec.to_string()))
}

fn oauth_load_config(config_dir: &Path) -> YtOAuthConfig {
    let mut cfg = std::fs::read_to_string(oauth_config_path(config_dir))
        .ok()
        .and_then(|s| serde_json::from_str::<YtOAuthConfig>(&s).ok())
        .unwrap_or_default();
    if !cfg.has_credentials() {
        if let Some((cid, csec)) = embedded_default_oauth() {
            cfg.client_id = cid;
            cfg.client_secret = csec;
        }
    }
    cfg
}

fn oauth_store_config(config_dir: &Path, config: &YtOAuthConfig) -> Result<(), String> {
    std::fs::create_dir_all(config_dir)
        .map_err(|e| format!("No se pudo crear carpeta de OAuth: {e}"))?;
    let json = serde_json::to_string_pretty(config)
        .map_err(|e| format!("No se pudo serializar OAuth config: {e}"))?;
    let path = oauth_config_path(config_dir);
    std::fs::write(&path, json).map_err(|e| format!("No se pudo guardar OAuth config: {e}"))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600));
    }
    Ok(())
}

pub fn oauth_status(config_dir: &Path) -> YtOAuthStatus {
    let config = oauth_load_config(config_dir);
    YtOAuthStatus {
        has_config: config.has_credentials(),
        connected: config.has_credentials() && config.refresh_token.is_some(),
    }
}

pub fn oauth_save_config(
    config_dir: &Path,
    client_id: &str,
    client_secret: &str,
) -> Result<YtOAuthStatus, String> {
    let cid = client_id.trim();
    let csec = client_secret.trim();
    if cid.is_empty() || csec.is_empty() {
        return Err("Client ID y Client Secret son obligatorios".into());
    }
    let mut config = oauth_load_config(config_dir);
    let changed = config.client_id != cid || config.client_secret != csec;
    if changed {
        config.refresh_token = None;
        if let Ok(mut guard) = YtSharedState::shared().access_token.lock() {
            *guard = None;
        }
    }
    config.client_id = cid.to_string();
    config.client_secret = csec.to_string();
    oauth_store_config(config_dir, &config)?;
    Ok(oauth_status(config_dir))
}

pub fn oauth_import_client_json(config_dir: &Path, raw_json: &str) -> Result<YtOAuthStatus, String> {
    let value: serde_json::Value = serde_json::from_str(raw_json)
        .map_err(|e| format!("Ese archivo no es un JSON válido de Google Cloud: {e}"))?;
    let client = value
        .get("installed")
        .or_else(|| value.get("web"))
        .ok_or_else(|| {
            "El JSON no contiene objeto \"installed\" ni \"web\" (descárgalo de Google Cloud Console > Credenciales > ID de cliente OAuth)."
                .to_string()
        })?;
    let client_id = client
        .get("client_id")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim();
    let client_secret = client
        .get("client_secret")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim();
    oauth_save_config(config_dir, client_id, client_secret)
}

async fn oauth_token_request(pairs: &[(&str, &str)]) -> Result<serde_json::Value, String> {
    let body = encode_form(pairs);
    let resp = yt_http_client()
        .post(OAUTH_TOKEN_URL)
        .header("Content-Type", "application/x-www-form-urlencoded")
        .body(body)
        .send()
        .await
        .map_err(|e| format!("Error llamando a Google OAuth: {e}"))?;
    let status = resp.status();
    let value: serde_json::Value = resp
        .json()
        .await
        .map_err(|e| format!("Google OAuth devolvió JSON inválido: {e}"))?;
    if !status.is_success() {
        let desc = value
            .get("error_description")
            .and_then(|v| v.as_str())
            .or_else(|| value.get("error").and_then(|v| v.as_str()))
            .unwrap_or("error desconocido");
        return Err(format!("Google OAuth ({status}): {desc}"));
    }
    Ok(value)
}

async fn oauth_access_token(config_dir: &Path) -> Result<String, String> {
    if let Ok(guard) = YtSharedState::shared().access_token.lock() {
        if let Some((ref tok, ts)) = *guard {
            if ts.elapsed() < Duration::from_secs(50 * 60) {
                return Ok(tok.clone());
            }
        }
    }
    let config = oauth_load_config(config_dir);
    let refresh = config
        .refresh_token
        .as_deref()
        .ok_or_else(|| "Conecta tu cuenta de YouTube primero".to_string())?;
    let value = oauth_token_request(&[
        ("client_id", config.client_id.as_str()),
        ("client_secret", config.client_secret.as_str()),
        ("refresh_token", refresh),
        ("grant_type", "refresh_token"),
    ])
    .await?;
    let token = value
        .get("access_token")
        .and_then(|v| v.as_str())
        .ok_or_else(|| "Google OAuth no devolvió access_token".to_string())?
        .to_string();
    if let Ok(mut guard) = YtSharedState::shared().access_token.lock() {
        *guard = Some((token.clone(), Instant::now()));
    }
    Ok(token)
}

/// Inicia el listener loopback en `127.0.0.1:42813` y devuelve la URL de login de Google
/// para que SwiftUI abra `SFSafariViewController` sin bloquear el hilo principal.
pub async fn oauth_begin_login(config_dir: &Path) -> Result<YtOAuthLoginStart, String> {
    let config = oauth_load_config(config_dir);
    if !config.has_credentials() {
        return Err(
            "Primero importa tu archivo client_secret.json (o pega Client ID + Client Secret)."
                .into(),
        );
    }

    // Cancelar cualquier sesión pendiente previa para liberar el puerto 42813.
    oauth_cancel_login().await;

    let (verifier, challenge) = pkce_pair();
    let state_param = random_hex(16);
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", OAUTH_LOOPBACK_PORT))
        .await
        .map_err(|e| {
            format!(
                "No se pudo abrir el puerto loopback 127.0.0.1:{OAUTH_LOOPBACK_PORT}: {e}"
            )
        })?;
    let redirect_uri = format!("http://127.0.0.1:{OAUTH_LOOPBACK_PORT}");
    let auth_url = format!(
        "{OAUTH_AUTHORIZE_URL}?client_id={}&redirect_uri={}&response_type=code&scope={}&access_type=offline&prompt=consent&state={state_param}&code_challenge={challenge}&code_challenge_method=S256",
        urlencode(&config.client_id),
        urlencode(&redirect_uri),
        urlencode(OAUTH_SCOPE),
    );

    let (code_tx, code_rx) = oneshot::channel::<Result<String, String>>();
    let (cancel_tx, mut cancel_rx) = oneshot::channel::<()>();
    let expected_state = state_param.clone();

    tokio::spawn(async move {
        let outcome: Result<String, String> = loop {
            let accept_res = tokio::select! {
                _ = &mut cancel_rx => break Err("Inicio de sesión cancelado".into()),
                res = timeout(Duration::from_secs(300), listener.accept()) => res,
            };
            let (mut stream, _) = match accept_res {
                Ok(Ok(pair)) => pair,
                Ok(Err(e)) => break Err(format!("Error en callback OAuth: {e}")),
                Err(_) => break Err("Tiempo de espera agotado (5 min)".into()),
            };
            let mut buffer = [0u8; 4096];
            let read = stream.read(&mut buffer).await.unwrap_or(0);
            let request = String::from_utf8_lossy(&buffer[..read]).to_string();
            let target = request
                .lines()
                .next()
                .and_then(|l| l.split_whitespace().nth(1))
                .unwrap_or("")
                .to_string();
            let query = target.split('?').nth(1).unwrap_or("");
            let get_param = |key: &str| {
                query.split('&').find_map(|pair| {
                    let (k, v) = pair.split_once('=')?;
                    (k == key).then(|| v.to_string())
                })
            };
            let code = get_param("code").map(|v| percent_decode(&v));
            let st = get_param("state");
            let error = get_param("error").map(|v| percent_decode(&v));

            let valid = matches!((&code, &st), (Some(_), Some(s)) if *s == expected_state);
            let (http_status, msg) = if valid {
                (
                    "200 OK",
                    "Autorizado. Ya puedes cerrar esta ventana y volver a AppLoader.".to_string(),
                )
            } else if let Some(ref reason) = error {
                (
                    "200 OK",
                    format!("Google rechazó la autorización ({reason}). Vuelve a AppLoader."),
                )
            } else {
                ("400 Bad Request", "Callback inválido.".to_string())
            };
            let html = format!(
                "<!doctype html><html><head><meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'><style>body{{background:#0d0d14;color:#f4f4f8;font-family:-apple-system,sans-serif;display:flex;align-items:center;justify-content:center;min-height:100vh;padding:24px;text-align:center}}</style></head><body><div><h2>{msg}</h2></div></body></html>"
            );
            let response = format!(
                "HTTP/1.1 {http_status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{html}",
                html.len()
            );
            let _ = stream.write_all(response.as_bytes()).await;
            let _ = stream.shutdown().await;

            if valid {
                break Ok(code.unwrap_or_default());
            }
            if let Some(reason) = error {
                break Err(format!("Autorización rechazada: {reason}"));
            }
        };
        let _ = code_tx.send(outcome);
    });

    let mut guard = YtSharedState::shared().pending_login.lock().await;
    *guard = Some(PendingOAuthLogin {
        verifier,
        redirect_uri: redirect_uri.clone(),
        code_rx,
        cancel_tx: Some(cancel_tx),
    });

    Ok(YtOAuthLoginStart {
        auth_url,
        redirect_uri,
        state: state_param,
    })
}

pub async fn oauth_cancel_login() {
    let mut guard = YtSharedState::shared().pending_login.lock().await;
    if let Some(mut pending) = guard.take() {
        if let Some(tx) = pending.cancel_tx.take() {
            let _ = tx.send(());
        }
    }
}

pub async fn oauth_wait_login(config_dir: &Path) -> Result<YtOAuthStatus, String> {
    let pending = {
        let mut guard = YtSharedState::shared().pending_login.lock().await;
        guard
            .take()
            .ok_or_else(|| "No hay inicio de sesión OAuth en curso".to_string())?
    };

    let code = pending
        .code_rx
        .await
        .map_err(|_| "Se cerró el listener de OAuth".to_string())??;

    let mut config = oauth_load_config(config_dir);
    let value = oauth_token_request(&[
        ("code", code.as_str()),
        ("client_id", config.client_id.as_str()),
        ("client_secret", config.client_secret.as_str()),
        ("redirect_uri", pending.redirect_uri.as_str()),
        ("grant_type", "authorization_code"),
        ("code_verifier", pending.verifier.as_str()),
    ])
    .await?;

    let access_token = value
        .get("access_token")
        .and_then(|v| v.as_str())
        .ok_or_else(|| "Google no devolvió access_token".to_string())?
        .to_string();
    let refresh_token = value
        .get("refresh_token")
        .and_then(|v| v.as_str())
        .map(String::from)
        .or_else(|| config.refresh_token.clone())
        .ok_or_else(|| {
            "Google no devolvió refresh_token; revoca el permiso en myaccount.google.com/permissions e intenta de nuevo"
                .to_string()
        })?;

    config.refresh_token = Some(refresh_token);
    oauth_store_config(config_dir, &config)?;
    if let Ok(mut guard) = YtSharedState::shared().access_token.lock() {
        *guard = Some((access_token, Instant::now()));
    }
    Ok(oauth_status(config_dir))
}

pub async fn oauth_disconnect(config_dir: &Path) -> Result<YtOAuthStatus, String> {
    let mut config = oauth_load_config(config_dir);
    if let Some(token) = config.refresh_token.take() {
        let body = encode_form(&[("token", token.as_str())]);
        let _ = yt_http_client()
            .post(OAUTH_REVOKE_URL)
            .header("Content-Type", "application/x-www-form-urlencoded")
            .body(body)
            .send()
            .await;
    }
    oauth_store_config(config_dir, &config)?;
    if let Ok(mut guard) = YtSharedState::shared().access_token.lock() {
        *guard = None;
    }
    Ok(oauth_status(config_dir))
}

async fn yt_api_get(
    config_dir: &Path,
    path: &str,
    query: &[(&str, &str)],
) -> Result<serde_json::Value, String> {
    let token = oauth_access_token(config_dir).await?;
    let resp = yt_http_client()
        .get(format!("{YT_API_BASE}/{path}"))
        .query(query)
        .bearer_auth(&token)
        .send()
        .await
        .map_err(|e| format!("Error llamando a YouTube API: {e}"))?;
    let status = resp.status();
    let value: serde_json::Value = resp
        .json()
        .await
        .map_err(|e| format!("YouTube API devolvió JSON inválido: {e}"))?;
    if !status.is_success() {
        let msg = value
            .pointer("/error/message")
            .and_then(|v| v.as_str())
            .unwrap_or("error desconocido");
        return Err(format!("YouTube API ({status}): {msg}"));
    }
    Ok(value)
}

pub async fn oauth_list_playlists(config_dir: &Path) -> Result<Vec<YtPlaylistSummary>, String> {
    let mut out = Vec::new();
    let mut page_token = String::new();
    for _ in 0..20 {
        let mut query = vec![
            ("part", "snippet,contentDetails"),
            ("mine", "true"),
            ("maxResults", "50"),
        ];
        if !page_token.is_empty() {
            query.push(("pageToken", page_token.as_str()));
        }
        let value = yt_api_get(config_dir, "playlists", &query).await?;
        if let Some(items) = value.get("items").and_then(|v| v.as_array()) {
            for item in items {
                let id = item
                    .get("id")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                if id.is_empty() {
                    continue;
                }
                let title = item
                    .pointer("/snippet/title")
                    .and_then(|v| v.as_str())
                    .unwrap_or("Playlist")
                    .to_string();
                let item_count = item
                    .pointer("/contentDetails/itemCount")
                    .and_then(|v| v.as_u64())
                    .unwrap_or(0);
                out.push(YtPlaylistSummary {
                    id,
                    title,
                    item_count,
                });
            }
        }
        page_token = value
            .get("nextPageToken")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        if page_token.is_empty() {
            break;
        }
    }
    Ok(out)
}

async fn enrich_kinds_api(config_dir: &Path, entries: &mut [YtTrackEntry], ids: &[String]) {
    if ids.is_empty() {
        return;
    }
    let joined = ids.join(",");
    let query = vec![
        ("part", "snippet,contentDetails,topicDetails"),
        ("id", joined.as_str()),
        ("maxResults", "50"),
    ];
    let Ok(value) = yt_api_get(config_dir, "videos", &query).await else {
        return;
    };
    let Some(items) = value.get("items").and_then(|v| v.as_array()) else {
        return;
    };
    for item in items {
        let Some(id) = item.get("id").and_then(|v| v.as_str()) else {
            continue;
        };
        let category_id = item
            .pointer("/snippet/categoryId")
            .and_then(|v| v.as_str());
        let topics: Vec<String> = item
            .pointer("/topicDetails/topicCategories")
            .and_then(|v| v.as_array())
            .map(|list| {
                list.iter()
                    .filter_map(|e| e.as_str())
                    .map(|u| u.rsplit('/').next().unwrap_or(u).to_string())
                    .collect()
            })
            .unwrap_or_default();
        let duration_secs = item
            .pointer("/contentDetails/duration")
            .and_then(|v| v.as_str())
            .and_then(parse_iso_duration);

        if let Some(entry) = entries.iter_mut().find(|e| e.id == id) {
            entry.kind = classify_track(&TrackFacts {
                title: &entry.title,
                channel: entry.channel.as_deref(),
                category_id,
                topics: &topics,
                duration_secs,
            });
            if let Some(secs) = duration_secs {
                entry.duration_secs = Some(secs as f64);
            }
        }
    }
}

pub async fn oauth_list_playlist_items(
    config_dir: &Path,
    playlist_id: &str,
    title: Option<&str>,
) -> Result<YtPlaylistInfo, String> {
    let playlist_title = title.unwrap_or("Playlist").to_string();
    let mut entries = Vec::new();
    let mut total: Option<u64> = None;
    let mut page_token = String::new();

    for _ in 0..40 {
        let mut query = vec![
            ("part", "snippet,contentDetails"),
            ("playlistId", playlist_id),
            ("maxResults", "50"),
        ];
        if !page_token.is_empty() {
            query.push(("pageToken", page_token.as_str()));
        }
        let value = yt_api_get(config_dir, "playlistItems", &query).await?;
        if total.is_none() {
            total = value
                .pointer("/pageInfo/totalResults")
                .and_then(|v| v.as_u64());
        }
        let mut page_ids = Vec::new();
        if let Some(items) = value.get("items").and_then(|v| v.as_array()) {
            for item in items {
                let id = item
                    .pointer("/snippet/resourceId/videoId")
                    .or_else(|| item.pointer("/contentDetails/videoId"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                if id.is_empty() {
                    continue;
                }
                let raw_title = item
                    .pointer("/snippet/title")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let unavailable = YT_UNAVAILABLE_TITLES.contains(&raw_title.as_str());
                let channel = item
                    .pointer("/snippet/videoOwnerChannelTitle")
                    .and_then(|v| v.as_str())
                    .map(String::from);
                let title_str = if raw_title.is_empty() {
                    id.clone()
                } else {
                    raw_title
                };
                let thumb = item
                    .pointer("/snippet/thumbnails/high/url")
                    .or_else(|| item.pointer("/snippet/thumbnails/medium/url"))
                    .or_else(|| item.pointer("/snippet/thumbnails/default/url"))
                    .and_then(|v| v.as_str())
                    .map(String::from)
                    .or_else(|| Some(format!("https://i.ytimg.com/vi/{id}/hqdefault.jpg")));
                page_ids.push(id.clone());
                entries.push(YtTrackEntry {
                    clean_name: clean_name(&title_str, channel.as_deref()),
                    url: format!("https://www.youtube.com/watch?v={id}"),
                    id,
                    title: title_str,
                    channel,
                    duration_secs: None,
                    thumbnail_url: thumb,
                    index: entries.len() + 1,
                    available: !unavailable,
                    kind: TrackKind {
                        label: "unknown".into(),
                        confidence: 0,
                        evidence: vec!["Sin datos todavía".into()],
                    },
                });
            }
        }
        enrich_kinds_api(config_dir, &mut entries, &page_ids).await;
        page_token = value
            .get("nextPageToken")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        if page_token.is_empty() {
            break;
        }
    }

    Ok(YtPlaylistInfo {
        title: playlist_title,
        kind: "playlist".into(),
        entries,
        total,
    })
}

// ---------------------------------------------------------------------------
// Escritura rápida de tags básicos + carátula cuadrada 1:1 desde YouTube
// ---------------------------------------------------------------------------

fn square_crop_jpeg(raw: &[u8]) -> Option<Vec<u8>> {
    let img = image::load_from_memory(raw).ok()?;
    let (w, h) = (img.width(), img.height());
    let cropped = if w > h && h > 0 {
        let side = h;
        let x = (w - side) / 2;
        img.crop_imm(x, 0, side, side)
    } else if h > w && w > 0 {
        let side = w;
        let y = (h - side) / 2;
        img.crop_imm(0, y, side, side)
    } else {
        img
    };
    let resized = if cropped.width() > 600 {
        cropped.resize(600, 600, image::imageops::FilterType::Triangle)
    } else {
        cropped
    };
    let mut out = std::io::Cursor::new(Vec::new());
    resized
        .to_rgb8()
        .write_to(&mut out, image::ImageFormat::Jpeg)
        .ok()?;
    Some(out.into_inner())
}

pub async fn write_basic_youtube_tags(
    file_path: &Path,
    title: &str,
    artist: Option<&str>,
    album: Option<&str>,
    thumbnail_url: Option<&str>,
) -> Result<YtBasicTagResult, String> {
    let parsed = super::parse::parse_file_stem(&clean_name(title, artist));
    let final_title = if parsed.title.trim().is_empty() {
        title.trim().to_string()
    } else {
        parsed.title
    };
    let final_artist = parsed
        .artist
        .or_else(|| artist.and_then(channel_artist))
        .filter(|s| !s.trim().is_empty());

    let mut cover_bytes: Option<Vec<u8>> = None;
    if let Some(url) = thumbnail_url.filter(|u| !u.trim().is_empty()) {
        if let Ok(resp) = yt_http_client().get(url).send().await {
            if resp.status().is_success() {
                if let Ok(raw) = resp.bytes().await {
                    cover_bytes = square_crop_jpeg(&raw).or_else(|| Some(raw.to_vec()));
                }
            }
        }
    }

    let mut tagged_file = Probe::open(file_path)
        .map_err(|e| format!("No se pudo abrir audio para etiquetar: {e}"))?
        .read()
        .map_err(|e| format!("No se pudo leer contenedor de audio: {e}"))?;

    let tag_type = tagged_file.primary_tag_type();
    if tagged_file.primary_tag().is_none() {
        tagged_file.insert_tag(Tag::new(tag_type));
    }
    let tag = tagged_file
        .primary_tag_mut()
        .ok_or_else(|| "No se pudo crear etiqueta en el archivo".to_string())?;

    tag.set_title(final_title.clone());
    if let Some(ref a) = final_artist {
        tag.set_artist(a.clone());
    }
    if let Some(al) = album.filter(|s| !s.trim().is_empty()) {
        tag.set_album(al.to_string());
    }

    let mut cover_embedded = false;
    if let Some(jpeg) = cover_bytes {
        tag.remove_picture_type(PictureType::CoverFront);
        tag.push_picture(
            Picture::unchecked(jpeg)
                .pic_type(PictureType::CoverFront)
                .mime_type(MimeType::Jpeg)
                .build(),
        );
        cover_embedded = true;
    }

    tag.save_to_path(file_path, WriteOptions::default())
        .map_err(|e| format!("Error guardando tags en {}: {e}", file_path.display()))?;

    Ok(YtBasicTagResult {
        tagged: true,
        cover_embedded,
        title: final_title,
        artist: final_artist,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_video_playlist_and_search_inputs() {
        assert_eq!(
            parse_youtube_input("https://www.youtube.com/watch?v=kJQP7kiw5Fk"),
            YtInputKind::Video("kJQP7kiw5Fk".into())
        );
        assert_eq!(
            parse_youtube_input("https://music.youtube.com/watch?v=dQw4w9WgXcQ&si=abc"),
            YtInputKind::Video("dQw4w9WgXcQ".into())
        );
        assert_eq!(
            parse_youtube_input("https://youtu.be/a5uQMwRMHcs?t=12"),
            YtInputKind::Video("a5uQMwRMHcs".into())
        );
        assert_eq!(
            parse_youtube_input("https://www.youtube.com/playlist?list=PLMC9KNkIncKtPzgY-5rmhvj7fax8fdxoj"),
            YtInputKind::Playlist("PLMC9KNkIncKtPzgY-5rmhvj7fax8fdxoj".into())
        );
        assert_eq!(
            parse_youtube_input("daft punk instant crush"),
            YtInputKind::Search("daft punk instant crush".into())
        );
    }

    #[test]
    fn clean_name_strips_video_junk_and_prefixes_channel() {
        assert_eq!(
            clean_name("Instant Crush (Official Video) [HD]", Some("Daft Punk - Topic")),
            "Daft Punk - Instant Crush"
        );
        assert_eq!(
            clean_name("Luis Fonsi - Despacito ft. Daddy Yankee (Official Music Video)", Some("LuisFonsiVEVO")),
            "Luis Fonsi - Despacito ft. Daddy Yankee"
        );
    }

    #[test]
    fn classifier_separates_music_from_short() {
        let song = classify_track(&TrackFacts {
            title: "Instant Crush (Official Video)",
            channel: Some("Daft Punk - Topic"),
            category_id: Some("10"),
            topics: &["Electronic_music".into()],
            duration_secs: Some(338),
        });
        assert_eq!(song.label, "music");
        assert!(song.confidence >= 90);

        let short = classify_track(&TrackFacts {
            title: "funny clip #shorts",
            channel: Some("Random"),
            category_id: Some("22"),
            topics: &["Music".into()],
            duration_secs: Some(16),
        });
        assert_eq!(short.label, "short");
    }

    #[test]
    fn iso_and_clock_duration_parsing() {
        assert_eq!(parse_iso_duration("PT4M42S"), Some(282));
        assert_eq!(parse_iso_duration("PT1H2M3S"), Some(3723));
        assert_eq!(parse_clock_duration("5:40"), Some(340.0));
        assert_eq!(parse_clock_duration("1:02:03"), Some(3723.0));
    }

    #[test]
    fn oauth_import_accepts_installed_and_web_shapes() {
        let dir = std::env::temp_dir().join(format!("iloader_yt_oauth_test_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let sample = r#"{"web":{"client_id":"123.apps.googleusercontent.com","client_secret":"sec-abc"}}"#;
        let st = oauth_import_client_json(&dir, sample).unwrap();
        assert!(st.has_config);
        assert!(!st.connected);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
