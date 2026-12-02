//! Parseo de nombres de archivo y títulos de YouTube a campos de metadatos.
//!
//! El parser es deliberadamente *hipotético*: en vez de decidir un único
//! `(artista, título)` y equivocarse, devuelve varias hipótesis ordenadas. Los
//! backends de metadatos (iTunes/Deezer/MusicBrainz) confirman una de ellas, y
//! cuando ninguno lo hace se usa la de mayor puntuación.
//!
//! Reglas de oro:
//! - Nunca se inventan datos: un campo desconocido es `None`.
//! - El ruido solo se elimina cuando se reconoce (marcas de vídeo, `Prod. X`,
//!   `LETRA`, handles de canal). El material de versión (Remix, Live, Remaster)
//!   se conserva y se extrae aparte para no perderlo.
//! - Los separadores se normalizan, porque la biblioteca real mezcla `-`, `–`,
//!   `—`, `|`, `｜` y `⧸`.

use std::collections::HashSet;

/// Una lectura posible del nombre original.
#[derive(Debug, Clone, PartialEq)]
pub struct Hypothesis {
    pub artist: Option<String>,
    pub title: String,
    /// 0..100. Más alto = más plausible como lectura del nombre.
    pub score: u8,
}

/// Resultado del parseo: la mejor lectura más los campos derivados.
#[derive(Debug, Clone, PartialEq)]
pub struct ParsedName {
    /// Texto de entrada sin recortes (para mostrar el original).
    pub raw: String,
    pub artist: Option<String>,
    pub title: String,
    /// Marca de versión detectada: `Remix`, `Live at Wembley`, `4K Remaster`.
    pub version: Option<String>,
    /// Artistas invitados extraídos de `feat.` / `ft.`.
    pub featured: Vec<String>,
    /// Número de pista cuando el nombre lo trae (`08 Cráneo - …`).
    pub track: Option<u32>,
    pub disc: Option<u32>,
    /// Anotaciones reconocidas y descartadas (`Prod. Rels Beats`, `LETRA`).
    pub dropped: Vec<String>,
    /// 0..100. Confianza en `artist`/`title`.
    pub confidence: u8,
    /// Interpretaciones alternativas, de mayor a menor puntuación.
    pub alternatives: Vec<Hypothesis>,
}

impl ParsedName {
    /// Nombre canónico `Artista - Título` (sin extensión).
    pub fn display_name(&self) -> String {
        match self.artist.as_deref() {
            Some(artist) if !artist.is_empty() => format!("{artist} - {}", self.title),
            _ => self.title.clone(),
        }
    }

    /// Título con su marca de versión, para el tag `TITLE`.
    pub fn tagged_title(&self) -> String {
        match self.version.as_deref() {
            Some(version) if !self.title.to_lowercase().contains(&version.to_lowercase()) => {
                format!("{} ({version})", self.title)
            }
            _ => self.title.clone(),
        }
    }
}

// ---------------------------------------------------------------------------
// Normalización de separadores
// ---------------------------------------------------------------------------

/// Marcas que identifican un separador artista/título. ` - ` es el caso
/// dominante de la biblioteca real; el resto son variantes que aparecen.
const SPACED_SEPARATORS: [&str; 8] = [
    " - ", " | ", " // ", " /// ", " / ", " • ", " · ", " ~ ",
];

/// Caracteres que se usan como guion en la biblioteca real.
fn fold_dashes(input: &str) -> String {
    input
        .chars()
        .map(|c| match c {
            '\u{2010}' | '\u{2011}' | '\u{2012}' | '\u{2013}' | '\u{2014}' | '\u{2015}'
            | '\u{2212}' | '\u{fe58}' | '\u{fe63}' | '\u{ff0d}' => '-',
            _ => c,
        })
        .collect()
}

/// `｜` (barra fullwidth) y las runs de `⧸`/`⁄` son separadores cuando van
/// rodeadas de espacio. Sin espacio (`50⧸⧸50`) son parte del título.
fn fold_separators(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let chars: Vec<char> = input.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if matches!(
            c,
            '\u{ff5c}' | '\u{29f8}' | '\u{2044}' | '\u{ff0f}'
        ) {
            let is_pipey = c == '\u{ff5c}';
            let mut j = i;
            while j < chars.len()
                && matches!(chars[j], '\u{ff5c}' | '\u{29f8}' | '\u{2044}' | '\u{ff0f}')
            {
                j += 1;
            }
            let run = j - i;
            let before_space = i > 0 && chars[i - 1].is_whitespace();
            let after_space = j < chars.len() && chars[j].is_whitespace();
            if before_space || after_space || is_pipey {
                out.push_str(" | ");
            } else {
                for _ in 0..run {
                    out.push('/');
                }
            }
            i = j;
            continue;
        }
        out.push(c);
        i += 1;
    }
    out
}

fn collapse_ws(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut last_space = true;
    for ch in input.trim().chars() {
        if ch.is_whitespace() {
            if !last_space {
                out.push(' ');
                last_space = true;
            }
        } else {
            out.push(ch);
            last_space = false;
        }
    }
    out.trim().to_string()
}

/// Quita comillas decorativas de los extremos.
fn strip_decorative_quotes(input: &str) -> String {
    let mut value = input.trim().to_string();
    loop {
        let before = value.chars().count();
        for pair in [
            ('"', '"'),
            ('\'', '\''),
            ('\u{201c}', '\u{201d}'),
            ('\u{2018}', '\u{2019}'),
            ('\u{ff02}', '\u{ff02}'),
            ('\u{300c}', '\u{300d}'),
            ('\u{ab}', '\u{bb}'),
        ] {
            if value.starts_with(pair.0) && value.ends_with(pair.1) && value.chars().count() >= 2 {
                value = value
                    .trim_start_matches(pair.0)
                    .trim_end_matches(pair.1)
                    .trim()
                    .to_string();
            }
        }
        if value.chars().count() == before {
            break;
        }
    }
    value
}

// ---------------------------------------------------------------------------
// Ruido y anotaciones
// ---------------------------------------------------------------------------

/// Contenido entre paréntesis/corchetes que es solo una marca de vídeo.
const NOISE_GROUPS: [&str; 45] = [
    "audio",
    "video",
    "lyrics",
    "lyric",
    "letra",
    "letras",
    "official",
    "oficial",
    "hq",
    "hd",
    "4k",
    "2k",
    "8k",
    "1080p",
    "720p",
    "mv",
    "m/v",
    "visualizer",
    "visualiser",
    "music video",
    "video musical",
    "videoclip",
    "official video",
    "official audio",
    "official music video",
    "official lyric video",
    "lyric video",
    "lyrics video",
    "video oficial",
    "audio oficial",
    "color coded",
    "color coded lyrics",
    "eng sub",
    "sub español",
    "subtitulado",
    "subtitulada",
    "vertical video",
    "audio only",
    "single",
    "álbum",
    "oficial video",
    "letra oficial",
    "video letra",
    "con letra",
    "full album",
];

/// Fragmentos que, si aparecen, convierten el grupo en anotación descartable
/// aunque no sea una coincidencia exacta.
const NOISE_CONTAINS: [&str; 14] = [
    "official",
    "oficial",
    "prod.",
    "prod ",
    "produced by",
    "music video",
    "lyric",
    "letra",
    "subtitulad",
    "eng sub",
    "video oficial",
    "audio only",
    "visualizer",
    "color coded",
];

/// Palabras que delatan una versión y que hay que **conservar**.
const VERSION_MARKERS: [&str; 30] = [
    "remix",
    "remezcla",
    "remaster",
    "remastered",
    "remasterizado",
    "live",
    "en vivo",
    "directo",
    "acoustic",
    "acustico",
    "acústico",
    "unplugged",
    "extended",
    "radio edit",
    "edit",
    "bootleg",
    "cover",
    "instrumental",
    "karaoke",
    "demo",
    "sped up",
    "slowed",
    "nightcore",
    "rework",
    "vip",
    "dub",
    "version",
    "versión",
    "mix",
    "acapella",
];

fn is_noise_group(content: &str) -> bool {
    let flat = collapse_ws(&content.to_lowercase());
    if flat.is_empty() {
        return true;
    }
    if NOISE_GROUPS.contains(&flat.as_str()) {
        return true;
    }
    // `(Official Short Video Version HD)` es ruido puro aunque diga "version".
    if flat.contains("official") || flat.contains("oficial") {
        return true;
    }
    let has_version = VERSION_MARKERS.iter().any(|m| flat.contains(m));
    NOISE_CONTAINS.iter().any(|n| flat.contains(n)) && !has_version
}

fn is_version_group(content: &str) -> bool {
    let flat = content.to_lowercase();
    VERSION_MARKERS.iter().any(|m| flat.contains(m))
}

/// Separa un texto en: texto limpio (grupos de versión incluidos) y grupos
/// descartados. Recorre paréntesis y corchetes anidados de un solo nivel, que
/// es todo lo que aparece en la práctica.
fn strip_groups(input: &str, dropped: &mut Vec<String>) -> String {
    let mut out = String::with_capacity(input.len());
    let mut depth = 0usize;
    let mut buffer = String::new();
    for ch in input.chars() {
        match ch {
            '(' | '[' => {
                if depth == 0 {
                    buffer.clear();
                }
                depth += 1;
                if depth > 1 {
                    buffer.push(ch);
                }
            }
            ')' | ']' => {
                if depth == 0 {
                    out.push(ch);
                    continue;
                }
                depth -= 1;
                if depth == 0 {
                    let content = collapse_ws(&buffer);
                    if content.is_empty() {
                        out.push(' ');
                    } else if NOISE_CONTAINS
                        .iter()
                        .any(|n| content.to_lowercase().contains(n))
                        && (content.to_lowercase().contains("official")
                            || content.to_lowercase().contains("oficial"))
                    {
                        // `(Official Short Video Version HD)`: el "version" no
                        // lo salva, es una marca de vídeo.
                        dropped.push(content);
                        out.push(' ');
                    } else if is_version_group(&content) {
                        out.push_str(" (");
                        out.push_str(&content);
                        out.push(')');
                    } else if is_noise_group(&content) {
                        dropped.push(content);
                        out.push(' ');
                    } else {
                        out.push_str(" (");
                        out.push_str(&content);
                        out.push(')');
                    }
                }
            }
            _ => {
                if depth == 0 {
                    out.push(ch);
                } else {
                    buffer.push(ch);
                }
            }
        }
    }
    if depth > 0 && !buffer.is_empty() {
        out.push(' ');
        out.push_str(&buffer);
    }
    collapse_ws(&out)
}

/// Handles de canal pegados al final del título: `--CraneoMedia`,
/// ` - CanonicoMusic`, `@user`. Se recortan como cola.
fn strip_channel_handle(title: &str, dropped: &mut Vec<String>) -> String {
    let trimmed = title.trim_end();
    // `--Nombre`, `__Nombre`, `- Nombre` cuando el nombre parece un handle.
    for prefix in ["--", "__"] {
        if let Some(pos) = trimmed.rfind(prefix) {
            let tail = trimmed[pos + prefix.len()..].trim();
            let looks_like_handle = !tail.is_empty()
                && tail.chars().count() <= 30
                && tail.split_whitespace().count() <= 2
                && tail.chars().next().map(|c| c.is_uppercase()).unwrap_or(false);
            let before_is_boundary = pos == 0
                || trimmed[..pos]
                    .chars()
                    .next_back()
                    .map(|c| c.is_whitespace() || matches!(c, ')' | ']' | '|'))
                    .unwrap_or(true);
            if looks_like_handle && before_is_boundary && pos > 0 {
                dropped.push(tail.to_string());
                return trimmed[..pos].trim_end().to_string();
            }
        }
    }
    title.to_string()
}

/// Marcas que, al final del título, son ruido y no parte de la canción.
const TRAILING_NOISE: [&str; 22] = [
    "video oficial",
    "audio oficial",
    "official video",
    "official audio",
    "official music video",
    "official lyric video",
    "lyric video",
    "lyrics video",
    "video musical",
    "music video",
    "con letra",
    "letra oficial",
    "letra",
    "letras",
    "lyrics",
    "lyric",
    "subtitulado",
    "subtitulada",
    "eng sub",
    "sub español",
    "full album",
    "audio",
];

/// Quita marcas de ruido que quedan al final del título. Se aplica de derecha a
/// izquierda y en bucle, porque pueden venir encadenadas
/// (`Impacto video oficial LETRA`).
fn strip_trailing_noise(title: &str, dropped: &mut Vec<String>) -> String {
    let mut value = title.trim().to_string();
    loop {
        let lower = value.to_lowercase();
        let mut hit: Option<usize> = None;
        for marker in TRAILING_NOISE {
            if lower.ends_with(marker) {
                let start = value.len() - marker.len();
                // El corte debe caer en frontera de palabra.
                let boundary = start == 0
                    || value[..start]
                        .chars()
                        .next_back()
                        .map(|c| c.is_whitespace() || matches!(c, '-' | '|' | '(' | '['))
                        .unwrap_or(true);
                if boundary && start < value.len() {
                    hit = match hit {
                        Some(current) if current <= start => Some(current),
                        _ => Some(start),
                    };
                }
            }
        }
        match hit {
            Some(start) => {
                dropped.push(value[start..].trim().to_string());
                value = value[..start]
                    .trim_end_matches(|c: char| matches!(c, '-' | '|' | '_' | ','))
                    .trim()
                    .to_string();
            }
            None => break,
        }
        if value.is_empty() {
            break;
        }
    }
    value
}

/// Elimina colas de ruido que no van entre paréntesis: `| Prod. Made in M`,
/// `LETRA`, `--CraneoMedia`, `@handle`.
fn strip_noise_tail(input: &str, dropped: &mut Vec<String>) -> String {
    let mut parts: Vec<String> = Vec::new();
    for segment in input.split(" | ") {
        let segment = collapse_ws(segment);
        if segment.is_empty() {
            continue;
        }
        let lower = segment.to_lowercase();
        let looks_like_production = ["prod.", "prod ", "produced by"]
            .iter()
            .any(|n| lower.starts_with(n));
        let is_noise = NOISE_GROUPS.iter().any(|n| lower == *n)
            || looks_like_production
            || NOISE_CONTAINS
                .iter()
                .any(|n| lower.starts_with(n) && !VERSION_MARKERS.iter().any(|m| lower.contains(m)))
            || lower.starts_with('@')
            || lower.starts_with("--")
            // `GW013`, `OF2b2-029_4`: código de catálogo en mayúsculas y dígitos.
            || (segment.chars().count() <= 12
                && segment.chars().any(|c| c.is_ascii_digit())
                && !segment.chars().any(|c| c.is_ascii_lowercase()));
        if is_noise {
            dropped.push(segment);
        } else {
            parts.push(segment);
        }
    }
    let joined = parts.join(" | ");
    let cleaned = strip_groups(&joined, dropped);
    let mut value = cleaned;
    loop {
        let before = value.len();
        value = value
            .trim_end_matches(|c: char| matches!(c, '-' | '_' | '|' | '/' | '·' | '•' | ','))
            .trim()
            .to_string();
        if value.len() == before {
            break;
        }
    }
    strip_decorative_quotes(&value)
}

// ---------------------------------------------------------------------------
// Número de pista
// ---------------------------------------------------------------------------

/// `08 Cráneo - …` es pista 8; `40 Day Dream-…` es un título que empieza por
/// número. Se distingue por el delimitador explícito y por los ceros a la
/// izquierda.
fn split_track_prefix(input: &str) -> (Option<u32>, String) {
    let trimmed = input.trim_start();
    let digits: String = trimmed.chars().take_while(|c| c.is_ascii_digit()).collect();
    if digits.is_empty() || digits.len() > 3 {
        return (None, input.to_string());
    }
    let rest = &trimmed[digits.len()..];
    let number = match digits.parse::<u32>() {
        Ok(number) if number > 0 => number,
        _ => return (None, input.to_string()),
    };
    let leading_zero = digits.len() > 1 && digits.starts_with('0');

    // Delimitador explícito: `08.`, `08)`, `08 -`, `08-`, `08_`.
    let explicit = rest
        .chars()
        .next()
        .map(|c| matches!(c, '.' | ')' | '-' | '_' | ']'))
        .unwrap_or(false);
    if explicit {
        let after = rest
            .trim_start_matches(|c: char| matches!(c, '.' | ')' | '-' | '_' | ']' | ' '))
            .trim_start();
        if !after.is_empty()
            && after
                .chars()
                .next()
                .map(|c| c.is_alphabetic())
                .unwrap_or(false)
        {
            return (Some(number), after.to_string());
        }
        return (None, input.to_string());
    }

    // Solo espacio: manda la forma del trozo anterior al separador.
    if let Some(after) = rest.strip_prefix(' ') {
        let after = after.trim_start().to_string();
        let head = match after.find(" - ") {
            Some(pos) => &after[..pos],
            None => after.split(" | ").next().unwrap_or(&after),
        };
        let head_tokens = head.split_whitespace().count();
        // Un cero a la izquierda (`08`) casi nunca inicia un título.
        let confident = leading_zero || head_tokens == 1;
        if confident && !after.is_empty() {
            return (Some(number), after);
        }
    }
    (None, input.to_string())
}

// ---------------------------------------------------------------------------
// Separación artista / título
// ---------------------------------------------------------------------------

fn find_spaced_separator(input: &str) -> Option<(usize, usize)> {
    let mut best: Option<(usize, usize)> = None;
    for separator in SPACED_SEPARATORS {
        if let Some(pos) = input.find(separator) {
            if pos == 0 {
                continue;
            }
            if best.map(|(current, _)| pos < current).unwrap_or(true) {
                best = Some((pos, separator.len()));
            }
        }
    }
    // `Artist- Título` y `Artist -Título`: guion pegado a un solo lado.
    if best.is_none() {
        let chars: Vec<(usize, char)> = input.char_indices().collect();
        for (index, (pos, ch)) in chars.iter().enumerate() {
            if *ch != '-' || *pos == 0 || *pos + 1 >= input.len() {
                continue;
            }
            let before_space = index > 0 && chars[index - 1].1.is_whitespace();
            let after_space = chars.get(index + 1).map(|(_, c)| c.is_whitespace()).unwrap_or(false);
            if before_space != after_space {
                let left_tokens = input[..*pos].split_whitespace().count();
                if left_tokens <= 4 {
                    return Some((*pos, 1));
                }
            }
            // `Neon Indian-Psychic Chasms`: sin espacios en ningún lado, pero
            // dos trozos de 1..3 palabras con frontera de mayúscula.
            if !before_space && !after_space {
                let left = &input[..*pos];
                let right = &input[*pos + 1..];
                // `Day Dream` / `Edward Sharpe`: una palabra capitalizada antes
                // y a continuación un nombre propio (`The`, `Edward`) o un
                // título claramente corto.
                let left_tokens = left.split_whitespace().count();
                let right_first = right.split_whitespace().next().unwrap_or("");
                let left_ends_word = left
                    .chars()
                    .next_back()
                    .map(|c| c.is_alphanumeric())
                    .unwrap_or(false);
                let right_starts_upper = chars
                    .get(index + 1)
                    .map(|(_, c)| c.is_uppercase())
                    .unwrap_or(false);
                // Un artículo o preposición al arrancar la derecha delata que
                // a la izquierda está el título y a la derecha el artista.
                let right_is_namey = matches!(
                    right_first.to_lowercase().as_str(),
                    "the" | "los" | "las" | "el" | "la" | "de" | "dj" | "mc"
                ) || right_first.chars().next().map(|c| c.is_uppercase()).unwrap_or(false);
                if left_tokens >= 1
                    && left_tokens <= 3
                    && left_ends_word
                    && right_starts_upper
                    && right_is_namey
                {
                    return Some((*pos, 1));
                }
            }
        }
    }
    best
}

fn plausible_artist(value: &str) -> bool {
    let value = value.trim();
    if value.is_empty() || value.chars().count() > 60 {
        return false;
    }
    if value.split_whitespace().count() > 7 {
        return false;
    }
    // `02 - Manzana` no es un artista: es un trozo de título con pista. Pero
    // `40 Day Dream` sí lo es (empieza por número sin ser una pista).
    let first_token = value.split_whitespace().next().unwrap_or("");
    if !first_token.is_empty() && first_token.chars().all(|c| c.is_ascii_digit()) {
        let leading_zero = first_token.len() > 1 && first_token.starts_with('0');
        let mut rest = value[first_token.len()..].trim_start();
        let before = rest.len();
        rest = rest.trim_start_matches(['.', ')', '-', '_', ']']).trim_start();
        let starts_with_separator = rest.len() != before || first_token.len() > 1 && value[first_token.len()..].starts_with(['-', '.', ')']);
        if leading_zero || starts_with_separator {
            return false;
        }
    }
    let lower = value.to_lowercase();
    !NOISE_CONTAINS.iter().any(|n| lower.contains(n))
}

fn plausible_title(value: &str) -> bool {
    let value = value.trim();
    // `50//50` o `1984` también son títulos: basta con un alfanumérico.
    !value.is_empty() && value.chars().any(|c| c.is_alphanumeric())
}

fn split_candidates(input: &str) -> Vec<Hypothesis> {
    let mut out: Vec<Hypothesis> = Vec::new();
    let mut seen: HashSet<(String, String)> = HashSet::new();

    macro_rules! push {
        ($artist:expr, $title:expr, $score:expr) => {{
            let title = collapse_ws(AsRef::<str>::as_ref(&$title));
            if plausible_title(&title) {
                let artist: Option<String> = $artist
                    .map(|a: String| collapse_ws(&a))
                    .filter(|a| !a.is_empty() && plausible_artist(a));
                let key = (
                    artist.clone().unwrap_or_default().to_lowercase(),
                    title.to_lowercase(),
                );
                if seen.insert(key) {
                    out.push(Hypothesis {
                        artist,
                        title,
                        score: $score,
                    });
                }
            }
        }};
    }

    if let Some((pos, len)) = find_spaced_separator(input) {
        let left = input[..pos].trim();
        let right = input[pos + len..].trim();
        let left_tokens = left.split_whitespace().count();
        let mut score: u8 = if left_tokens <= 3 {
            90
        } else if left_tokens <= 6 {
            78
        } else {
            45
        };
        // `Título-Artista` con la derecha mucho más larga y empezando por
        // artículo: el reparto natural probablemente esté invertido.
        let right_first = right.split_whitespace().next().unwrap_or("").to_lowercase();
        let right_lower = format!(" {} ", right.to_lowercase());
        let right_names = matches!(right_first.as_str(), "the" | "los" | "las" | "el" | "la")
            || right_lower.contains(" and the ")
            || right_lower.contains(" & ");
        if right_names && left_tokens <= 3 && right.split_whitespace().count() > left_tokens {
            score = score.saturating_sub(40);
        }
        push!(Some(left.to_string()), right.to_string(), score);

        // Reparto alternativo cuando la izquierda es larga:
        // `Tema - Artista - Producción`.
        if left_tokens >= 2 {
            if let Some((pos2, len2)) = find_spaced_separator(right) {
                let inner_left = right[..pos2].trim();
                let inner_right = right[pos2 + len2..].trim();
                let combined = format!("{left} - {inner_left}");
                push!(Some(inner_left.to_string()), left.to_string(), 30);
                push!(Some(combined), inner_right.to_string(), 35);
            }
        }
        // Sin artista: todo el texto sirve para buscar en los backends.
        let mut trailing_hits: Vec<String> = Vec::new();
        let right_clean = strip_trailing_noise(right, &mut trailing_hits);
        let title_clean = strip_trailing_noise(right, &mut trailing_hits);
        if right_clean != right || title_clean != right {
            push!(Some(left.to_string()), right_clean.clone(), score.saturating_sub(2));
        }
        push!(None, input.replace(" | ", " "), 40);
        if left_tokens >= 2 && left_tokens <= 4 {
            push!(Some(right.to_string()), left.to_string(), 25);
        }
        // `40 Day Dream-Edward Sharpe…` no pasa por aquí porque el guion no
        // lleva espacios; pero `A & B - Título` sí: la derecha puede ser el
        // artista cuando la izquierda es una frase larga con `&`.
        if left.contains(" & ") && left_tokens >= 2 {
            push!(Some(right.to_string()), left.to_string(), 28);
        }
        return out;
    }

    // Sin separador: `alt-J (∆) Breezeblocks` → artista antes del paréntesis.
    if let Some(open) = input.find('(') {
        if open > 0 && input[open..].contains(')') {
            let left = input[..open].trim();
            let close = input[open..].find(')').map(|c| open + c).unwrap_or(input.len());
            let right = input[close + 1..].trim();
            push!(Some(left.to_string()), right.to_string(), 55);
        }
    }
    push!(None, input.to_string(), 50);
    out
}

/// `40 Day Dream-Edward Sharpe and the Magnetic Zeros`: guion sin espacios que
/// une un título con un nombre largo de artista. Se generan las dos lecturas y
/// decide la puntuación; el proveedor confirma después.
fn bare_hyphen_candidates(input: &str) -> Vec<Hypothesis> {
    let mut out = Vec::new();
    for (pos, ch) in input.char_indices() {
        if ch != '-' {
            continue;
        }
        let left = input[..pos].trim();
        let right = input[pos + 1..].trim();
        if left.is_empty() || right.is_empty() {
            continue;
        }
        let left_tokens = left.split_whitespace().count();
        let right_tokens = right.split_whitespace().count();
        if left_tokens < 2 || right_tokens < 2 {
            continue;
        }
        if !plausible_title(left) || !plausible_artist(right) {
            continue;
        }
        // Un artículo al arrancar la derecha, o un conector dentro (`… and the
        // …`, `… & …`), delata un nombre de banda: ahí está el artista.
        let right_first = right.split_whitespace().next().unwrap_or("").to_lowercase();
        let right_lower = format!(" {} ", right.to_lowercase());
        let namey = matches!(
            right_first.as_str(),
            "the" | "los" | "las" | "el" | "la" | "de" | "and" | "&"
        ) || right_lower.contains(" and the ")
            || right_lower.contains(" & ")
            || right_lower.contains(" and ");
        let score = if namey {
            95
        } else if left_tokens < right_tokens {
            70
        } else {
            40
        };
        out.push(Hypothesis {
            artist: Some(right.to_string()),
            title: left.to_string(),
            score,
        });
        out.push(Hypothesis {
            artist: Some(left.to_string()),
            title: right.to_string(),
            score: score.saturating_sub(5),
        });
    }
    out
}

// ---------------------------------------------------------------------------
// Versión y featuring
// ---------------------------------------------------------------------------

fn detect_version(title: &str) -> Option<String> {
    let mut depth = 0usize;
    let mut buffer = String::new();
    let mut groups: Vec<String> = Vec::new();
    for ch in title.chars() {
        match ch {
            '(' | '[' => {
                if depth == 0 {
                    buffer.clear();
                }
                depth += 1;
            }
            ')' | ']' => {
                if depth > 0 {
                    depth -= 1;
                    if depth == 0 && !buffer.trim().is_empty() {
                        groups.push(collapse_ws(&buffer));
                    }
                }
            }
            _ => {
                if depth > 0 {
                    buffer.push(ch);
                }
            }
        }
    }
    for group in &groups {
        if is_version_group(group) {
            return Some(group.clone());
        }
    }
    let lower = title.to_lowercase();
    for marker in ["live at", "live from", "en vivo", "remix", "remaster", "bootleg"] {
        if let Some(pos) = lower.find(marker) {
            let tail = title[pos..].trim().trim_end_matches([')', ']']).trim();
            if !tail.is_empty() && tail.split_whitespace().count() <= 8 {
                return Some(tail.to_string());
            }
        }
    }
    None
}

fn detect_featured(title: &str) -> Vec<String> {
    let lower = title.to_lowercase();
    let marker = ["feat.", "feat ", "ft.", "ft "]
        .iter()
        .filter_map(|m| lower.find(m).map(|pos| (pos, m.len())))
        .min();
    let Some((pos, len)) = marker else {
        return Vec::new();
    };
    let tail = &title[pos + len..];
    let tail = tail
        .split([')', ']', '|'])
        .next()
        .unwrap_or(tail)
        .trim()
        .trim_end_matches(['.', ',', ';'])
        .trim();
    if tail.is_empty() {
        return Vec::new();
    }
    tail.split(['&', ',', '/', ';'])
        .flat_map(|part| part.split(" and "))
        .map(collapse_ws)
        .filter(|part| !part.is_empty() && part.chars().count() <= 40)
        .collect()
}

// ---------------------------------------------------------------------------
// API pública
// ---------------------------------------------------------------------------

fn finalize(input: &str, mut hypotheses: Vec<Hypothesis>) -> ParsedName {
    let raw = collapse_ws(input);
    hypotheses.sort_by(|a, b| b.score.cmp(&a.score));
    let best = hypotheses.first().cloned().unwrap_or(Hypothesis {
        artist: None,
        title: raw.clone(),
        score: 10,
    });
    let alternatives: Vec<Hypothesis> = hypotheses
        .iter()
        .skip(1)
        .filter(|h| h.title != best.title || h.artist != best.artist)
        .take(4)
        .cloned()
        .collect();
    let version = detect_version(&best.title);
    let featured = detect_featured(&best.title);
    ParsedName {
        raw,
        artist: best.artist,
        title: best.title,
        version,
        featured,
        track: None,
        disc: None,
        dropped: Vec::new(),
        confidence: best.score,
        alternatives,
    }
}

/// Parsea el *stem* de un archivo (`Artist - Song (Remix)`, sin extensión).
pub fn parse_file_stem(stem: &str) -> ParsedName {
    let mut dropped: Vec<String> = Vec::new();
    let folded = fold_separators(&fold_dashes(stem));
    let (track, without_track) = split_track_prefix(&folded);
    let cleaned = strip_noise_tail(&without_track, &mut dropped);

    let mut hypotheses = split_candidates(&cleaned);
    hypotheses.extend(bare_hyphen_candidates(&cleaned));
    let mut parsed = finalize(&cleaned, hypotheses);
    parsed.raw = collapse_ws(stem);
    parsed.track = track;
    let mut trailing: Vec<String> = Vec::new();
    parsed.title = strip_channel_handle(&parsed.title, &mut trailing);
    parsed.title = strip_trailing_noise(&parsed.title, &mut trailing);
    if parsed.title.is_empty() {
        parsed.title = parsed.raw.clone();
    }
    dropped.extend(trailing);
    if let Some(version) = detect_version(&parsed.title) {
        parsed.version = Some(version);
    }
    parsed.dropped = dropped;
    parsed.artist = parsed
        .artist
        .map(|artist| strip_decorative_quotes(&artist))
        .filter(|artist| !artist.is_empty());
    parsed.title = strip_decorative_quotes(&parsed.title);
    if parsed.title.is_empty() {
        parsed.title = parsed.raw.clone();
        parsed.confidence = 10;
    }
    parsed
}

/// Parsea un título de YouTube usando el canal como pista de artista.
pub fn parse_youtube(title: &str, channel: Option<&str>) -> ParsedName {
    let mut dropped: Vec<String> = Vec::new();
    let folded = fold_separators(&fold_dashes(title));
    let (track, without_track) = split_track_prefix(&folded);
    let cleaned = strip_noise_tail(&without_track, &mut dropped);
    let mut hypotheses = split_candidates(&cleaned);
    hypotheses.extend(bare_hyphen_candidates(&cleaned));

    // El canal solo decide cuando el título no trae artista:
    // `One More Time` subido por `DaftPunkVEVO`.
    if let Some(channel_name) = channel.and_then(channel_artist) {
        let title_only = hypotheses
            .iter()
            .find(|h| h.artist.is_none())
            .map(|h| h.title.clone())
            .unwrap_or_else(|| cleaned.clone());
        hypotheses.push(Hypothesis {
            artist: Some(channel_name),
            title: title_only,
            score: 70,
        });
    }

    let mut parsed = finalize(&cleaned, hypotheses);
    parsed.raw = collapse_ws(title);
    parsed.track = track;
    parsed.dropped = dropped;
    parsed
}

/// `DaftPunkVEVO` → `Daft Punk`; `Daft Punk - Topic` → `Daft Punk`.
pub fn channel_artist(channel: &str) -> Option<String> {
    let mut name = channel.trim();
    if name.is_empty()
        || name.eq_ignore_ascii_case("youtube")
        || name.eq_ignore_ascii_case("topic")
        || name.eq_ignore_ascii_case("various artists")
    {
        return None;
    }
    if let Some(stripped) = name.strip_suffix(" - Topic") {
        name = stripped.trim();
    } else if let Some(stripped) = name.strip_suffix("VEVO") {
        name = stripped.trim();
    } else if let Some(stripped) = name.strip_suffix("VEVO_") {
        name = stripped.trim();
    }
    // `DaftPunk` → `Daft Punk`, sin romper `ABBA` ni `alt-J`.
    let mut spaced = String::with_capacity(name.len());
    let mut prev_lower = false;
    for ch in name.chars() {
        if prev_lower && ch.is_uppercase() {
            spaced.push(' ');
        }
        spaced.push(ch);
        prev_lower = ch.is_lowercase();
    }
    let spaced = collapse_ws(&spaced);
    if spaced.chars().count() < 2 {
        None
    } else {
        Some(strip_decorative_quotes(&spaced))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::music::fixtures::REAL_LIBRARY_NAMES;

    fn p(stem: &str) -> ParsedName {
        parse_file_stem(stem)
    }

    #[test]
    fn track_prefix_and_prod_credit() {
        let parsed = p("08 Cráneo - Fly Chill (Prod. Rels Beats)");
        assert_eq!(parsed.artist.as_deref(), Some("Cráneo"));
        assert_eq!(parsed.title, "Fly Chill");
        assert_eq!(parsed.track, Some(8));
        assert!(parsed
            .dropped
            .iter()
            .any(|d| d.to_lowercase().contains("prod")));
    }

    #[test]
    fn dotted_track_prefix() {
        let parsed = p("08. Lasser - Okay | Prod. Made in M & Juan RIOS");
        assert_eq!(parsed.artist.as_deref(), Some("Lasser"));
        assert_eq!(parsed.title, "Okay");
        assert_eq!(parsed.track, Some(8));
    }

    #[test]
    fn title_starting_with_number_is_not_a_track() {
        let parsed = p("40 Day Dream-Edward Sharpe and the Magnetic Zeros");
        // No hay número de pista: `40` inicia el título.
        assert_eq!(parsed.track, None);
        assert_eq!(parsed.title, "40 Day Dream");
        assert_eq!(
            parsed.artist.as_deref(),
            Some("Edward Sharpe and the Magnetic Zeros")
        );
        assert_eq!(
            parsed.display_name(),
            "Edward Sharpe and the Magnetic Zeros - 40 Day Dream"
        );
    }

    #[test]
    fn en_dash_separator() {
        let parsed = p("Canserbero \u{2013} Stupid Love Story");
        assert_eq!(parsed.artist.as_deref(), Some("Canserbero"));
        assert_eq!(parsed.title, "Stupid Love Story");
    }

    #[test]
    fn fullwidth_pipe_separator() {
        let parsed = p("Lily Allen \u{ff5c} Smile");
        assert_eq!(parsed.artist.as_deref(), Some("Lily Allen"));
        assert_eq!(parsed.title, "Smile");
    }

    #[test]
    fn decorative_quotes_removed() {
        let parsed = p("Mac DeMarco \u{29f8}\u{29f8} \u{ff02}My Kind of Woman\u{ff02}");
        assert_eq!(parsed.artist.as_deref(), Some("Mac DeMarco"));
        assert_eq!(parsed.title, "My Kind of Woman");
    }

    #[test]
    fn bare_slash_inside_title_survives() {
        let parsed = p("Vantage - 50\u{29f8}\u{29f8}50");
        assert_eq!(parsed.artist.as_deref(), Some("Vantage"));
        assert_eq!(parsed.title, "50//50");
    }

    #[test]
    fn hyphen_glued_to_one_side() {
        let parsed = p("Hombres G- Si yo no te tengo a ti");
        assert_eq!(parsed.artist.as_deref(), Some("Hombres G"));
        assert_eq!(parsed.title, "Si yo no te tengo a ti");
        let parsed = p("Neon Indian-Psychic Chasms");
        assert_eq!(parsed.artist.as_deref(), Some("Neon Indian"));
        assert_eq!(parsed.title, "Psychic Chasms");
    }

    #[test]
    fn channel_suffix_noise_dropped() {
        let parsed = p("Crnec & Kraf - ON AIR (Prod. Juan RÍOS) --CraneoMedia");
        assert_eq!(parsed.artist.as_deref(), Some("Crnec & Kraf"));
        assert_eq!(parsed.title, "ON AIR");
    }

    #[test]
    fn version_marker_preserved() {
        let parsed = p("Rick Astley - Never Gonna Give You Up (4K Remaster)");
        assert_eq!(parsed.title, "Never Gonna Give You Up (4K Remaster)");
        assert_eq!(parsed.version.as_deref(), Some("4K Remaster"));
        let parsed = p("Artist - Song (Live at Wembley)");
        assert_eq!(parsed.title, "Song (Live at Wembley)");
    }

    #[test]
    fn official_video_dropped() {
        let parsed = p("Daft Punk - One More Time (Official Video)");
        assert_eq!(parsed.title, "One More Time");
        assert_eq!(parsed.version, None);
    }

    #[test]
    fn featured_artists_extracted() {
        let parsed = p("Cráneo - Shin Chan (ft. Bejo) | Prod. Made in M");
        assert_eq!(parsed.artist.as_deref(), Some("Cráneo"));
        assert!(parsed.featured.iter().any(|f| f == "Bejo"), "{:?}", parsed.featured);
    }

    #[test]
    fn letras_marker_dropped() {
        let parsed = p("Antonio Elias - 16. Morrigan (Regresa a mis brazos) TINO EL PINGUINO LETRA");
        assert_eq!(parsed.artist.as_deref(), Some("Antonio Elias"));
        assert!(parsed.title.starts_with("16. Morrigan"), "{}", parsed.title);
        assert!(!parsed.title.to_lowercase().contains("letra"));
    }

    #[test]
    fn youtube_channel_as_artist() {
        let parsed = parse_youtube("One More Time", Some("DaftPunkVEVO"));
        assert_eq!(parsed.artist.as_deref(), Some("Daft Punk"));
        assert_eq!(parsed.title, "One More Time");
        let parsed = parse_youtube("His Heart", Some("kensuke ushio - Topic"));
        assert_eq!(parsed.artist.as_deref(), Some("kensuke ushio"));
    }

    #[test]
    fn youtube_title_wins_over_channel() {
        let parsed = parse_youtube(
            "Amy Winehouse - You Know I'm No Good",
            Some("AmyWinehouseVEVO"),
        );
        assert_eq!(parsed.artist.as_deref(), Some("Amy Winehouse"));
        assert_eq!(parsed.title, "You Know I'm No Good");
    }

    /// Invariantes sobre los 387 nombres reales: ningún nombre puede producir un
    /// título vacío ni arrastrar ruido conocido. Es la red contra regresiones.
    #[test]
    fn real_library_invariants() {
        let mut failures: Vec<String> = Vec::new();
        let mut with_artist = 0usize;
        let total = REAL_LIBRARY_NAMES
            .lines()
            .filter(|l| !l.trim().is_empty())
            .count();
        for line in REAL_LIBRARY_NAMES.lines() {
            let line = line.trim();
            if line.is_empty() {
                continue;
            }
            let parsed = parse_file_stem(line);
            let title = parsed.title.trim().to_string();
            if title.is_empty() {
                failures.push(format!("{line}: título vacío"));
            }
            if parsed.artist.is_some() {
                with_artist += 1;
            }
            for bad in [
                "official video",
                "official audio",
                "video oficial",
                "(official",
                "[official",
                " letra",
            ] {
                if title.to_lowercase().contains(bad) {
                    failures.push(format!("{line}: ruido `{bad}` en `{title}`"));
                }
            }
            // Un guion decorativo es aceptable (`-Hours-` es el nombre real de
            // la canción), pero un separador pegado al espacio sí es un fallo.
            if title.starts_with("- ") || title.ends_with(" -") || title == "-" {
                failures.push(format!("{line}: separador colgando en `{title}`"));
            }
            if title.contains("  ") {
                failures.push(format!("{line}: espacios dobles en `{title}`"));
            }
            for hypothesis in parsed.alternatives.iter() {
                if hypothesis.title.trim().is_empty() {
                    failures.push(format!("{line}: hipótesis sin título"));
                }
            }
        }
        assert!(
            failures.is_empty(),
            "{} fallos:\n{}",
            failures.len(),
            failures.join("\n")
        );
        assert!(
            with_artist * 2 >= total,
            "solo {with_artist}/{total} nombres con artista"
        );
    }

    /// El artista elegido nunca debe llevarse el número de pista dentro.
    #[test]
    fn artist_never_keeps_track_number() {
        for line in REAL_LIBRARY_NAMES.lines() {
            let line = line.trim();
            if line.is_empty() {
                continue;
            }
            let parsed = parse_file_stem(line);
            if let Some(artist) = parsed.artist.as_deref() {
                let first = artist.split_whitespace().next().unwrap_or("");
                // Solo es un fallo si el número es una pista: cero a la
                // izquierda o separador pegado (`08.`, `08-`). `40 Day Dream`
                // empieza por número y es legítimo.
                let numeric = !first.is_empty() && first.chars().all(|c| c.is_ascii_digit());
                if numeric {
                    let leading_zero = first.len() > 1 && first.starts_with('0');
                    let after = &artist[first.len()..];
                    let glued = after.starts_with(['.', '-', ')', '_']);
                    assert!(
                        !leading_zero && !glued,
                        "`{line}` → artista `{artist}`"
                    );
                }
            }
        }
    }

    #[test]
    #[ignore = "depuración manual: cargo test -- --ignored --nocapture"]
    fn debug_dump_names() {
        for name in [
            "ADANOWSKY (Adan Jodorowsky) - ME SIENTO SOLO",
            "Paris is a Ghost Town (Don\u{2019}t Look Back) - French House & Nu-Disco (from Velvet Voyage Mix)",
            "Tove Lo - Habits (Stay High) - Hippie Sabotage Remix",
            "Lng-SHT - Revista 19-02 - Manzana-Pi\u{f1}a (Produce Barzo)",
            "Enjambre - Impacto video oficial",
            "Martin Solveig & Dragonette - Hello (Official Short Video Version HD)",
            "Antonio Elias - Tino El Pinguino Hay algo que todo lo mueve LETRA",
            "40 Day Dream-Edward Sharpe and the Magnetic Zeros",
        ] {
            let parsed = parse_file_stem(name);
            println!("IN   {name}");
            println!("  A  {:?}", parsed.artist);
            println!("  T  {:?}", parsed.title);
            println!("  S  {}", parsed.confidence);
            for alt in &parsed.alternatives {
                println!("  alt {} | {:?} | {}", alt.score, alt.artist, alt.title);
            }
        }
    }

    #[test]
    fn display_name_is_canonical() {
        let parsed = p("08 Cráneo - Fly Chill (Prod. Rels Beats)");
        assert_eq!(parsed.display_name(), "Cráneo - Fly Chill");
        let parsed = p("Alone");
        assert_eq!(parsed.display_name(), "Alone");
    }
}
