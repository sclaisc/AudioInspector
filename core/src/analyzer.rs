//! Core audio analysis engine — pure-Rust port of macOS v1.2.0 `Analyzer.swift`.
//! Decodes via `symphonia` (no FFmpeg DLLs) and performs FFT via `rustfft`.

use std::fs::File;
use std::path::Path;
use std::sync::Arc;

use rustfft::num_complex::Complex;
use rustfft::FftPlanner;
use symphonia::core::audio::{AudioBufferRef, SampleBuffer, Signal};
use symphonia::core::codecs::{
    DecoderOptions, CODEC_TYPE_AAC, CODEC_TYPE_ALAC, CODEC_TYPE_FLAC, CODEC_TYPE_MP3,
    CODEC_TYPE_VORBIS,
};
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;

use crate::flac32::Flac32Decoder;
use crate::repair::TagEntry;
use crate::tags::read_tag_entries;

pub const FFT_N: usize = 8192;
pub const BANDS: usize = 256;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    Genuine,
    Standard,
    NeedsReview,
    FakeHiRes,
    LossyTranscode,
    LossyFormat,
}

impl Verdict {
    pub fn title_zh(self) -> &'static str {
        match self {
            Verdict::Genuine => "看起來是真 Hi-Res",
            Verdict::Standard => "規格正常",
            Verdict::NeedsReview => "待人工確認",
            Verdict::FakeHiRes => "疑似假 Hi-Res",
            Verdict::LossyTranscode => "疑似有損來源轉檔",
            Verdict::LossyFormat => "有損格式",
        }
    }
}

#[allow(dead_code)]
#[derive(Debug, Clone)]
pub struct AudioReport {
    pub file_name: String,
    pub path: String,
    pub container: String,
    pub codec: String,
    pub sample_rate: f64,
    pub channels: usize,
    pub declared_bits: Option<u32>,
    pub effective_bits: Option<u32>,
    pub duration: f64,
    pub file_size: u64,
    pub bitrate_kbps: f64,
    pub peak_db: Option<f64>,
    pub cutoff_hz: f64,
    pub cutoff_slope_db: Option<f64>,
    pub verdict: Verdict,
    pub bands_db: Vec<f32>,
    pub spectrogram_cols: Vec<Vec<f32>>,
    pub tag_entries: Vec<TagEntry>,
    pub tag_suspect: bool,
    pub can_write_tags: bool,
    pub gentle_upsample: bool,
    pub limited_bandwidth_vintage: bool,
    pub dither_suspect: bool,
    pub ultrasonic_drop_db: Option<f64>,
    pub noise_floor_db: Option<f64>,
    pub lossy: bool,
    pub full_band: bool,
}

#[allow(dead_code)]
const COLOR_STOPS: [(f32, (f32, f32, f32)); 6] = [
    (0.0, (0.0, 0.0, 0.02)),
    (0.2, (0.2, 0.03, 0.4)),
    (0.4, (0.55, 0.1, 0.4)),
    (0.6, (0.9, 0.3, 0.2)),
    (0.8, (0.99, 0.65, 0.1)),
    (1.0, (1.0, 1.0, 0.8)),
];

#[allow(dead_code)]
pub fn color_rgb(t: f32) -> (u8, u8, u8) {
    let x = t.clamp(0.0, 1.0);
    for i in 1..COLOR_STOPS.len() {
        let (x1, c1) = COLOR_STOPS[i];
        if x <= x1 {
            let (x0, c0) = COLOR_STOPS[i - 1];
            let f = (x - x0) / (x1 - x0);
            let mix = |a: f32, b: f32| ((a + (b - a) * f) * 255.0).clamp(0.0, 255.0) as u8;
            return (mix(c0.0, c1.0), mix(c0.1, c1.1), mix(c0.2, c1.2));
        }
    }
    (255, 255, 204)
}

/// Renders `spectrogram_cols` (time x 256 bands) into a tightly-packed RGB image (row-major, top = Nyquist).
#[allow(dead_code)]
pub fn render_spectrogram_rgb(cols: &[Vec<f32>]) -> (usize, usize, Vec<u8>) {
    let w = cols.len();
    let h = BANDS;
    if w == 0 {
        return (0, 0, Vec::new());
    }
    let mut px = vec![0u8; w * h * 3];
    for x in 0..w {
        for y in 0..h {
            let db = cols[x][h - 1 - y];
            let (r, g, b) = color_rgb((db + 130.0) / 120.0);
            let o = (y * w + x) * 3;
            px[o] = r;
            px[o + 1] = g;
            px[o + 2] = b;
        }
    }
    (w, h, px)
}

fn hann_window(n: usize) -> Vec<f32> {
    let denom = (n - 1) as f32;
    (0..n)
        .map(|i| 0.5 * (1.0 - (2.0 * std::f32::consts::PI * i as f32 / denom).cos()))
        .collect()
}

pub fn analyze(path: &Path) -> Result<AudioReport, String> {
    let file_size = std::fs::metadata(path)
        .map_err(|e| format!("Cannot read file metadata: {e}"))?
        .len();
    let ext = path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_lowercase();

    // Pure-Rust 32-bit FLAC fallback (symphonia 0.5.5 does not support 32-bit FLAC)
    if ext == "flac" {
        if let Some(d) = Flac32Decoder::open(path) {
            if d.bps > 24 {
                return analyze_flac32(path, file_size, ext, d);
            }
        }
    }

    let file = File::open(path).map_err(|e| format!("Cannot open file: {e}"))?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());

    let mut hint = Hint::new();
    if !ext.is_empty() {
        hint.with_extension(&ext);
    }

    let probed = symphonia::default::get_probe()
        .format(
            &hint,
            mss,
            &FormatOptions::default(),
            &MetadataOptions::default(),
        )
        .map_err(|e| format!("Unsupported or invalid audio format: {e}"))?;

    let mut format = probed.format;
    let track = format
        .default_track()
        .ok_or_else(|| "File contains no audio track".to_string())?;
    let track_id = track.id;
    let cp = &track.codec_params;

    let sr = cp
        .sample_rate
        .ok_or_else(|| "Missing sample rate".to_string())? as f64;
    let ch = cp.channels.map(|c| c.count()).unwrap_or(0);
    if ch == 0 {
        return Err("Missing channel count".to_string());
    }

    let (codec, lossy) = match cp.codec {
        CODEC_TYPE_FLAC => ("FLAC".to_string(), false),
        CODEC_TYPE_ALAC => ("ALAC".to_string(), false),
        CODEC_TYPE_MP3 => ("MP3".to_string(), true),
        CODEC_TYPE_AAC => ("AAC".to_string(), true),
        CODEC_TYPE_VORBIS => ("Vorbis".to_string(), true),
        _ => {
            if let Some(name) = symphonia::default::get_codecs()
                .get_codec(cp.codec)
                .map(|c| c.short_name)
            {
                let up = name.to_uppercase();
                let is_lossy = matches!(up.as_str(), "MP3" | "AAC" | "VORBIS" | "OPUS");
                let label = if up.starts_with("PCM_F") {
                    "PCM Float".to_string()
                } else if up.starts_with("PCM_") {
                    "PCM".to_string()
                } else {
                    up
                };
                (label, is_lossy)
            } else {
                (ext.to_uppercase(), false)
            }
        }
    };

    let declared_bits = if lossy {
        None
    } else {
        cp.bits_per_sample
    };
    let est_frames = cp.n_frames.unwrap_or(0) as usize;
    let read_len = est_frames.clamp(1, 16384).max(16384);
    let count = if est_frames > 0 {
        (est_frames / read_len).clamp(1, 240)
    } else {
        240
    };
    let total_chunks = if est_frames > 0 {
        (est_frames + read_len - 1) / read_len
    } else {
        count
    };
    let stride = (total_chunks / count).max(1);

    let mut decoder = symphonia::default::get_codecs()
        .make(cp, &DecoderOptions::default())
        .map_err(|e| format!("Codec initialization failed: {e}"))?;

    let mut planner = FftPlanner::<f32>::new();
    let fft: Arc<dyn rustfft::Fft<f32>> = planner.plan_fft_forward(FFT_N);
    let window = hann_window(FFT_N);
    let half = FFT_N / 2;
    let per_band = half / BANDS;
    let scale = 4.0f32 / ((half * half) as f32);

    let mut fft_buf = vec![Complex::new(0.0f32, 0.0f32); FFT_N];
    let mut mag2 = vec![0.0f32; half];
    let mut avg_power = vec![0.0f64; half];
    let mut used: usize = 0;
    let mut columns: Vec<Vec<f32>> = Vec::new();
    let mut all_cols: Vec<Vec<f32>> = Vec::new();

    let mut pending_mono: Vec<f32> = Vec::with_capacity(read_len * 2);
    let mut or_bits: u32 = 0;
    let mut peak: f32 = 0.0;
    let mut total_decoded_frames: usize = 0;
    let mut chunk_idx: usize = 0;

    let mut process_chunk = |chunk: &[f32]| {
        if chunk_idx % stride == 0 && !chunk.is_empty() {
            let m = chunk.len().min(FFT_N);
            let mut sum_sq = 0.0f32;
            for k in 0..FFT_N {
                let s = if k < m { chunk[k] } else { 0.0 };
                sum_sq += s * s;
                fft_buf[k] = Complex::new(s * window[k], 0.0);
            }
            let rms = (sum_sq / FFT_N as f32).sqrt();
            fft.process(&mut fft_buf);
            for k in 0..half {
                let c = fft_buf[k];
                mag2[k] = (c.re * c.re + c.im * c.im) * scale;
            }
            if half > 1 {
                mag2[0] = mag2[1];
            }
            let mut col = vec![0.0f32; BANDS];
            for b in 0..BANDS {
                let mut s = 0.0f32;
                for k in 0..per_band {
                    s += mag2[b * per_band + k];
                }
                col[b] = 10.0 * (s / per_band as f32 + 1e-20).log10();
            }
            all_cols.push(col.clone());
            if rms > 1e-4 {
                columns.push(col);
                for k in 0..half {
                    avg_power[k] += mag2[k] as f64;
                }
                used += 1;
            }
        }
        chunk_idx += 1;
    };

    loop {
        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(SymphoniaError::IoError(ref e))
                if e.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break;
            }
            Err(SymphoniaError::ResetRequired) => {
                decoder.reset();
                continue;
            }
            Err(_) => break,
        };
        if packet.track_id() != track_id {
            continue;
        }
        let decoded = match decoder.decode(&packet) {
            Ok(d) => d,
            Err(SymphoniaError::DecodeError(_)) => continue,
            Err(_) => break,
        };

        // Track exact raw integer bit usage for zero-padded detection.
        match &decoded {
            AudioBufferRef::S32(buf) => {
                let shift = declared_bits
                    .map(|b| 32u32.saturating_sub(b))
                    .unwrap_or(8);
                for c in 0..buf.spec().channels.count() {
                    for &s in buf.chan(c) {
                        or_bits |= (s >> shift) as u32;
                    }
                }
            }
            AudioBufferRef::S24(buf) => {
                for c in 0..buf.spec().channels.count() {
                    for &s in buf.chan(c) {
                        or_bits |= s.inner() as u32;
                    }
                }
            }
            AudioBufferRef::S16(buf) => {
                for c in 0..buf.spec().channels.count() {
                    for &s in buf.chan(c) {
                        or_bits |= s as u32;
                    }
                }
            }
            _ => {}
        }

        let spec = *decoded.spec();
        let frames = decoded.frames();
        let nch = spec.channels.count().max(1);
        total_decoded_frames += frames;

        let mut sb = SampleBuffer::<f32>::new(decoded.capacity() as u64, spec);
        sb.copy_interleaved_ref(decoded);
        let samples = sb.samples();

        for i in 0..frames {
            let mut acc = 0.0f32;
            for c in 0..nch {
                let v = samples[i * nch + c];
                let av = v.abs();
                if av > peak {
                    peak = av;
                }
                acc += v;
            }
            pending_mono.push(acc / nch as f32);
        }

        while pending_mono.len() >= read_len {
            let chunk: Vec<f32> = pending_mono.drain(0..read_len).collect();
            process_chunk(&chunk);
        }
    }
    if !pending_mono.is_empty() && total_decoded_frames < read_len {
        process_chunk(&pending_mono);
    }

    if used == 0 {
        columns = all_cols.clone();
    }
    if columns.is_empty() {
        return Err("Unable to decode audio samples".to_string());
    }

    let length = if total_decoded_frames > 0 {
        total_decoded_frames
    } else {
        est_frames
    };
    if length == 0 {
        return Err("File contains no audio data".to_string());
    }
    let duration = length as f64 / sr;

    let norm = used.max(1) as f64;
    let mut bands_db = vec![-200.0f32; BANDS];
    for b in 0..BANDS {
        let mut s = 0.0f64;
        for k in 0..per_band {
            s += avg_power[b * per_band + k];
        }
        bands_db[b] = (10.0 * (s / per_band as f64 / norm + 1e-20).log10()) as f32;
    }

    // Steep cliff cutoff detection (exact port of Analyzer.swift)
    let nyq = sr / 2.0;
    let bin_hz = nyq / BANDS as f64;
    let w = (1000.0 / bin_hz).round().max(3.0) as usize;
    let mut best_d: f32 = 0.0;
    let mut best_i: i32 = -1;
    let mut climb: i32 = 0;
    let i_min = w.max((4000.0 / bin_hz) as usize);
    if i_min + w + 1 < BANDS {
        for i in i_min..(BANDS - w - 1) {
            let mut hi = 0.0f32;
            let mut lo = 0.0f32;
            for k in 0..w {
                hi += bands_db[i - k];
                lo += bands_db[i + 1 + k];
            }
            let d = (hi - lo) / w as f32;
            if d >= 25.0 && best_i < 0 {
                best_i = i as i32;
                best_d = d;
            } else if best_i >= 0 && i as i32 == best_i + 1 + climb && d > best_d {
                best_i = i as i32;
                best_d = d;
                climb += 1;
            }
        }
    }
    let has_cliff = best_i >= 0 && best_d >= 25.0;
    let full_band = !has_cliff;
    let cutoff_hz = if has_cliff {
        (best_i + 1) as f64 * bin_hz
    } else {
        nyq
    };
    let cutoff_slope_db = if has_cliff { Some(best_d as f64) } else { None };

    // Effective bit depth from exact raw integer bits
    let effective_bits = if let Some(d) = declared_bits {
        if or_bits == 0 {
            None
        } else {
            Some(d.saturating_sub(or_bits.trailing_zeros()).max(1))
        }
    } else {
        None
    };

    // Gentle-filter upsampling & vintage band-limited heuristics
    let mut gentle_upsample = false;
    let mut limited_vintage = false;
    let mut ultrasonic_drop_db = None;
    if !lossy && sr > 48000.0 {
        let mean_db = |lo_hz: f64, hi_hz: f64| -> Option<f64> {
            let i0 = ((lo_hz / bin_hz) as usize).min(BANDS - 1);
            let i1 = ((hi_hz / bin_hz) as usize).clamp(i0, BANDS - 1);
            let mut sum = 0.0f64;
            for i in i0..=i1 {
                sum += bands_db[i] as f64;
            }
            Some(sum / (i1 - i0 + 1) as f64)
        };
        if let (Some(aud), Some(ultra)) = (
            mean_db(15000.0, 20000.0),
            mean_db(22500.0, nyq.min(44000.0)),
        ) {
            let drop = aud - ultra;
            ultrasonic_drop_db = Some(drop);
            if !has_cliff {
                if ultra < -105.0 && drop > 35.0 && aud > -85.0 {
                    gentle_upsample = true;
                } else if ultra < -100.0 && aud <= -85.0 {
                    limited_vintage = true;
                }
            }
        }
    }

    // Dithered 16-in-24 flat noise floor heuristic (calibrated for N=8192 Hann FFT)
    let mut dither_suspect = false;
    let mut noise_floor_db = None;
    if !lossy {
        if let (Some(d), Some(e)) = (declared_bits, effective_bits) {
            if d >= 24 && e > 16 {
                let start_b = ((BANDS as f64) * 0.85) as usize;
                let tail: Vec<f64> = bands_db[start_b..BANDS].iter().map(|&v| v as f64).collect();
                if !tail.is_empty() {
                    let mean = tail.iter().sum::<f64>() / tail.len() as f64;
                    let var = tail.iter().map(|v| (v - mean) * (v - mean)).sum::<f64>()
                        / tail.len() as f64;
                    let std_dev = var.sqrt();
                    noise_floor_db = Some(mean + 10.0 * (half as f64).log10());
                    if mean > -130.5
                        && mean < -122.0
                        && std_dev < 1.8
                        && (sr <= 48000.0 || ultrasonic_drop_db.unwrap_or(0.0) < 15.0)
                    {
                        dither_suspect = true;
                    }
                }
            }
        }
    }

    let claims_hires = sr > 48000.0 || declared_bits.unwrap_or(0) >= 24;
    let verdict = if lossy {
        Verdict::LossyFormat
    } else {
        let mut bad = false;
        if sr > 48000.0 && cutoff_hz < 23000.0 {
            bad = true;
        }
        if cutoff_hz < 20800.0 && cutoff_slope_db.unwrap_or(0.0) > 18.0 {
            bad = true;
        }
        if gentle_upsample {
            bad = true;
        }
        if declared_bits.unwrap_or(0) >= 24 && effective_bits.unwrap_or(24) <= 16 {
            bad = true;
        }
        if !bad {
            if limited_vintage || dither_suspect {
                Verdict::NeedsReview
            } else if claims_hires {
                Verdict::Genuine
            } else {
                Verdict::Standard
            }
        } else if claims_hires
            && ((sr > 48000.0 && cutoff_hz < 23000.0)
                || gentle_upsample
                || (declared_bits.unwrap_or(0) >= 24 && effective_bits.unwrap_or(24) <= 16))
        {
            Verdict::FakeHiRes
        } else {
            Verdict::LossyTranscode
        }
    };

    let peak_db = if peak > 0.0 {
        Some(20.0 * (peak as f64).log10())
    } else {
        None
    };
    let bitrate_kbps = if duration > 0.0 {
        file_size as f64 * 8.0 / duration / 1000.0
    } else {
        0.0
    };
    let spec_cols = if all_cols.is_empty() {
        columns
    } else {
        all_cols
    };
    let tag_entries = read_tag_entries(path);
    let tag_suspect = tag_entries.iter().any(|t| t.is_garbled);
    let can_write_tags = ext == "flac" || ext == "mp3";

    Ok(AudioReport {
        file_name: path
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_string(),
        path: path.to_string_lossy().to_string(),
        container: ext.to_uppercase(),
        codec,
        sample_rate: sr,
        channels: ch,
        declared_bits,
        effective_bits,
        duration,
        file_size,
        bitrate_kbps,
        peak_db,
        cutoff_hz,
        cutoff_slope_db,
        verdict,
        bands_db,
        spectrogram_cols: spec_cols,
        tag_entries,
        tag_suspect,
        can_write_tags,
        gentle_upsample,
        limited_bandwidth_vintage: limited_vintage,
        dither_suspect,
        ultrasonic_drop_db,
        noise_floor_db,
        lossy,
        full_band,
    })
}

fn analyze_flac32(
    path: &Path,
    file_size: u64,
    ext: String,
    mut decoder: Flac32Decoder,
) -> Result<AudioReport, String> {
    let sr = decoder.sample_rate;
    let ch = decoder.channels;
    let declared_bits = Some(decoder.bps);
    let est_frames = if decoder.total_samples > 0 {
        decoder.total_samples
    } else {
        (file_size as usize) * 2 / (ch * (decoder.bps as usize / 8).max(1)).max(1)
    };
    if est_frames == 0 {
        return Err("File contains no audio data".to_string());
    }
    let read_len = est_frames.min(16384);
    let count = (est_frames / read_len).clamp(1, 240);
    let total_chunks = (est_frames + read_len - 1) / read_len;
    let stride = (total_chunks / count).max(1);

    let mut planner = FftPlanner::<f32>::new();
    let fft: Arc<dyn rustfft::Fft<f32>> = planner.plan_fft_forward(FFT_N);
    let window = hann_window(FFT_N);
    let half = FFT_N / 2;
    let per_band = half / BANDS;
    let scale = 4.0f32 / ((half * half) as f32);

    let mut fft_buf = vec![Complex::new(0.0f32, 0.0f32); FFT_N];
    let mut mag2 = vec![0.0f32; half];
    let mut avg_power = vec![0.0f64; half];
    let mut used = 0usize;
    let mut columns: Vec<Vec<f32>> = Vec::new();
    let mut all_cols: Vec<Vec<f32>> = Vec::new();
    let mut peak = 0.0f32;
    let mut decoded_frames = 0usize;
    let mut chunk_idx = 0usize;

    while let Some((chunk, pk)) = decoder.read_mono_chunk(read_len) {
        decoded_frames += chunk.len();
        if pk > peak {
            peak = pk;
        }
        if chunk_idx % stride == 0 {
            let m = chunk.len().min(FFT_N);
            let mut sum_sq = 0.0f32;
            for k in 0..FFT_N {
                let s = if k < m { chunk[k] } else { 0.0 };
                sum_sq += s * s;
                fft_buf[k] = Complex::new(s * window[k], 0.0);
            }
            let rms = (sum_sq / FFT_N as f32).sqrt();
            fft.process(&mut fft_buf);
            for k in 0..half {
                let c = fft_buf[k];
                mag2[k] = (c.re * c.re + c.im * c.im) * scale;
            }
            if half > 1 {
                mag2[0] = mag2[1];
            }
            let mut col = vec![0.0f32; BANDS];
            for b in 0..BANDS {
                let mut s = 0.0f32;
                for k in 0..per_band {
                    s += mag2[b * per_band + k];
                }
                col[b] = 10.0 * (s / per_band as f32 + 1e-20).log10();
            }
            all_cols.push(col.clone());
            if rms > 1e-4 {
                columns.push(col);
                for k in 0..half {
                    avg_power[k] += mag2[k] as f64;
                }
                used += 1;
            }
        }
        chunk_idx += 1;
    }
    if used == 0 {
        columns = all_cols.clone();
    }
    if columns.is_empty() {
        return Err("Unable to decode 32-bit FLAC samples".to_string());
    }

    let length = decoded_frames.max(est_frames);
    let duration = length as f64 / sr;
    let norm = used.max(1) as f64;
    let mut bands_db = vec![-200.0f32; BANDS];
    for b in 0..BANDS {
        let mut s = 0.0f64;
        for k in 0..per_band {
            s += avg_power[b * per_band + k];
        }
        bands_db[b] = (10.0 * (s / per_band as f64 / norm + 1e-20).log10()) as f32;
    }

    let nyq = sr / 2.0;
    let bin_hz = nyq / BANDS as f64;
    let w = (1000.0 / bin_hz).round().max(3.0) as usize;
    let mut best_d: f32 = 0.0;
    let mut best_i: i32 = -1;
    let mut climb: i32 = 0;
    let i_min = w.max((4000.0 / bin_hz) as usize);
    if i_min + w + 1 < BANDS {
        for i in i_min..(BANDS - w - 1) {
            let mut hi = 0.0f32;
            let mut lo = 0.0f32;
            for k in 0..w {
                hi += bands_db[i - k];
                lo += bands_db[i + 1 + k];
            }
            let d = (hi - lo) / w as f32;
            if d >= 25.0 && best_i < 0 {
                best_i = i as i32;
                best_d = d;
            } else if best_i >= 0 && i as i32 == best_i + 1 + climb && d > best_d {
                best_i = i as i32;
                best_d = d;
                climb += 1;
            }
        }
    }
    let has_cliff = best_i >= 0 && best_d >= 25.0;
    let cutoff_hz = if has_cliff {
        (best_i + 1) as f64 * bin_hz
    } else {
        nyq
    };
    let cutoff_slope_db = if has_cliff { Some(best_d as f64) } else { None };
    let effective_bits = decoder.effective_bits();

    let mut gentle_upsample = false;
    let mut limited_vintage = false;
    let mut ultrasonic_drop_db = None;
    if sr > 48000.0 {
        let mean_db = |lo_hz: f64, hi_hz: f64| -> f64 {
            let i0 = ((lo_hz / bin_hz) as usize).min(BANDS - 1);
            let i1 = ((hi_hz / bin_hz) as usize).clamp(i0, BANDS - 1);
            let sum: f64 = (i0..=i1).map(|i| bands_db[i] as f64).sum();
            sum / (i1 - i0 + 1) as f64
        };
        let aud = mean_db(15000.0, 20000.0);
        let ultra = mean_db(22500.0, nyq.min(44000.0));
        let drop = aud - ultra;
        ultrasonic_drop_db = Some(drop);
        if !has_cliff {
            if ultra < -105.0 && drop > 35.0 && aud > -85.0 {
                gentle_upsample = true;
            } else if ultra < -100.0 && aud <= -85.0 {
                limited_vintage = true;
            }
        }
    }

    let mut bad = false;
    if sr > 48000.0 && cutoff_hz < 23000.0 {
        bad = true;
    }
    if cutoff_hz < 20800.0 && cutoff_slope_db.unwrap_or(0.0) > 18.0 {
        bad = true;
    }
    if gentle_upsample {
        bad = true;
    }
    if effective_bits.unwrap_or(32) <= 16 {
        bad = true;
    }
    let verdict = if !bad {
        if limited_vintage {
            Verdict::NeedsReview
        } else {
            Verdict::Genuine
        }
    } else {
        Verdict::FakeHiRes
    };

    let tag_entries = read_tag_entries(path);
    let tag_suspect = tag_entries.iter().any(|t| t.is_garbled);

    Ok(AudioReport {
        file_name: path.file_name().and_then(|s| s.to_str()).unwrap_or("").to_string(),
        path: path.to_string_lossy().to_string(),
        container: ext.to_uppercase(),
        codec: "FLAC".to_string(),
        sample_rate: sr,
        channels: ch,
        declared_bits,
        effective_bits,
        duration,
        file_size,
        bitrate_kbps: if duration > 0.0 { file_size as f64 * 8.0 / duration / 1000.0 } else { 0.0 },
        peak_db: if peak > 0.0 { Some(20.0 * (peak as f64).log10()) } else { None },
        cutoff_hz,
        cutoff_slope_db,
        verdict,
        bands_db,
        spectrogram_cols: if all_cols.is_empty() { columns } else { all_cols },
        tag_entries,
        tag_suspect,
        can_write_tags: true,
        gentle_upsample,
        limited_bandwidth_vintage: limited_vintage,
        dither_suspect: false,
        ultrasonic_drop_db,
        noise_floor_db: None,
        lossy: false,
        full_band: !has_cliff,
    })
}
