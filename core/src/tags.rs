//! Pure-Rust lossless tag reader & writer for FLAC (VORBIS_COMMENT) and MP3 (ID3v2.3/v2.4 + ID3v1).

use std::collections::{HashMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

use crate::repair::{
    candidates_from_mojibake, candidates_from_raw, fixed_output_path, looks_garbled, TagEntry,
    TagWriteMode,
};

const TAG_MAP: &[(&str, &[&str])] = &[
    ("title", &["TITLE", "TIT2", "©NAM", "NAM"]),
    ("artist", &["ARTIST", "TPE1", "©ART", "ART"]),
    ("album", &["ALBUM", "TALB", "ALBUMNAME", "©ALB", "ALB"]),
    ("album_artist", &["ALBUMARTIST", "ALBUM ARTIST", "TPE2", "AART"]),
    ("track", &["TRACKNUMBER", "TRACK", "TRCK", "TRKN"]),
    ("disc", &["DISCNUMBER", "DISC", "TPOS", "DISK"]),
    ("date", &["DATE", "YEAR", "TDRC", "TYER", "CREATIONDATE", "©DAY", "DAY"]),
    ("genre", &["GENRE", "TCON", "TYPE", "©GEN"]),
    ("composer", &["COMPOSER", "TCOM", "©WRT"]),
];

const ID3V1_GENRES: &[&str] = &[
    "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop",
    "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock",
    "Techno", "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack",
    "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance",
    "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
];

struct RawItem {
    raw_key: String,
    value: String,
    raw_bytes: Option<Vec<u8>>,
}

struct FlacBlock {
    btype: u8,
    payload: Vec<u8>,
}

struct Id3Frame {
    id: String,
    flags: (u8, u8),
    payload: Vec<u8>,
}

fn read_u32_le(d: &[u8], o: usize) -> u32 {
    u32::from_le_bytes([d[o], d[o + 1], d[o + 2], d[o + 3]])
}

fn read_u32_be(d: &[u8], o: usize) -> usize {
    u32::from_be_bytes([d[o], d[o + 1], d[o + 2], d[o + 3]]) as usize
}

fn read_synchsafe(d: &[u8], o: usize) -> usize {
    ((d[o] as usize & 0x7F) << 21)
        | ((d[o + 1] as usize & 0x7F) << 14)
        | ((d[o + 2] as usize & 0x7F) << 7)
        | (d[o + 3] as usize & 0x7F)
}

fn write_synchsafe(v: usize) -> [u8; 4] {
    [
        ((v >> 21) & 0x7F) as u8,
        ((v >> 14) & 0x7F) as u8,
        ((v >> 7) & 0x7F) as u8,
        (v & 0x7F) as u8,
    ]
}

fn trim_nulls(bytes: &[u8]) -> &[u8] {
    let mut end = bytes.len();
    while end > 0 && bytes[end - 1] == 0 {
        end -= 1;
    }
    &bytes[..end]
}

fn latin1_to_string(raw: &[u8]) -> String {
    raw.iter().map(|&b| b as char).collect()
}

fn stream_copy(src: &mut File, dst: &mut File) -> Result<(), String> {
    let mut buf = vec![0u8; 1_048_576];
    loop {
        let n = src.read(&mut buf).map_err(|e| format!("Read failed: {e}"))?;
        if n == 0 {
            break;
        }
        dst.write_all(&buf[..n])
            .map_err(|e| format!("Write failed: {e}"))?;
    }
    Ok(())
}

// --- FLAC Vorbis Comment ---

fn parse_vorbis_comment(data: &[u8]) -> Option<(Vec<u8>, Vec<(String, String)>)> {
    if data.len() < 8 {
        return None;
    }
    let vlen = read_u32_le(data, 0) as usize;
    if 4 + vlen + 4 > data.len() {
        return None;
    }
    let vendor = data[4..4 + vlen].to_vec();
    let mut pos = 4 + vlen;
    let count = read_u32_le(data, pos) as usize;
    pos += 4;
    let mut entries = Vec::new();
    for _ in 0..count {
        if pos + 4 > data.len() {
            break;
        }
        let len = read_u32_le(data, pos) as usize;
        pos += 4;
        if pos + len > data.len() {
            break;
        }
        let s = String::from_utf8_lossy(&data[pos..pos + len]);
        pos += len;
        if let Some(eq) = s.find('=') {
            entries.push((s[..eq].to_string(), s[eq + 1..].to_string()));
        }
    }
    Some((vendor, entries))
}

fn build_vorbis_comment(vendor: &[u8], entries: &[(String, String)]) -> Vec<u8> {
    let mut out = Vec::new();
    out.extend_from_slice(&(vendor.len() as u32).to_le_bytes());
    out.extend_from_slice(vendor);
    out.extend_from_slice(&(entries.len() as u32).to_le_bytes());
    for (k, v) in entries {
        let line = format!("{k}={v}");
        out.extend_from_slice(&(line.len() as u32).to_le_bytes());
        out.extend_from_slice(line.as_bytes());
    }
    out
}

pub fn read_flac_tags(path: &Path) -> Vec<(String, String)> {
    let Ok(mut f) = File::open(path) else { return Vec::new() };
    let mut magic = [0u8; 4];
    if f.read_exact(&mut magic).is_err() || &magic != b"fLaC" {
        return Vec::new();
    }
    loop {
        let mut hd = [0u8; 4];
        if f.read_exact(&mut hd).is_err() {
            return Vec::new();
        }
        let last = (hd[0] & 0x80) != 0;
        let btype = hd[0] & 0x7F;
        let len = ((hd[1] as usize) << 16) | ((hd[2] as usize) << 8) | hd[3] as usize;
        if btype == 4 {
            if len >= 16_000_000 {
                return Vec::new();
            }
            let mut payload = vec![0u8; len];
            if f.read_exact(&mut payload).is_err() {
                return Vec::new();
            }
            return parse_vorbis_comment(&payload)
                .map(|(_, e)| e.into_iter().map(|(k, v)| (k.to_uppercase(), v)).collect())
                .unwrap_or_default();
        }
        if last {
            return Vec::new();
        }
        if f.seek(SeekFrom::Current(len as i64)).is_err() {
            return Vec::new();
        }
    }
}

pub fn write_flac_tags(
    path: &Path,
    updates: &HashMap<String, String>,
    mode: TagWriteMode,
) -> Result<PathBuf, String> {
    if updates.is_empty() {
        return Ok(path.to_path_buf());
    }
    let upper: HashMap<String, String> = updates
        .iter()
        .map(|(k, v)| (k.to_uppercase(), v.clone()))
        .collect();

    let mut src = File::open(path).map_err(|e| format!("Cannot open FLAC: {e}"))?;
    let mut magic = [0u8; 4];
    src.read_exact(&mut magic)
        .map_err(|e| format!("Invalid FLAC header: {e}"))?;
    if &magic != b"fLaC" {
        return Err("Not a valid FLAC file".to_string());
    }

    let mut blocks: Vec<FlacBlock> = Vec::new();
    let mut audio_offset = 4u64;
    loop {
        let mut hd = [0u8; 4];
        src.read_exact(&mut hd)
            .map_err(|e| format!("Truncated FLAC header: {e}"))?;
        let is_last = (hd[0] & 0x80) != 0;
        let btype = hd[0] & 0x7F;
        let blen = ((hd[1] as usize) << 16) | ((hd[2] as usize) << 8) | hd[3] as usize;
        if blen > 64_000_000 {
            return Err("FLAC metadata block too large".to_string());
        }
        let mut payload = vec![0u8; blen];
        if blen > 0 {
            src.read_exact(&mut payload)
                .map_err(|e| format!("Truncated FLAC block: {e}"))?;
        }
        blocks.push(FlacBlock { btype, payload });
        audio_offset += (4 + blen) as u64;
        if is_last {
            break;
        }
    }

    let mut vendor = b"AudioInspector".to_vec();
    let mut comments: Vec<(String, String)> = Vec::new();
    for blk in &blocks {
        if blk.btype == 4 {
            if let Some((v, e)) = parse_vorbis_comment(&blk.payload) {
                vendor = v;
                comments = e;
                break;
            }
        }
    }

    let mut applied = HashSet::new();
    for (k, v) in &mut comments {
        let up = k.to_uppercase();
        if let Some(new_val) = upper.get(&up) {
            if applied.insert(up) {
                *v = new_val.clone();
            }
        }
    }
    let mut keys: Vec<_> = upper.keys().cloned().collect();
    keys.sort();
    for k in keys {
        if !applied.contains(&k) {
            comments.push((k.clone(), upper[&k].clone()));
        }
    }
    let new_vorbis = build_vorbis_comment(&vendor, &comments);

    let old_meta_bytes = (audio_offset - 4) as usize;
    let mut non_padding: Vec<FlacBlock> = blocks.into_iter().filter(|b| b.btype != 1).collect();
    if let Some(b) = non_padding.iter_mut().find(|b| b.btype == 4) {
        b.payload = new_vorbis;
    } else {
        let idx = non_padding.len().min(1);
        non_padding.insert(
            idx,
            FlacBlock {
                btype: 4,
                payload: new_vorbis,
            },
        );
    }

    let core_bytes: usize = non_padding.iter().map(|b| 4 + b.payload.len()).sum();
    let can_patch_in_place =
        mode == TagWriteMode::Overwrite && (core_bytes == old_meta_bytes || old_meta_bytes >= core_bytes + 4);

    if core_bytes < old_meta_bytes && old_meta_bytes - core_bytes >= 4 {
        non_padding.push(FlacBlock {
            btype: 1,
            payload: vec![0u8; old_meta_bytes - core_bytes - 4],
        });
    } else if core_bytes > old_meta_bytes {
        non_padding.push(FlacBlock {
            btype: 1,
            payload: vec![0u8; 4096],
        });
    }

    let mut meta = b"fLaC".to_vec();
    let nblocks = non_padding.len();
    for (i, blk) in non_padding.iter().enumerate() {
        let is_last = i + 1 == nblocks;
        let b0 = if is_last { 0x80 } else { 0x00 } | (blk.btype & 0x7F);
        let len = blk.payload.len();
        meta.push(b0);
        meta.push(((len >> 16) & 0xFF) as u8);
        meta.push(((len >> 8) & 0xFF) as u8);
        meta.push((len & 0xFF) as u8);
        meta.extend_from_slice(&blk.payload);
    }

    let target = if can_patch_in_place {
        let mut fh = OpenOptions::new()
            .write(true)
            .open(path)
            .map_err(|e| format!("In-place FLAC open failed: {e}"))?;
        fh.seek(SeekFrom::Start(0))
            .map_err(|e| format!("Seek failed: {e}"))?;
        fh.write_all(&meta)
            .map_err(|e| format!("In-place write failed: {e}"))?;
        fh.sync_all().ok();
        path.to_path_buf()
    } else {
        let (dest, tmp) = if mode == TagWriteMode::NewFile {
            let p = fixed_output_path(path);
            (p.clone(), p)
        } else {
            let dir = path.parent().unwrap_or_else(|| Path::new("."));
            (
                path.to_path_buf(),
                dir.join(format!(".tmp_{}.flac", std::process::id())),
            )
        };
        let write_res = (|| -> Result<(), String> {
            let mut dst = File::create(&tmp).map_err(|e| format!("Create failed: {e}"))?;
            dst.write_all(&meta)
                .map_err(|e| format!("Write header failed: {e}"))?;
            src.seek(SeekFrom::Start(audio_offset))
                .map_err(|e| format!("Seek failed: {e}"))?;
            stream_copy(&mut src, &mut dst)?;
            dst.sync_all().ok();
            Ok(())
        })();
        if let Err(e) = write_res {
            let _ = fs::remove_file(&tmp);
            return Err(e);
        }
        if mode == TagWriteMode::Overwrite {
            fs::rename(&tmp, &dest).map_err(|e| {
                let _ = fs::remove_file(&tmp);
                format!("Replace failed: {e}")
            })?;
        }
        dest
    };

    // Post-write verification
    let reread = read_flac_tags(&target);
    for (k, expected) in &upper {
        let ok = reread
            .iter()
            .any(|(rk, rv)| rk == k && rv == expected);
        if !ok {
            return Err(format!("Verification failed for FLAC tag '{k}'"));
        }
    }
    Ok(target)
}

// --- MP3 ID3v2 / ID3v1 ---

fn decode_id3_text(payload: &[u8]) -> (String, Option<Vec<u8>>) {
    if payload.is_empty() {
        return (String::new(), None);
    }
    let enc = payload[0];
    let body = &payload[1..];
    match enc {
        0 => {
            let trimmed = trim_nulls(body);
            let text = latin1_to_string(trimmed);
            let raw = if trimmed.iter().any(|&b| b >= 0x80) {
                Some(trimmed.to_vec())
            } else {
                None
            };
            (text, raw)
        }
        1 => {
            let mut b = body;
            while b.len() >= 2 && b[b.len() - 1] == 0 && b[b.len() - 2] == 0 {
                b = &b[..b.len() - 2];
            }
            if b.len() >= 2 && b[0] == 0xFF && b[1] == 0xFE {
                let u16s: Vec<u16> = b[2..]
                    .chunks_exact(2)
                    .map(|c| u16::from_le_bytes([c[0], c[1]]))
                    .collect();
                (String::from_utf16_lossy(&u16s), None)
            } else if b.len() >= 2 && b[0] == 0xFE && b[1] == 0xFF {
                let u16s: Vec<u16> = b[2..]
                    .chunks_exact(2)
                    .map(|c| u16::from_be_bytes([c[0], c[1]]))
                    .collect();
                (String::from_utf16_lossy(&u16s), None)
            } else {
                (String::from_utf8_lossy(b).into_owned(), None)
            }
        }
        2 => {
            let mut b = body;
            while b.len() >= 2 && b[b.len() - 1] == 0 && b[b.len() - 2] == 0 {
                b = &b[..b.len() - 2];
            }
            let u16s: Vec<u16> = b
                .chunks_exact(2)
                .map(|c| u16::from_be_bytes([c[0], c[1]]))
                .collect();
            (String::from_utf16_lossy(&u16s), None)
        }
        3 => (String::from_utf8_lossy(trim_nulls(body)).into_owned(), None),
        _ => (String::from_utf8_lossy(trim_nulls(body)).into_owned(), None),
    }
}

fn encode_utf16le_payload(text: &str) -> Vec<u8> {
    let mut out = vec![0x01, 0xFF, 0xFE];
    for u in text.encode_utf16() {
        out.extend_from_slice(&u.to_le_bytes());
    }
    out
}

fn parse_id3v2(f: &mut File) -> Option<(u8, u64, Vec<Id3Frame>)> {
    f.seek(SeekFrom::Start(0)).ok()?;
    let mut hdr = [0u8; 10];
    f.read_exact(&mut hdr).ok()?;
    if &hdr[0..3] != b"ID3" {
        return None;
    }
    let major = hdr[3];
    if major != 3 && major != 4 {
        return None;
    }
    let flags = hdr[5];
    let tag_size = read_synchsafe(&hdr, 6);
    if tag_size >= 64_000_000 {
        return None;
    }
    let mut data = vec![0u8; tag_size];
    f.read_exact(&mut data).ok()?;

    let mut pos = 0usize;
    if (flags & 0x40) != 0 && pos + 4 <= data.len() {
        let ext = if major == 4 {
            read_synchsafe(&data, pos)
        } else {
            read_u32_be(&data, pos) + 4
        };
        pos = pos.saturating_add(ext);
    }

    let mut frames = Vec::new();
    while pos + 10 <= data.len() {
        if data[pos] == 0 {
            break;
        }
        let id_bytes = &data[pos..pos + 4];
        if !id_bytes
            .iter()
            .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit())
        {
            break;
        }
        let id = String::from_utf8(id_bytes.to_vec()).unwrap();
        let fsize = if major == 4 {
            read_synchsafe(&data, pos + 4)
        } else {
            read_u32_be(&data, pos + 4)
        };
        let fflags = (data[pos + 8], data[pos + 9]);
        pos += 10;
        if pos + fsize > data.len() {
            break;
        }
        frames.push(Id3Frame {
            id,
            flags: fflags,
            payload: data[pos..pos + fsize].to_vec(),
        });
        pos += fsize;
    }
    Some((major, (10 + tag_size) as u64, frames))
}

fn parse_id3v1(f: &mut File) -> Vec<RawItem> {
    let Ok(end) = f.seek(SeekFrom::End(0)) else {
        return Vec::new();
    };
    if end < 128 || f.seek(SeekFrom::Start(end - 128)).is_err() {
        return Vec::new();
    }
    let mut d = [0u8; 128];
    if f.read_exact(&mut d).is_err() || &d[0..3] != b"TAG" {
        return Vec::new();
    }

    let field = |range: std::ops::Range<usize>, id: &str| -> Option<RawItem> {
        let raw = trim_nulls(&d[range]);
        if raw.is_empty() {
            return None;
        }
        let text = latin1_to_string(raw).trim().to_string();
        if text.is_empty() {
            return None;
        }
        let rb = if raw.iter().any(|&b| b >= 0x80) {
            Some(raw.to_vec())
        } else {
            None
        };
        Some(RawItem {
            raw_key: id.to_string(),
            value: text,
            raw_bytes: rb,
        })
    };

    let mut out = Vec::new();
    if let Some(t) = field(3..33, "TIT2") {
        out.push(t);
    }
    if let Some(a) = field(33..63, "TPE1") {
        out.push(a);
    }
    if let Some(al) = field(63..93, "TALB") {
        out.push(al);
    }
    if let Some(y) = field(93..97, "TYER") {
        out.push(y);
    }
    if d[125] == 0 && d[126] != 0 {
        out.push(RawItem {
            raw_key: "TRCK".to_string(),
            value: d[126].to_string(),
            raw_bytes: None,
        });
    }
    let g = d[127] as usize;
    if g < ID3V1_GENRES.len() {
        out.push(RawItem {
            raw_key: "TCON".to_string(),
            value: ID3V1_GENRES[g].to_string(),
            raw_bytes: None,
        });
    }
    out
}

fn read_mp3_raw_tags(path: &Path) -> Vec<RawItem> {
    let Ok(mut f) = File::open(path) else {
        return Vec::new();
    };
    let mut tags = Vec::new();
    if let Some((_, _, frames)) = parse_id3v2(&mut f) {
        for fr in frames {
            if fr.id.starts_with('T') && fr.id != "TXXX" {
                let (text, raw) = decode_id3_text(&fr.payload);
                let clean = text.trim().to_string();
                if !clean.is_empty() {
                    tags.push(RawItem {
                        raw_key: fr.id,
                        value: clean,
                        raw_bytes: raw,
                    });
                }
            }
        }
    }
    let existing: HashSet<String> = tags.iter().map(|t| t.raw_key.clone()).collect();
    for v1 in parse_id3v1(&mut f) {
        if v1.raw_key == "TYER" && existing.contains("TDRC") {
            continue;
        }
        if !existing.contains(&v1.raw_key) {
            tags.push(v1);
        }
    }
    tags
}

pub fn write_mp3_tags(
    path: &Path,
    updates: &HashMap<String, String>,
    mode: TagWriteMode,
) -> Result<PathBuf, String> {
    if updates.is_empty() {
        return Ok(path.to_path_buf());
    }
    let upper: HashMap<String, String> = updates
        .iter()
        .map(|(k, v)| (k.to_uppercase(), v.clone()))
        .collect();

    let mut src = File::open(path).map_err(|e| format!("Cannot open MP3: {e}"))?;
    let (mut frames, audio_offset) = match parse_id3v2(&mut src) {
        Some((_, off, fr)) => (fr, off),
        None => (Vec::new(), 0),
    };

    let mut applied = HashSet::new();
    for fr in &mut frames {
        if let Some(new_val) = upper.get(&fr.id) {
            if applied.insert(fr.id.clone()) {
                fr.flags = (0, 0);
                fr.payload = encode_utf16le_payload(new_val);
            }
        }
    }
    let mut keys: Vec<_> = upper.keys().cloned().collect();
    keys.sort();
    for k in keys {
        if !applied.contains(&k) {
            frames.push(Id3Frame {
                id: k.clone(),
                flags: (0, 0),
                payload: encode_utf16le_payload(&upper[&k]),
            });
        }
    }

    let mut body = Vec::new();
    for fr in &frames {
        if fr.id.len() != 4 {
            continue;
        }
        body.extend_from_slice(fr.id.as_bytes());
        body.extend_from_slice(&(fr.payload.len() as u32).to_be_bytes());
        body.push(fr.flags.0);
        body.push(fr.flags.1);
        body.extend_from_slice(&fr.payload);
    }

    let mut header = vec![b'I', b'D', b'3', 0x03, 0x00, 0x00];
    header.extend_from_slice(&write_synchsafe(body.len()));
    header.extend_from_slice(&body);

    let (dest, tmp) = if mode == TagWriteMode::NewFile {
        let p = fixed_output_path(path);
        (p.clone(), p)
    } else {
        let dir = path.parent().unwrap_or_else(|| Path::new("."));
        (
            path.to_path_buf(),
            dir.join(format!(".tmp_{}.mp3", std::process::id())),
        )
    };

    let write_res = (|| -> Result<(), String> {
        let mut dst = File::create(&tmp).map_err(|e| format!("Create failed: {e}"))?;
        dst.write_all(&header)
            .map_err(|e| format!("Write ID3 header failed: {e}"))?;
        src.seek(SeekFrom::Start(audio_offset))
            .map_err(|e| format!("Seek failed: {e}"))?;
        stream_copy(&mut src, &mut dst)?;
        dst.sync_all().ok();
        Ok(())
    })();
    if let Err(e) = write_res {
        let _ = fs::remove_file(&tmp);
        return Err(e);
    }
    if mode == TagWriteMode::Overwrite {
        fs::rename(&tmp, &dest).map_err(|e| {
            let _ = fs::remove_file(&tmp);
            format!("Replace failed: {e}")
        })?;
    }

    // Post-write verification
    let reread = read_mp3_raw_tags(&dest);
    for (fid, expected) in &upper {
        let ok = reread
            .iter()
            .any(|t| &t.raw_key == fid && &t.value == expected);
        if !ok {
            return Err(format!("Verification failed for MP3 frame '{fid}'"));
        }
    }
    Ok(dest)
}

/// Reads normalized tags, runs mojibake recovery, and applies cross-field encoding consensus.
pub fn read_tag_entries(path: &Path) -> Vec<TagEntry> {
    let ext = path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_lowercase();

    let raw: Vec<RawItem> = if ext == "flac" {
        read_flac_tags(path)
            .into_iter()
            .map(|(k, v)| RawItem {
                raw_key: k,
                value: v,
                raw_bytes: None,
            })
            .collect()
    } else if ext == "mp3" {
        read_mp3_raw_tags(path)
    } else {
        Vec::new()
    };

    let mut out = Vec::new();
    for &(label, keys) in TAG_MAP {
        let Some(hit) = raw
            .iter()
            .find(|it| keys.contains(&it.raw_key.as_str()) && !it.value.is_empty())
        else {
            continue;
        };
        let mut candidates = if let Some(ref rb) = hit.raw_bytes {
            candidates_from_raw(rb, &hit.value)
        } else {
            Vec::new()
        };
        if candidates.is_empty() && looks_garbled(&hit.value) {
            candidates = candidates_from_mojibake(&hit.value);
        }
        let is_garbled = looks_garbled(&hit.value) || !candidates.is_empty();
        out.push(TagEntry {
            key: label.to_string(),
            raw_key: hit.raw_key.clone(),
            value: hit.value.clone(),
            is_garbled,
            candidates,
        });
    }

    // Cross-field encoding consensus
    let mut votes: HashMap<&'static str, i32> = HashMap::new();
    for entry in &out {
        if entry.candidates.len() >= 2 {
            let diff = entry.candidates[0].score - entry.candidates[1].score;
            if diff > 0 {
                *votes.entry(entry.candidates[0].encoding_name).or_insert(0) += diff;
            }
        }
    }
    if let Some((&dominant, _)) = votes.iter().max_by_key(|(_, &v)| v) {
        for entry in &mut out {
            if entry.candidates.len() >= 2 {
                entry.candidates.sort_by(|a, b| {
                    let sa = a.score + if a.encoding_name == dominant { 2 } else { 0 };
                    let sb = b.score + if b.encoding_name == dominant { 2 } else { 0 };
                    sb.cmp(&sa)
                });
            }
        }
    }
    out
}
