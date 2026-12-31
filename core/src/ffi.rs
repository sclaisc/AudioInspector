//! Thin JSON-over-C-string FFI boundary for native UI shells (macOS SwiftUI, etc.).

use std::collections::HashMap;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::path::Path;

use serde::Serialize;

use crate::analyzer::{self, AudioReport, Verdict};
use crate::repair::{TagEntry, TagWriteMode};
use crate::tags::{read_tag_entries, write_flac_tags, write_mp3_tags};

#[derive(Serialize)]
struct CandidateDto<'a> {
    encoding: &'a str,
    text: &'a str,
    score: i32,
}

#[derive(Serialize)]
struct TagEntryDto<'a> {
    key: &'a str,
    raw_key: &'a str,
    value: &'a str,
    is_garbled: bool,
    candidates: Vec<CandidateDto<'a>>,
}

#[derive(Serialize)]
struct ReportDto<'a> {
    file_name: &'a str,
    path: &'a str,
    container: &'a str,
    codec: &'a str,
    sample_rate: f64,
    channels: usize,
    declared_bits: Option<u32>,
    effective_bits: Option<u32>,
    duration: f64,
    file_size: u64,
    bitrate_kbps: f64,
    peak_db: Option<f64>,
    cutoff_hz: f64,
    cutoff_slope_db: Option<f64>,
    verdict: &'static str,
    bands_db: &'a [f32],
    spectrogram_cols: &'a [Vec<f32>],
    tag_entries: Vec<TagEntryDto<'a>>,
    tag_suspect: bool,
    can_write_tags: bool,
    lossy: bool,
    full_band: bool,
    gentle_upsample: bool,
    limited_bandwidth_vintage: bool,
    dither_suspect: bool,
    ultrasonic_drop_db: Option<f64>,
    noise_floor_db: Option<f64>,
}

fn verdict_key(v: Verdict) -> &'static str {
    match v {
        Verdict::Genuine => "genuine",
        Verdict::Standard => "standard",
        Verdict::NeedsReview => "needs_review",
        Verdict::FakeHiRes => "fake_hires",
        Verdict::LossyTranscode => "lossy_transcode",
        Verdict::LossyFormat => "lossy_format",
    }
}

fn map_tags(entries: &[TagEntry]) -> Vec<TagEntryDto<'_>> {
    entries
        .iter()
        .map(|e| TagEntryDto {
            key: &e.key,
            raw_key: &e.raw_key,
            value: &e.value,
            is_garbled: e.is_garbled,
            candidates: e
                .candidates
                .iter()
                .map(|c| CandidateDto {
                    encoding: c.encoding_name,
                    text: &c.text,
                    score: c.score,
                })
                .collect(),
        })
        .collect()
}

fn map_report(r: &AudioReport) -> ReportDto<'_> {
    ReportDto {
        file_name: &r.file_name,
        path: &r.path,
        container: &r.container,
        codec: &r.codec,
        sample_rate: r.sample_rate,
        channels: r.channels,
        declared_bits: r.declared_bits,
        effective_bits: r.effective_bits,
        duration: r.duration,
        file_size: r.file_size,
        bitrate_kbps: r.bitrate_kbps,
        peak_db: r.peak_db,
        cutoff_hz: r.cutoff_hz,
        cutoff_slope_db: r.cutoff_slope_db,
        verdict: verdict_key(r.verdict),
        bands_db: &r.bands_db,
        spectrogram_cols: &r.spectrogram_cols,
        tag_entries: map_tags(&r.tag_entries),
        tag_suspect: r.tag_suspect,
        can_write_tags: r.can_write_tags,
        lossy: r.lossy,
        full_band: r.full_band,
        gentle_upsample: r.gentle_upsample,
        limited_bandwidth_vintage: r.limited_bandwidth_vintage,
        dither_suspect: r.dither_suspect,
        ultrasonic_drop_db: r.ultrasonic_drop_db,
        noise_floor_db: r.noise_floor_db,
    }
}

fn into_c_json(value: serde_json::Value) -> *mut c_char {
    let s = value.to_string();
    CString::new(s).unwrap_or_else(|_| CString::new("{\"ok\":false,\"error\":\"null byte\"}").unwrap()).into_raw()
}

fn cstr_to_str<'a>(ptr: *const c_char) -> Result<&'a str, String> {
    if ptr.is_null() {
        return Err("null pointer".to_string());
    }
    unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .map_err(|e| format!("invalid utf-8: {e}"))
}

#[no_mangle]
pub extern "C" fn ai_analyze_json(path: *const c_char) -> *mut c_char {
    let res = cstr_to_str(path).and_then(|p| analyzer::analyze(Path::new(p)));
    match res {
        Ok(report) => into_c_json(serde_json::json!({
            "ok": true,
            "report": map_report(&report),
        })),
        Err(err) => into_c_json(serde_json::json!({
            "ok": false,
            "error": err,
        })),
    }
}

#[no_mangle]
pub extern "C" fn ai_read_tags_json(path: *const c_char) -> *mut c_char {
    match cstr_to_str(path) {
        Ok(p) => {
            let entries = read_tag_entries(Path::new(p));
            into_c_json(serde_json::json!({
                "ok": true,
                "tag_entries": map_tags(&entries),
            }))
        }
        Err(err) => into_c_json(serde_json::json!({
            "ok": false,
            "error": err,
        })),
    }
}

#[no_mangle]
pub extern "C" fn ai_write_tags_json(
    path: *const c_char,
    updates_json: *const c_char,
    overwrite: bool,
) -> *mut c_char {
    let res = (|| -> Result<String, String> {
        let p_str = cstr_to_str(path)?;
        let u_str = cstr_to_str(updates_json)?;
        let updates: HashMap<String, String> =
            serde_json::from_str(u_str).map_err(|e| format!("invalid updates json: {e}"))?;
        let p = Path::new(p_str);
        let mode = if overwrite {
            TagWriteMode::Overwrite
        } else {
            TagWriteMode::NewFile
        };
        let ext = p
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_lowercase();
        let out = if ext == "flac" {
            write_flac_tags(p, &updates, mode)?
        } else if ext == "mp3" {
            write_mp3_tags(p, &updates, mode)?
        } else {
            return Err(format!("Unsupported format for tag write-back: {ext}"));
        };
        Ok(out.to_string_lossy().to_string())
    })();

    match res {
        Ok(out_path) => into_c_json(serde_json::json!({
            "ok": true,
            "path": out_path,
        })),
        Err(err) => into_c_json(serde_json::json!({
            "ok": false,
            "error": err,
        })),
    }
}

#[no_mangle]
pub extern "C" fn ai_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}
