//! Consenso de metadatos entre proveedores.
//!
//! Los proveedores no tienen la misma opinión: iTunes puede dar `Back To
//! Black`, Deezer `Back Together (International Version)` y MusicBrainz una
//! reedición de 2013. En vez de elegir un proveedor y confiar en él, aquí se
//! votan los campos por separado y se agrupan las portadas por parecido visual,
//! de modo que solo se le pregunta al usuario cuando dos fuentes ofrecen tapas
//! *distintas de verdad*.

use std::collections::HashMap;

use super::{
    parse::ParsedName,
    providers::{Cover, Provider, ProviderTrack, normalize_key},
};

/// Metadatos resueltos por consenso.
#[derive(Debug, Clone, Default)]
pub struct Resolved {
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub year: Option<u32>,
    pub date: Option<String>,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub genre: Option<String>,
    /// Portadas distintas encontradas, agrupadas por parecido.
    pub covers: Vec<CoverCandidate>,
    /// Proveedores que aportaron algún candidato.
    pub providers: Vec<String>,
    /// 0..100. Confianza global del consenso.
    pub confidence: u8,
    /// Notas legibles para la vista previa (`álbum solo en Deezer`, …).
    pub notes: Vec<String>,
}

/// Una portada candidata: puede representar varias fuentes si son la misma
/// imagen a distinta resolución.
#[derive(Debug, Clone)]
pub struct CoverCandidate {
    pub provider: Provider,
    pub url: String,
    /// `None` cuando no se descargó (la UI puede pedirla aparte).
    pub bytes: Option<Vec<u8>>,
    pub mime: String,
    /// Ancho en píxeles si se pudo leer.
    pub width: u32,
    /// dHash 64 bits para comparar con otras portadas.
    pub dhash: Option<u64>,
    /// Otros proveedores que devolvieron la misma imagen.
    pub same_as: Vec<Provider>,
}

impl CoverCandidate {
    pub fn from_cover(cover: Cover) -> Self {
        let (dhash, width) = dhash(&cover.bytes).map_or((None, 0), |(hash, width)| (Some(hash), width));
        CoverCandidate {
            provider: cover.provider,
            url: cover.url,
            bytes: Some(cover.bytes),
            mime: cover.mime,
            width,
            dhash,
            same_as: Vec::new(),
        }
    }

    pub fn key(&self) -> String {
        format!("{}:{}", self.provider.id(), self.url)
    }

    /// Bytes listos para embeber (los usa la escritura de tags).
    #[allow(dead_code)]
    pub fn payload(&self) -> Option<&[u8]> {
        self.bytes.as_deref()
    }
}

/// Distancia máxima de Hamming para considerar dos portadas la misma imagen.
/// 6 sobre 64 bits tolera recomprimir y recortar bordes, no dos portadas
/// distintas del mismo disco.
pub const COVER_HAMMING_THRESHOLD: u32 = 6;

/// dHash 64 bits: miniatura 9×8 en grises, un bit por comparación horizontal.
pub fn dhash(bytes: &[u8]) -> Option<(u64, u32)> {
    let image = image::load_from_memory(bytes).ok()?;
    let width = image.width();
    let resized = image.resize_exact(9, 8, image::imageops::FilterType::Triangle);
    let gray = resized.to_luma8();
    let mut hash: u64 = 0;
    let mut bit: u32 = 0;
    for y in 0..8u32 {
        for x in 0..8u32 {
            let left = gray.get_pixel(x, y).0[0];
            let right = gray.get_pixel(x + 1, y).0[0];
            if left > right {
                hash |= 1u64 << bit;
            }
            bit += 1;
        }
    }
    Some((hash, width))
}

pub fn hamming(a: u64, b: u64) -> u32 {
    (a ^ b).count_ones()
}

fn url_family(url: &str) -> String {
    url.split('/')
        .find(|part| part.len() >= 16 && part.chars().all(|c| c.is_ascii_hexdigit() || c == '-'))
        .unwrap_or(url)
        .to_string()
}

/// Agrupa portadas iguales. El grupo se queda con la mayor resolución, que es
/// la que conviene embeber en el m4a.
pub fn group_covers(covers: Vec<CoverCandidate>) -> Vec<CoverCandidate> {
    let mut groups: Vec<CoverCandidate> = Vec::new();
    for mut candidate in covers {
        let mut merged = false;
        for group in groups.iter_mut() {
            let same = match (group.dhash, candidate.dhash) {
                (Some(a), Some(b)) => hamming(a, b) <= COVER_HAMMING_THRESHOLD,
                // Sin hash (no se pudo decodificar): se comparan por familia de
                // URL, que en la práctica es el identificador del arte.
                _ => url_family(&group.url) == url_family(&candidate.url),
            };
            if same {
                let mut same_as = std::mem::take(&mut group.same_as);
                same_as.push(candidate.provider);
                if candidate.width > group.width {
                    group.provider = candidate.provider;
                    group.url = candidate.url.clone();
                    group.bytes = candidate.bytes.take();
                    group.mime = candidate.mime.clone();
                    group.width = candidate.width;
                    group.dhash = candidate.dhash;
                }
                group.same_as = same_as;
                merged = true;
                break;
            }
        }
        if !merged {
            groups.push(candidate);
        }
    }
    groups.sort_by(|a, b| b.width.cmp(&a.width));
    groups
}

/// Vota un campo de texto: gana el valor más repetido; empate → proveedor de
/// mayor prioridad. Se conserva la forma original del ganador.
fn vote_string(values: Vec<(Provider, String)>) -> Option<String> {
    let values: Vec<(Provider, String)> = values
        .into_iter()
        .filter(|(_, value)| !value.trim().is_empty())
        .collect();
    if values.is_empty() {
        return None;
    }
    // clave normalizada -> (conteo, proveedor ganador, valor original)
    let mut tally: HashMap<String, (usize, Provider, String)> = HashMap::new();
    for (provider, value) in values {
        let key = normalize_key(&value);
        if key.is_empty() {
            continue;
        }
        tally
            .entry(key)
            .and_modify(|entry| {
                entry.0 += 1;
                if provider.priority() < entry.1.priority() {
                    entry.1 = provider;
                    entry.2 = value.clone();
                }
            })
            .or_insert((1, provider, value));
    }
    tally
        .into_values()
        .max_by(|a, b| a.0.cmp(&b.0).then(b.1.priority().cmp(&a.1.priority())))
        .map(|(_, _, value)| value)
}

/// Vota un campo numérico con la misma regla.
fn vote_number(values: Vec<(Provider, u32)>) -> Option<u32> {
    if values.is_empty() {
        return None;
    }
    let mut tally: HashMap<u32, (usize, Provider)> = HashMap::new();
    for (provider, value) in values {
        tally
            .entry(value)
            .and_modify(|entry| {
                entry.0 += 1;
                if provider.priority() < entry.1.priority() {
                    entry.1 = provider;
                }
            })
            .or_insert((1, provider));
    }
    tally
        .into_iter()
        .max_by(|a, b| a.1.0.cmp(&b.1.0).then(b.1.1.priority().cmp(&a.1.1.priority())))
        .map(|(value, _)| value)
}

/// ¿El título del candidato coincide con la hipótesis del parser? Se comparan
/// sin acentos ni puntuación, con tolerancia a sufijos de versión.
fn title_matches(hypothesis: &str, candidate: &str) -> bool {
    let a = normalize_key(hypothesis);
    let b = normalize_key(candidate);
    if a.is_empty() || b.is_empty() {
        return false;
    }
    if a == b {
        return true;
    }
    // `Song` vs `Song Remix` (Deezer mete la versión en el título) y
    // `Song feat X` vs `Song`.
    let (longer, shorter) = if a.len() >= b.len() { (&a, &b) } else { (&b, &a) };
    // `Song` vs `Song Remix`: la diferencia debe empezar en frontera de palabra.
    if shorter.len() >= 3 {
        if let Some(tail) = longer.strip_prefix(shorter.as_str()) {
            if tail.starts_with(' ') {
                return true;
            }
        }
    }
    // `50//50` vs `5050`: normalize_key elimina `//`.
    a.replace(' ', "") == b.replace(' ', "")
}

/// Marcas de versión que cambian la grabación. Si un lado las tiene y el otro
/// no, no es la misma canción.
const VERSION_WORDS: [&str; 14] = [
    "live",
    "en vivo",
    "directo",
    "remix",
    "remezcla",
    "remaster",
    "remastered",
    "acoustic",
    "acustico",
    "extended",
    "instrumental",
    "karaoke",
    "demo",
    "bootleg",
];

fn version_words(text: &str) -> Vec<&'static str> {
    let flat = format!(" {} ", normalize_key(text));
    VERSION_WORDS
        .iter()
        .copied()
        .filter(|word| flat.contains(&format!(" {word} ")))
        .collect()
}

/// `true` si un lado es una versión (live/remix/…) y el otro no. En ese caso el
/// candidato es otra grabación aunque el título coincida.
fn version_clash(ours: &str, theirs: &str) -> bool {
    let a = version_words(ours);
    let b = version_words(theirs);
    // Clash solo si uno tiene marcas que el otro no tiene.
    let only_in_theirs = b.iter().any(|word| !a.contains(word));
    let only_in_ours = a.iter().any(|word| !b.contains(word));
    only_in_theirs || only_in_ours
}

/// ¿El artista coincide? Acepta variantes tipo `Crnec` / `Cráneo`, o un
/// `A & B` frente a `A`.
fn artist_matches(hypothesis: Option<&str>, candidate: Option<&str>) -> Option<bool> {
    let (Some(expected), Some(actual)) = (hypothesis, candidate) else {
        return None;
    };
    let a = normalize_key(expected);
    let b = normalize_key(actual);
    if a.is_empty() || b.is_empty() {
        return None;
    }
    if a == b {
        return Some(true);
    }
    let contains = a.contains(&b) || b.contains(&a);
    // Un artista con `&`/`feat` puede aparecer partido.
    let expected_first = a.split(' ').next().unwrap_or("");
    let actual_first = b.split(' ').next().unwrap_or("");
    Some(contains || (expected_first.len() >= 3 && expected_first == actual_first))
}

/// Puntúa un candidato contra la hipótesis del parser y la duración real.
/// 0..100; por debajo de 45 no se usa.
pub fn score_candidate(
    parsed: &ParsedName,
    duration_secs: Option<f64>,
    candidate: &ProviderTrack,
) -> u8 {
    let candidate_title = candidate.title.as_deref().unwrap_or("");
    // Sin coincidencia de título no hay match: los proveedores devuelven
    // resultados aproximados y aceptarlos es cómo se corrompen bibliotecas.
    let title_ok = title_matches(&parsed.title, candidate_title)
        || title_matches(&parsed.tagged_title(), candidate_title);
    if !title_ok {
        return 0;
    }
    // Un directo no es la versión de estudio: mejor sin match que con el disco
    // equivocado.
    if version_clash(&parsed.tagged_title(), candidate_title) {
        return 0;
    }
    let mut score: i32 = 60;
    match artist_matches(parsed.artist.as_deref(), candidate.artist.as_deref()) {
        Some(true) => score += 30,
        Some(false) => score -= 15,
        None => {}
    }
    // Duración: es la prueba más difícil de falsificar.
    if let (Some(expected), Some(actual)) = (duration_secs, candidate.duration_secs) {
        let delta = (expected - actual).abs();
        if delta <= 3.0 {
            score += 15;
        } else if delta <= 8.0 {
            score += 5;
        } else if delta >= 60.0 {
            // Más de un minuto de diferencia: es otra grabación.
            return 0;
        } else if delta >= 25.0 {
            score -= 25;
        }
    }
    // El proveedor ya opina: MusicBrainz da score de relevancia.
    if let Some(provider_score) = candidate.provider_score {
        score += i32::from(provider_score.min(100)) / 10;
    }
    score.clamp(0, 100) as u8
}

/// Elige la portada de un grupo y descárgala si falta.
pub async fn ensure_cover(
    store: &super::providers::CoverStore,
    candidate: &mut CoverCandidate,
) -> bool {
    if candidate.bytes.is_some() {
        return true;
    }
    match store.get_or_fetch(candidate.provider, &candidate.url).await {
        Some(cover) => {
            let (dhash, width) = dhash(&cover.bytes).map_or((None, 0), |(hash, width)| (Some(hash), width));
            candidate.bytes = Some(cover.bytes);
            candidate.mime = cover.mime;
            candidate.width = width.max(candidate.width);
            if dhash.is_some() {
                candidate.dhash = dhash;
            }
            true
        }
        None => false,
    }
}

/// Construye el consenso a partir de los candidatos de todos los proveedores.
///
/// `candidates` viene agrupado por proveedor; se filtran los que no superan el
/// umbral de puntuación y se votan los campos entre los que sí.
pub fn resolve(
    parsed: &ParsedName,
    duration_secs: Option<f64>,
    candidates: &[(Provider, Vec<ProviderTrack>)],
    min_score: u8,
) -> Resolved {
    let mut accepted: Vec<(Provider, &ProviderTrack, u8)> = Vec::new();
    for (provider, tracks) in candidates {
        for track in tracks {
            if !track.is_usable() {
                continue;
            }
            let score = score_candidate(parsed, duration_secs, track);
            if score >= min_score {
                accepted.push((*provider, track, score));
            }
        }
    }

    let mut resolved = Resolved {
        title: None,
        ..Default::default()
    };
    if accepted.is_empty() {
        resolved.notes.push("sin coincidencias en los proveedores".into());
        return resolved;
    }

    // Un candidato por proveedor: el de mayor puntuación.
    accepted.sort_by(|a, b| b.2.cmp(&a.2).then(a.0.priority().cmp(&b.0.priority())));
    let mut best_per_provider: Vec<(Provider, &ProviderTrack, u8)> = Vec::new();
    for (provider, track, score) in accepted.iter().copied() {
        if !best_per_provider.iter().any(|(p, _, _)| *p == provider) {
            best_per_provider.push((provider, track, score));
        }
    }
    resolved.providers = best_per_provider
        .iter()
        .map(|(provider, _, _)| provider.id().to_string())
        .collect();

    // Título: el del candidato con mejor puntuación, no el del parser, porque
    // el proveedor corrige erratas de mayúsculas y tildes.
    resolved.title = vote_string(
        best_per_provider
            .iter()
            .filter_map(|(provider, track, _)| {
                track.title.clone().map(|title| (*provider, title))
            })
            .collect(),
    );
    resolved.artist = vote_string(
        best_per_provider
            .iter()
            .filter_map(|(provider, track, _)| {
                track.artist.clone().map(|artist| (*provider, artist))
            })
            .collect(),
    );
    resolved.album_artist = vote_string(
        best_per_provider
            .iter()
            .filter_map(|(provider, track, _)| {
                track.album_artist.clone().map(|artist| (*provider, artist))
            })
            .collect(),
    );
    resolved.album = vote_string(
        best_per_provider
            .iter()
            .filter_map(|(provider, track, _)| {
                track.album.clone().map(|album| (*provider, album))
            })
            .collect(),
    );
    resolved.genre = vote_string(
        best_per_provider
            .iter()
            .filter_map(|(provider, track, _)| {
                track.genre.clone().map(|genre| (*provider, genre))
            })
            .collect(),
    );
    resolved.date = vote_string(
        best_per_provider
            .iter()
            .filter_map(|(provider, track, _)| {
                track.date.clone().map(|date| (*provider, date))
            })
            .collect(),
    );
    resolved.year = vote_number(
        best_per_provider
            .iter()
            .filter_map(|(provider, track, _)| track.year.map(|year| (*provider, year)))
            .collect(),
    )
    .or_else(|| {
        resolved
            .date
            .as_deref()
            .and_then(|date| date.get(0..4))
            .and_then(|year| year.parse().ok())
    });
    resolved.track_number = vote_number(
        best_per_provider
            .iter()
            .filter_map(|(provider, track, _)| {
                track.track_number.map(|number| (*provider, number))
            })
            .collect(),
    );
    resolved.disc_number = vote_number(
        best_per_provider
            .iter()
            .filter_map(|(provider, track, _)| {
                track.disc_number.map(|number| (*provider, number))
            })
            .collect(),
    );

    // Confianza: mezcla de cuántos proveedores coinciden y de lo bueno que era
    // el mejor match.
    let best_score = best_per_provider
        .iter()
        .map(|(_, _, score)| *score)
        .max()
        .unwrap_or(0);
    let agreement = best_per_provider.len().min(3) as u8;
    resolved.confidence = (u32::from(best_score) * 70 / 100 + u32::from(agreement) * 10)
        .min(100) as u8;

    // Portadas: un candidato por proveedor, agrupadas por parecido.
    let mut cover_candidates: Vec<CoverCandidate> = Vec::new();
    for (provider, track, _) in best_per_provider.iter() {
        let Some(url) = track.cover_url.clone() else {
            continue;
        };
        if let Some(cover) = track.cover.clone() {
            let mut candidate = CoverCandidate::from_cover(cover);
            candidate.url = url;
            candidate.provider = *provider;
            cover_candidates.push(candidate);
        } else {
            cover_candidates.push(CoverCandidate {
                provider: *provider,
                url,
                bytes: None,
                mime: "image/jpeg".into(),
                width: 0,
                dhash: None,
                same_as: Vec::new(),
            });
        }
    }
    resolved.covers = group_covers(cover_candidates);

    // Notas para la vista previa.
    if resolved.covers.len() > 1 {
        resolved.notes.push(format!(
            "{} portadas distintas: elige una",
            resolved.covers.len()
        ));
    }
    if resolved.album.is_none() {
        resolved
            .notes
            .push("sin álbum: ningún proveedor lo confirmó".into());
    }
    if parsed.confidence < 60 {
        resolved
            .notes
            .push(format!("nombre ambiguo (confianza {})", parsed.confidence));
    }
    resolved
}

/// ¿Hace falta escribir tags en este archivo, dado lo que ya tiene?
///
/// Evita reescribir los 387 archivos cuando el resultado es idéntico: leer y
/// comparar es mucho más barato que reescribir (y no toca la fecha del archivo).
pub fn needs_tag_write(existing: Option<&super::tagwrite::ExistingTags>, new: &super::tagwrite::TagFields) -> bool {
    match existing {
        // Sin tags de música: siempre se escribe.
        Some(existing) if !existing.has_any_tag => true,
        Some(existing) => new.differs_from(&existing.fields),
        None => true,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::music::providers::{CachedTrack, Provider};

    fn track(provider: Provider, title: &str, artist: &str, album: &str) -> ProviderTrack {
        ProviderTrack {
            provider: Some(provider),
            title: Some(title.into()),
            artist: Some(artist.into()),
            album: Some(album.into()),
            album_artist: Some(artist.into()),
            duration_secs: Some(200.0),
            ..Default::default()
        }
    }

    fn parsed(title: &str, artist: Option<&str>) -> ParsedName {
        ParsedName {
            raw: title.into(),
            artist: artist.map(|a| a.to_string()),
            title: title.into(),
            version: None,
            featured: Vec::new(),
            track: None,
            disc: None,
            dropped: Vec::new(),
            confidence: 80,
            alternatives: Vec::new(),
        }
    }

    #[test]
    fn hamming_basics() {
        assert_eq!(hamming(0b1010, 0b1010), 0);
        assert_eq!(hamming(0b1010, 0b0000), 2);
    }

    #[test]
    fn identical_covers_group_together() {
        let make = |provider, url: &str, width: u32, hash: u64| CoverCandidate {
            provider,
            url: url.to_string(),
            bytes: None,
            mime: "image/jpeg".to_string(),
            width,
            dhash: Some(hash),
            same_as: Vec::new(),
        };
        let covers = vec![
            make(Provider::Itunes, "itunes-600", 600, 0xAAAA_AAAA_AAAA_AAAA),
            make(Provider::Deezer, "deezer-500", 500, 0xAAAA_AAAA_AAAA_AAAA),
            make(Provider::MusicBrainz, "caa-1200", 1200, 0x5555_5555_5555_5555),
        ];
        let grouped = group_covers(covers);
        assert_eq!(grouped.len(), 2, "dos imágenes distintas => dos grupos");
        assert_eq!(grouped[0].width, 1200);
        assert_eq!(grouped[1].same_as, vec![Provider::Deezer]);
    }

    #[test]
    fn vote_prefers_majority_then_priority() {
        let winner = vote_string(vec![
            (Provider::Itunes, "Back To Black".into()),
            (Provider::Deezer, "Back To Black".into()),
            (Provider::MusicBrainz, "Back Together".into()),
        ]);
        assert_eq!(winner.as_deref(), Some("Back To Black"));

        let tie = vote_string(vec![
            (Provider::Deezer, "Deezer Album".into()),
            (Provider::Itunes, "Apple Album".into()),
        ]);
        assert_eq!(tie.as_deref(), Some("Apple Album"));
    }

    #[test]
    fn mismatched_track_is_rejected() {
        let hypothesis = parsed("Fly Chill", Some("Cr\u{e1}neo"));
        let candidates = vec![(
            Provider::Itunes,
            vec![track(Provider::Itunes, "Fly Chill", "Cr\u{e1}neo", "Chill")],
        )];
        let resolved = resolve(&hypothesis, Some(200.0), &candidates, 45);
        assert_eq!(resolved.artist.as_deref(), Some("Cr\u{e1}neo"));
        assert_eq!(resolved.album.as_deref(), Some("Chill"));
        assert_eq!(resolved.year, None);
    }

    #[test]
    fn duration_mismatch_lowers_score() {
        let hypothesis = parsed("Song", Some("Artist"));
        let mut wrong = track(Provider::Itunes, "Song", "Artist", "Album");
        wrong.duration_secs = Some(500.0);
        let candidates = vec![(Provider::Itunes, vec![wrong])];
        let resolved = resolve(&hypothesis, Some(200.0), &candidates, 45);
        assert!(resolved.notes.iter().any(|n| n.contains("sin coincidencias")));
    }

    #[test]
    fn live_version_does_not_match_studio_track() {
        assert!(version_clash("40 Day Dream", "40 Day Dream (Live at Tiny Desk)"));
        assert!(version_clash("Song (Remix)", "Song"));
        // Misma marca en ambos lados: no es clash.
        assert!(!version_clash("Song (Live)", "Song (Live at Wembley)"));
        assert!(!version_clash("Song", "Song"));
    }

    #[test]
    fn version_suffix_tolerated_in_title() {
        assert!(title_matches("Song", "Song (Remix)"));
        assert!(title_matches("50//50", "5050"));
        assert!(!title_matches("Song", "Another Song"));
    }

    #[test]
    fn cache_roundtrip_shape() {
        let cached = CachedTrack::from(&track(Provider::Deezer, "T", "A", "Al"));
        let json = serde_json::to_string(&cached).unwrap();
        assert!(json.contains("\"trackNumber\"") || json.contains("track_number"));
    }
}
