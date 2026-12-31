//! Mojibake encoding detection & recovery engine (pure-Rust port of EncodingRepair.swift).

use std::collections::HashSet;
use std::path::{Path, PathBuf};

use encoding_rs::{BIG5, EUC_KR, GB18030, SHIFT_JIS, UTF_8, WINDOWS_1252};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TagWriteMode {
    NewFile,
    Overwrite,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RepairCandidate {
    pub encoding_name: &'static str,
    pub text: String,
    pub score: i32,
}

#[derive(Debug, Clone)]
pub struct TagEntry {
    pub key: String,     // normalized: "title", "artist", ...
    pub raw_key: String, // container key: "TITLE", "TIT2", ...
    pub value: String,
    pub is_garbled: bool,
    pub candidates: Vec<RepairCandidate>,
}

fn decode_with(raw: &[u8], name: &str) -> Option<String> {
    match name {
        "UTF-8" => std::str::from_utf8(raw).ok().map(|s| s.to_string()),
        "Big5" => {
            let (cow, _, had_err) = BIG5.decode(raw);
            if had_err { None } else { Some(cow.into_owned()) }
        }
        "GBK" => {
            let (cow, _, had_err) = GB18030.decode(raw);
            if had_err { None } else { Some(cow.into_owned()) }
        }
        "Shift-JIS" => {
            let (cow, _, had_err) = SHIFT_JIS.decode(raw);
            if had_err { None } else { Some(cow.into_owned()) }
        }
        "EUC-KR" => {
            let (cow, _, had_err) = EUC_KR.decode(raw);
            if had_err { None } else { Some(cow.into_owned()) }
        }
        _ => None,
    }
}

pub fn readability_score(s: &str) -> i32 {
    if s.is_empty() {
        return -1000;
    }
    let mut score = 0i32;
    let mut cjk = 0i32;
    let mut latin_ext_run = 0i32;
    let mut max_latin_ext_run = 0i32;

    for ch in s.chars() {
        let v = ch as u32;
        if v == 0xFFFD {
            return -500;
        }
        if v < 0x20 || (0x7F..=0x9F).contains(&v) {
            return -400;
        }
        if (0xE000..=0xF8FF).contains(&v) {
            score -= 12;
        }
        if (0x4E00..=0x9FFF).contains(&v) || (0x3400..=0x4DBF).contains(&v) {
            score += 4;
            cjk += 1;
            latin_ext_run = 0;
        } else if (0x3040..=0x309F).contains(&v) || (0x30A0..=0x30FF).contains(&v) {
            score += 5;
            cjk += 1;
            latin_ext_run = 0;
        } else if (0xAC00..=0xD7AF).contains(&v) {
            score += 4;
            cjk += 1;
            latin_ext_run = 0;
        } else if (0x3000..=0x303F).contains(&v) || (0xFF00..=0xFFEF).contains(&v) {
            score += 2;
            latin_ext_run = 0;
        } else if (0x20..=0x7E).contains(&v) {
            score += 1;
            latin_ext_run = 0;
        } else if (0xA0..=0xFF).contains(&v) {
            latin_ext_run += 1;
            max_latin_ext_run = max_latin_ext_run.max(latin_ext_run);
            score -= 3;
        } else if (0x2000..=0x206F).contains(&v) {
            score += 1;
            latin_ext_run = 0;
        } else if (0xFF61..=0xFF9F).contains(&v) {
            score -= 8;
            latin_ext_run = 0;
        } else {
            score -= 2;
            latin_ext_run = 0;
        }
    }
    if max_latin_ext_run >= 3 {
        score -= 15;
    }
    if s.contains('Ã') || s.contains('Â') || s.contains("â€") {
        score -= 20;
    }
    if cjk > 0 {
        score += cjk.min(12);
    }
    score
}

fn confidence_bonus(raw: &[u8], name: &str) -> i32 {
    match name {
        "UTF-8" => {
            if raw.iter().any(|&b| b >= 0xC2) { 12 } else { 0 }
        }
        "Big5" => {
            let (mut i, mut l1, mut l2) = (0usize, 0i32, 0i32);
            while i < raw.len() {
                let b0 = raw[i];
                if b0 < 0x80 {
                    i += 1;
                    continue;
                }
                if i + 1 >= raw.len() {
                    break;
                }
                let pair = ((b0 as u16) << 8) | raw[i + 1] as u16;
                if (0xA440..=0xC67E).contains(&pair) {
                    l1 += 1;
                } else if (0xC940..=0xF9FE).contains(&pair) {
                    l2 += 1;
                }
                i += 2;
            }
            l1 * 3 - l2 * 2
        }
        "GBK" => {
            let (mut i, mut l1, mut l2) = (0usize, 0i32, 0i32);
            while i < raw.len() {
                let b0 = raw[i];
                if b0 < 0x80 {
                    i += 1;
                    continue;
                }
                if i + 1 >= raw.len() {
                    break;
                }
                let b1 = raw[i + 1];
                if (0xB0..=0xD7).contains(&b0) && (0xA1..=0xFE).contains(&b1) {
                    l1 += 1;
                } else if (0xD8..=0xF7).contains(&b0) && (0xA1..=0xFE).contains(&b1) {
                    l2 += 1;
                }
                i += 2;
            }
            l1 * 3 - l2 * 2
        }
        _ => 0,
    }
}

pub fn looks_garbled(s: &str) -> bool {
    if s.contains('\u{FFFD}') {
        return true;
    }
    let mut run = 0usize;
    for ch in s.chars() {
        let v = ch as u32;
        if (0x80..=0x9F).contains(&v) || v == 0xFFFD {
            return true;
        }
        if (0xA0..=0xFF).contains(&v) {
            run += 1;
            if run >= 3 {
                return true;
            }
        } else {
            run = 0;
        }
    }
    s.contains('Ã') || s.contains('Â') || s.contains("â€")
}

pub fn candidates_from_raw(raw: &[u8], original_text: &str) -> Vec<RepairCandidate> {
    if !raw.iter().any(|&b| b >= 0x80) {
        return Vec::new();
    }
    let base_score = readability_score(original_text);
    let mut seen = HashSet::new();
    seen.insert(original_text.to_string());
    let mut out = Vec::new();

    for name in ["UTF-8", "Big5", "GBK", "Shift-JIS", "EUC-KR"] {
        let Some(decoded) = decode_with(raw, name) else { continue };
        let clean = decoded.trim().to_string();
        if clean.is_empty() || seen.contains(&clean) {
            continue;
        }
        let sc = readability_score(&clean) + confidence_bonus(raw, name);
        if sc > base_score + 4 && sc > 0 {
            seen.insert(clean.clone());
            out.push(RepairCandidate {
                encoding_name: name,
                text: clean,
                score: sc,
            });
        }
    }
    out.sort_by(|a, b| b.score.cmp(&a.score));
    out.truncate(3);
    out
}

pub fn candidates_from_mojibake(text: &str) -> Vec<RepairCandidate> {
    let base_score = readability_score(text);
    let mut byte_opts: Vec<Vec<u8>> = Vec::new();

    let (cp, _, cp_err) = WINDOWS_1252.encode(text);
    if !cp_err {
        byte_opts.push(cp.into_owned());
    }
    let latin1: Option<Vec<u8>> = text
        .chars()
        .map(|c| {
            let v = c as u32;
            if v <= 0xFF { Some(v as u8) } else { None }
        })
        .collect();
    if let Some(l1) = latin1 {
        if !byte_opts.contains(&l1) {
            byte_opts.push(l1);
        }
    }

    let mut seen = HashSet::new();
    seen.insert(text.to_string());
    let mut out = Vec::new();

    for raw in &byte_opts {
        if !raw.iter().any(|&b| b >= 0x80) {
            continue;
        }
        for name in ["UTF-8", "Big5", "GBK", "Shift-JIS", "EUC-KR"] {
            let Some(decoded) = decode_with(raw, name) else { continue };
            let clean = decoded.trim().to_string();
            if clean.is_empty() || seen.contains(&clean) {
                continue;
            }
            let sc = readability_score(&clean) + confidence_bonus(raw, name);
            if sc > base_score + 4 && sc > 0 {
                seen.insert(clean.clone());
                out.push(RepairCandidate {
                    encoding_name: name,
                    text: clean,
                    score: sc,
                });
            }
        }
    }
    out.sort_by(|a, b| b.score.cmp(&a.score));
    out.truncate(3);
    out
}

/// Returns `<stem> (fixed).<ext>` (or `(fixed 2)`) beside the original file.
pub fn fixed_output_path(path: &Path) -> PathBuf {
    let dir = path.parent().unwrap_or_else(|| Path::new("."));
    let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("audio");
    let ext = path.extension().and_then(|s| s.to_str()).unwrap_or("");
    let make = |suffix: String| {
        if ext.is_empty() {
            dir.join(format!("{stem} {suffix}"))
        } else {
            dir.join(format!("{stem} {suffix}.{ext}"))
        }
    };
    let mut cand = make("(fixed)".to_string());
    let mut n = 2usize;
    while cand.exists() {
        cand = make(format!("(fixed {n})"));
        n += 1;
    }
    cand
}

#[allow(dead_code)]
pub fn decode_utf8_lossy(raw: &[u8]) -> String {
    UTF_8.decode(raw).0.into_owned()
}
