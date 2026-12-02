//! Lectura y escritura de tags con `lofty`, en Rust puro (sin ffmpeg).
//!
//! Soporta m4a/mp4 (átomos iTunes), mp3 (ID3v2), flac, opus/ogg y wav. La
//! portada se embebe como imagen frontal.
//!
//! Estrategia de escritura: se lee el archivo, se modifica el tag genérico de
//! `lofty`, se guarda **sobre una copia temporal** y solo si eso tiene éxito se
//! reemplaza el original. Un fallo a medias nunca deja un archivo corrupto.

use std::path::{Path, PathBuf};

use lofty::{
    config::WriteOptions,
    file::TaggedFileExt,
    picture::{MimeType, Picture, PictureType},
    prelude::{Accessor, ItemKey, TagExt},
    probe::Probe,
    tag::{Tag, TagType},
};

/// Campos que se escriben en el archivo.
#[derive(Debug, Clone, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TagFields {
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub year: Option<u32>,
    /// Fecha completa (`2006-10-27`). Se prefiere sobre `year` cuando existe.
    pub date: Option<String>,
    pub track_number: Option<u32>,
    pub track_total: Option<u32>,
    pub disc_number: Option<u32>,
    pub disc_total: Option<u32>,
    pub genre: Option<String>,
    pub comment: Option<String>,
    /// Portada: bytes ya descargados y su MIME declarado.
    pub cover: Option<(Vec<u8>, String)>,
}

impl TagFields {
    pub fn is_empty(&self) -> bool {
        self.title.is_none()
            && self.artist.is_none()
            && self.album.is_none()
            && self.album_artist.is_none()
            && self.year.is_none()
            && self.date.is_none()
            && self.track_number.is_none()
            && self.disc_number.is_none()
            && self.genre.is_none()
            && self.cover.is_none()
    }

    /// ¿Hay algo distinto entre `self` (nuevo) y `current` (en disco)?
    /// Los `None` de `self` no borran: no cuentan como diferencia.
    pub fn differs_from(&self, current: &TagFields) -> bool {
        let text = |new: &Option<String>, old: &Option<String>| {
            new.as_deref().map(|value| Some(value) != old.as_deref()) == Some(true)
        };
        text(&self.title, &current.title)
            || text(&self.artist, &current.artist)
            || text(&self.album, &current.album)
            || text(&self.album_artist, &current.album_artist)
            || text(&self.genre, &current.genre)
            || text(&self.date, &current.date)
            || (self.year.is_some() && self.year != current.year)
            || (self.track_number.is_some() && self.track_number != current.track_number)
            || (self.disc_number.is_some() && self.disc_number != current.disc_number)
            || (self.cover.is_some() && current.cover.is_none())
    }
}

/// Lo que el archivo ya tenía, para el manifiesto de reversión.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct ExistingTags {
    pub fields: TagFields,
    /// Tiene tags de música (no solo `encoder=Lavf`).
    pub has_any_tag: bool,
}

fn mime_for(bytes: &[u8], declared: &str) -> MimeType {
    let declared = declared.trim().to_lowercase();
    if declared.contains("png") || bytes.starts_with(&[0x89, b'P', b'N', b'G']) {
        return MimeType::Png;
    }
    if declared.contains("gif") || bytes.starts_with(b"GIF8") {
        return MimeType::Gif;
    }
    if declared.contains("bmp") || bytes.starts_with(b"BM") {
        return MimeType::Bmp;
    }
    MimeType::Jpeg
}

/// Lee los tags actuales. `None` si el archivo no se puede abrir.
pub fn read(path: &Path) -> Option<ExistingTags> {
    let tagged = Probe::open(path).ok()?.read().ok()?;
    let tag = tagged.primary_tag().or_else(|| tagged.first_tag());
    let fields = match tag {
        Some(tag) => TagFields {
            title: tag.title().map(|v| v.to_string()),
            artist: tag.artist().map(|v| v.to_string()),
            album: tag.album().map(|v| v.to_string()),
            album_artist: tag.get_string(ItemKey::AlbumArtist).map(|v| v.to_string()),
            year: tag.date().map(|date| u32::from(date.year)),
            date: tag.date().map(|date| date.to_string()).filter(|d| !d.is_empty()),
            track_number: tag.track(),
            track_total: tag.track_total(),
            disc_number: tag.disk(),
            disc_total: tag.disk_total(),
            genre: tag.genre().map(|v| v.to_string()),
            comment: tag.comment().map(|v| v.to_string()),
            cover: tag.pictures().first().map(|picture| {
                (
                    picture.data().to_vec(),
                    picture
                        .mime_type()
                        .map(|mime| mime.as_str().to_string())
                        .unwrap_or_else(|| "image/jpeg".into()),
                )
            }),
        },
        None => TagFields::default(),
    };
    let has_any_tag =
        fields.title.is_some() || fields.artist.is_some() || fields.album.is_some() || fields.cover.is_some();
    Some(ExistingTags {
        fields,
        has_any_tag,
    })
}

/// Tipo de tag a escribir según el contenedor.
fn tag_type_for(path: &Path) -> TagType {
    match path
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_lowercase())
        .as_deref()
    {
        Some("mp3") => TagType::Id3v2,
        Some("flac") | Some("opus") | Some("ogg") => TagType::VorbisComments,
        Some("wav") => TagType::Id3v2,
        // m4a/mp4/m4b y el resto de contenedores MP4.
        _ => TagType::Mp4Ilst,
    }
}

/// Convierte `2006-10-27` en un `Timestamp` de lofty.
fn timestamp_from(date: &str, year: Option<u32>) -> Option<lofty::tag::items::Timestamp> {
    let trimmed = date.trim();
    let mut parts = trimmed.split(['-', 'T', ' ']);
    let parsed_year = parts
        .next()
        .and_then(|y| y.parse::<u16>().ok())
        .or_else(|| year.and_then(|y| u16::try_from(y).ok()))?;
    let month = parts.next().and_then(|m| m.parse::<u8>().ok());
    let day = parts.next().and_then(|d| d.parse::<u8>().ok());
    Some(lofty::tag::items::Timestamp {
        year: parsed_year,
        month,
        day,
        hour: None,
        minute: None,
        second: None,
    })
}

/// Escribe los campos en `path`, preservando lo que no se especifica.
pub fn write(path: &Path, fields: &TagFields) -> Result<(), String> {
    let tagged = Probe::open(path)
        .map_err(|e| format!("no se pudo abrir: {e}"))?
        .read()
        .map_err(|e| format!("no se pudo leer: {e}"))?;
    let tag_type = tagged
        .primary_tag()
        .map(|tag| tag.tag_type())
        .unwrap_or_else(|| tag_type_for(path));
    let mut tag = tagged.tag(tag_type).cloned().unwrap_or_else(|| Tag::new(tag_type));

    if let Some(value) = fields.title.as_deref() {
        tag.set_title(value.to_string());
    }
    if let Some(value) = fields.artist.as_deref() {
        tag.set_artist(value.to_string());
    }
    if let Some(value) = fields.album.as_deref() {
        tag.set_album(value.to_string());
    }
    if let Some(value) = fields.album_artist.as_deref() {
        tag.insert_text(ItemKey::AlbumArtist, value.to_string());
    }
    if let Some(value) = fields.genre.as_deref() {
        tag.set_genre(value.to_string());
    }
    if let Some(value) = fields.comment.as_deref() {
        tag.set_comment(value.to_string());
    }
    // Fecha: `date` manda; si solo hay año, se escribe igual.
    if let Some(date) = fields.date.as_deref().or(fields.year.map(|_| "").filter(|_| false)) {
        if let Some(timestamp) = timestamp_from(date, fields.year) {
            tag.set_date(timestamp);
            tag.insert_text(ItemKey::Year, i32::from(timestamp.year).to_string());
        }
    } else if let Some(year) = fields.year {
        if let Some(timestamp) = timestamp_from("", Some(year)) {
            tag.set_date(timestamp);
            tag.insert_text(ItemKey::Year, year.to_string());
        }
    }
    if let Some(number) = fields.track_number {
        tag.set_track(number);
    }
    if let Some(total) = fields.track_total {
        tag.set_track_total(total);
    }
    if let Some(number) = fields.disc_number {
        tag.set_disk(number);
    }
    if let Some(total) = fields.disc_total {
        tag.set_disk_total(total);
    }
    if let Some((bytes, mime)) = fields.cover.as_ref() {
        // Una sola portada frontal: sustituye la que hubiera.
        tag.remove_picture_type(PictureType::CoverFront);
        let picture = Picture::unchecked(bytes.clone())
            .pic_type(PictureType::CoverFront)
            .mime_type(mime_for(bytes, mime))
            .build();
        tag.push_picture(picture);
    }

    let temp = temp_path(path);
    std::fs::copy(path, &temp).map_err(|e| format!("no se pudo preparar la copia: {e}"))?;
    match tag.save_to_path(&temp, WriteOptions::default()) {
        Ok(()) => {
            std::fs::rename(&temp, path).map_err(|e| {
                let _ = std::fs::remove_file(&temp);
                format!("no se pudo reemplazar el archivo: {e}")
            })
        }
        Err(e) => {
            let _ = std::fs::remove_file(&temp);
            Err(format!("no se pudo escribir el tag: {e}"))
        }
    }
}

fn temp_path(path: &Path) -> PathBuf {
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_else(|| "track".into());
    path.with_file_name(format!("{name}.isytmp"))
}

/// Extrae la portada embebida (para mostrarla en la vista previa).
/// La usa `music_parse_name` y el plan cuando el archivo ya trae arte.
pub fn read_cover(path: &Path) -> Option<(Vec<u8>, String)> {
    read(path).and_then(|existing| existing.fields.cover)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Genera un m4a mínimo con `ffmpeg` para probar la escritura de verdad.
    fn fixture_m4a(dir: &Path) -> Option<PathBuf> {
        let path = dir.join("fixture.m4a");
        let status = std::process::Command::new("ffmpeg")
            .args([
                "-v",
                "quiet",
                "-y",
                "-f",
                "lavfi",
                "-i",
                "sine=frequency=440:duration=1",
                "-c:a",
                "aac",
                "-b:a",
                "64k",
            ])
            .arg(&path)
            .status()
            .ok()?;
        if status.success() && path.exists() {
            Some(path)
        } else {
            None
        }
    }

    #[test]
    fn write_and_read_m4a_tags() {
        let dir = std::env::temp_dir().join(format!("isymusic_tag_test_{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let Some(path) = fixture_m4a(&dir) else {
            let _ = std::fs::remove_dir_all(&dir);
            return;
        };

        let before = read(&path).expect("leer antes");
        assert!(!before.has_any_tag, "un m4a recién hecho no trae tags");

        let fields = TagFields {
            title: Some("Fly Chill".into()),
            artist: Some("Cráneo".into()),
            album: Some("Chill".into()),
            album_artist: Some("Cráneo".into()),
            year: Some(2019),
            track_number: Some(8),
            disc_number: Some(1),
            genre: Some("Hip-Hop".into()),
            ..Default::default()
        };
        write(&path, &fields).expect("escribir tags");

        let after = read(&path).expect("leer después");
        assert!(after.has_any_tag);
        assert_eq!(after.fields.title.as_deref(), Some("Fly Chill"));
        assert_eq!(after.fields.artist.as_deref(), Some("Cráneo"));
        assert_eq!(after.fields.album.as_deref(), Some("Chill"));
        assert_eq!(after.fields.year, Some(2019));
        assert_eq!(after.fields.track_number, Some(8));
        assert_eq!(after.fields.genre.as_deref(), Some("Hip-Hop"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn cover_survives_roundtrip() {
        let dir = std::env::temp_dir().join(format!("isymusic_cover_test_{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let Some(path) = fixture_m4a(&dir) else {
            let _ = std::fs::remove_dir_all(&dir);
            return;
        };
        let jpeg = {
            let mut bytes = vec![0xFF, 0xD8, 0xFF, 0xE0];
            bytes.extend(std::iter::repeat_n(0u8, 64));
            bytes.extend([0xFF, 0xD9]);
            bytes
        };
        let fields = TagFields {
            title: Some("With Cover".into()),
            cover: Some((jpeg.clone(), "image/jpeg".into())),
            ..Default::default()
        };
        write(&path, &fields).expect("escribir con portada");
        let cover = read_cover(&path).expect("la portada debe leerse");
        assert_eq!(cover.0.len(), jpeg.len());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn differs_from_detects_changes() {
        let current = TagFields {
            title: Some("A".into()),
            artist: Some("B".into()),
            ..Default::default()
        };
        let same = current.clone();
        assert!(!same.differs_from(&current));
        let changed = TagFields {
            artist: Some("C".into()),
            ..current.clone()
        };
        assert!(changed.differs_from(&current));
        // `None` no borra: no cuenta como diferencia.
        assert!(!TagFields::default().differs_from(&current));
    }

    #[test]
    fn tag_type_matches_container() {
        assert_eq!(tag_type_for(Path::new("a.mp3")), TagType::Id3v2);
        assert_eq!(tag_type_for(Path::new("a.flac")), TagType::VorbisComments);
        assert_eq!(tag_type_for(Path::new("a.m4a")), TagType::Mp4Ilst);
        assert_eq!(tag_type_for(Path::new("a.opus")), TagType::VorbisComments);
    }

    #[test]
    fn timestamp_parses_partial_dates() {
        let full = timestamp_from("2006-10-27", None).unwrap();
        assert_eq!(full.year, 2006);
        assert_eq!(full.month, Some(10));
        assert_eq!(full.day, Some(27));
        let year_only = timestamp_from("", Some(1994)).unwrap();
        assert_eq!(year_only.year, 1994);
        assert_eq!(year_only.month, None);
    }
}
