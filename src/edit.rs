use std::path::{Path, PathBuf};

use axum::extract::Multipart;
use axum::http::{HeaderMap, StatusCode};
use lofty::config::WriteOptions;
use lofty::file::TaggedFileExt;
use lofty::picture::{MimeType, Picture, PictureType};
use lofty::read_from_path;
use lofty::tag::{Accessor, TagExt};
use tokio::sync::Mutex;

use crate::{Track, safe_path, scan_folder};

const MUSIC: &str = "Test";
const BACKUP: &str = "Backup";

// Пропускает правки по одной, чтобы две не писали в один файл
static ONE_AT_A_TIME: Mutex<()> = Mutex::const_new(());

type Problem = (StatusCode, String);

fn problem(text: impl ToString) -> Problem {
    (StatusCode::BAD_REQUEST, text.to_string())
}

#[derive(Default)]
struct Changes {
    file: String,
    title: String,
    artist: String,
    album: String,
    cover: Option<Vec<u8>>,
}

pub async fn edit(headers: HeaderMap, form: Multipart) -> Result<StatusCode, Problem> {
    if !headers.contains_key("x-locals") {
        return Err((StatusCode::FORBIDDEN, "Forbidden".to_string()));
    }

    let changes = read_form(form).await?;
    let _turn = ONE_AT_A_TIME.lock().await;

    let tracks = scan_folder(MUSIC);
    let song = tracks
        .iter()
        .find(|t| t.file == changes.file)
        .ok_or_else(|| problem("Song not found"))?;

    // Альбом и обложку меняем у всех песен альбома
    for t in tracks.iter().filter(|t| same_album(t, song)) {
        save(t, &changes).map_err(|error| problem(format!("{}: {}", t.title, error)))?;
    }

    Ok(StatusCode::NO_CONTENT)
}

async fn read_form(mut form: Multipart) -> Result<Changes, Problem> {
    let mut changes = Changes::default();

    while let Some(field) = form.next_field().await.map_err(problem)? {
        let name = field.name().unwrap_or_default().to_string();

        if name == "cover" {
            let data = field.bytes().await.map_err(problem)?;
            // JPEG всегда начинается с этих байтов
            if !data.starts_with(&[0xFF, 0xD8, 0xFF]) {
                return Err(problem("The cover must be a JPEG image"));
            }
            changes.cover = Some(data.to_vec());
            continue;
        }

        let text = field.text().await.map_err(problem)?.trim().to_string();
        match name.as_str() {
            "file" => changes.file = text,
            "title" => changes.title = text,
            "artist" => changes.artist = text,
            "album" => changes.album = text,
            _ => {}
        }
    }

    if changes.title.is_empty() || changes.artist.is_empty() || changes.album.is_empty() {
        return Err(problem("Title, artist and album can't be empty"));
    }
    Ok(changes)
}

fn same_album(a: &Track, b: &Track) -> bool {
    a.album == b.album && a.album_artist == b.album_artist
}

fn save(t: &Track, changes: &Changes) -> Result<(), Box<dyn std::error::Error>> {
    let is_this_song = t.file == changes.file;
    if !is_this_song && t.album == changes.album && changes.cover.is_none() {
        return Ok(()); // у этой песни ничего не меняется
    }

    let original = Path::new(MUSIC).join(safe_path(&t.file).ok_or("wrong path")?);

    let backup = backup_path(&t.file);
    if !backup.exists() {
        std::fs::create_dir_all(backup.parent().ok_or("wrong path")?)?;
        std::fs::copy(&original, &backup)?;
    }

    // Пишем в отдельную копию и подменяем файл только в конце:
    // если что-то сорвётся посередине, песня не испортится
    let draft = Path::new(BACKUP).join("draft.tmp");
    std::fs::copy(&original, &draft)?;

    let mut tagged = read_from_path(&original)?;
    let tag = tagged.first_tag_mut().ok_or("no tags")?;

    tag.set_album(changes.album.clone());
    if is_this_song {
        tag.set_title(changes.title.clone());
        tag.set_artist(changes.artist.clone());
    }
    if let Some(cover) = &changes.cover {
        while !tag.pictures().is_empty() {
            tag.remove_picture(0);
        }
        tag.push_picture(
            Picture::unchecked(cover.clone())
                .pic_type(PictureType::CoverFront)
                .mime_type(MimeType::Jpeg)
                .build(),
        );
    }

    tag.save_to_path(&draft, WriteOptions::default())?;
    std::fs::rename(&draft, &original)?;
    Ok(())
}

fn backup_path(file: &str) -> PathBuf {
    Path::new(BACKUP).join(file)
}

/// Название до правок. Под ним песня лежит в Spotify
pub fn old_title(file: &str) -> Option<String> {
    let tagged = read_from_path(backup_path(file)).ok()?;
    Some(tagged.first_tag()?.title()?.to_string())
}