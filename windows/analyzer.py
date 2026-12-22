"""Audio Inspector analysis engine (Windows/cross-platform port of Analyzer.swift).

Supports FLAC (up to 32-bit), WAV, AIFF, OGG via soundfile, and MP3, M4A/ALAC,
AAC, MP4, etc. via PyAV (bundled FFmpeg libraries, no external install needed).
"""

from __future__ import annotations

import math
import os
import struct
import sys
from dataclasses import dataclass, field
from enum import Enum
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np

FFT_N = 8192
BANDS = 256
SUPPORTED_EXTS = {
    ".flac", ".wav", ".wave", ".aif", ".aiff", ".aifc",
    ".m4a", ".mp3", ".alac", ".caf", ".aac", ".mp4", ".ogg", ".opus",
}


class Verdict(Enum):
    GENUINE = "genuine"
    STANDARD = "standard"
    FAKE_HIRES = "fake_hires"
    LOSSY_TRANSCODE = "lossy_transcode"
    LOSSY_FORMAT = "lossy_format"

    def localized_title(self, lang: str = "zh") -> str:
        titles: Dict[str, Dict[Verdict, str]] = {
            "zh": {
                Verdict.GENUINE: "看起來是真 Hi-Res",
                Verdict.STANDARD: "規格正常",
                Verdict.FAKE_HIRES: "疑似假 Hi-Res",
                Verdict.LOSSY_TRANSCODE: "疑似有損來源轉檔",
                Verdict.LOSSY_FORMAT: "有損格式",
            },
            "en": {
                Verdict.GENUINE: "Likely Genuine Hi-Res",
                Verdict.STANDARD: "Normal Specs",
                Verdict.FAKE_HIRES: "Suspected Fake Hi-Res",
                Verdict.LOSSY_TRANSCODE: "Suspected Lossy Transcode",
                Verdict.LOSSY_FORMAT: "Lossy Format",
            },
        }
        return titles.get(lang, titles["zh"])[self]

    @property
    def title(self) -> str:
        return self.localized_title("zh")

    @property
    def color_hex(self) -> str:
        return {
            Verdict.GENUINE: "#22a055",
            Verdict.STANDARD: "#22a055",
            Verdict.FAKE_HIRES: "#dc3545",
            Verdict.LOSSY_TRANSCODE: "#dc3545",
            Verdict.LOSSY_FORMAT: "#e07b1a",
        }[self]


@dataclass
class AudioReport:
    file_name: str
    path: str
    container: str
    codec: str
    sample_rate: float
    channels: int
    declared_bits: Optional[int]
    effective_bits: Optional[int]
    duration: float
    file_size: int
    bitrate_kbps: float
    peak_db: Optional[float]
    cutoff_hz: Optional[float]
    cutoff_slope_db: Optional[float]
    verdict: Verdict
    findings: List[str]
    bands_db: np.ndarray            # shape (256,), float32
    spectrogram_rgb: Optional[np.ndarray]  # shape (256, W, 3), uint8
    tags: List[Tuple[str, str]] = field(default_factory=list)
    tag_suspect: bool = False
    lossy: bool = False
    full_band: bool = False


ERROR_MESSAGES: Dict[str, Dict[str, str]] = {
    "file_not_found": {
        "zh": "找不到檔案",
        "en": "File not found",
    },
    "no_audio_track": {
        "zh": "檔案沒有音訊軌道",
        "en": "File contains no audio stream",
    },
    "invalid_audio_params": {
        "zh": "無法取得取樣率或聲道數",
        "en": "Unable to read sample rate or channel count",
    },
    "unsupported_format": {
        "zh": "無法讀取（不支援的格式？）：{detail}",
        "en": "Unable to read (unsupported format?): {detail}",
    },
    "no_audio_data": {
        "zh": "檔案沒有音訊資料",
        "en": "File contains no audio data",
    },
    "no_audio_samples": {
        "zh": "無法取得音訊樣本",
        "en": "Unable to decode audio samples",
    },
    "analyze_failed": {
        "zh": "分析失敗",
        "en": "Analysis failed",
    },
}


def localize_error(code: str, detail: str = "", lang: str = "zh") -> str:
    l = lang if lang in ("zh", "en") else "zh"
    if code in ERROR_MESSAGES:
        return ERROR_MESSAGES[code][l].format(detail=detail)
    return detail if detail else ERROR_MESSAGES["analyze_failed"][l]


class AnalyzeError(Exception):
    def __init__(self, message: str, code: str = "", detail: str = ""):
        super().__init__(message)
        self.code = code
        self.detail = detail


# --- Tag reading & garbled detection ---

TAG_LABELS: Dict[str, Dict[str, str]] = {
    "zh": {
        "title": "曲名",
        "artist": "演出者",
        "album": "專輯",
        "album_artist": "專輯演出者",
        "track": "音軌",
        "disc": "碟號",
        "date": "日期",
        "genre": "類型",
        "composer": "作曲",
    },
    "en": {
        "title": "Title",
        "artist": "Artist",
        "album": "Album",
        "album_artist": "Album Artist",
        "track": "Track",
        "disc": "Disc",
        "date": "Date",
        "genre": "Genre",
        "composer": "Composer",
    },
}


def format_tag_label(key: str, lang: str = "zh") -> str:
    return TAG_LABELS.get(lang, TAG_LABELS["zh"]).get(key, key)


_TAG_MAP: List[Tuple[str, List[str]]] = [
    ("title", ["TITLE", "TIT2", "©NAM", "NAM"]),
    ("artist", ["ARTIST", "TPE1", "©ART", "ART"]),
    ("album", ["ALBUM", "TALB", "ALBUMNAME", "©ALB", "ALB"]),
    ("album_artist", ["ALBUMARTIST", "ALBUM ARTIST", "TPE2", "AART"]),
    ("track", ["TRACKNUMBER", "TRACK", "TRCK", "TRKN"]),
    ("disc", ["DISCNUMBER", "DISC", "TPOS", "DISK"]),
    ("date", ["DATE", "YEAR", "TDRC", "TYER", "CREATIONDATE", "©DAY", "DAY"]),
    ("genre", ["GENRE", "TCON", "TYPE", "©GEN"]),
    ("composer", ["COMPOSER", "TCOM", "©WRT"]),
]


def _flac_streaminfo_bits(path: str) -> Optional[int]:
    try:
        with open(path, "rb") as f:
            d = f.read(64)
        if len(d) < 26 or d[0:2] != b"fL":
            return None
        b12, b13 = d[20], d[21]
        return (((b12 & 1) << 4) | (b13 >> 4)) + 1
    except OSError:
        return None


def _flac_vorbis_tags(path: str) -> List[Tuple[str, str]]:
    try:
        with open(path, "rb") as f:
            if f.read(4) != b"fLaC":
                return []
            while True:
                hd = f.read(4)
                if len(hd) < 4:
                    return []
                last = (hd[0] & 0x80) != 0
                btype = hd[0] & 0x7F
                length = (hd[1] << 16) | (hd[2] << 8) | hd[3]
                if btype == 4:
                    if length >= 16_000_000:
                        return []
                    data = f.read(length)
                    if len(data) < length:
                        return []
                    pos = 0
                    if pos + 4 > len(data):
                        return []
                    vendor_len = struct.unpack_from("<I", data, pos)[0]
                    pos += 4 + vendor_len
                    if pos + 4 > len(data):
                        return []
                    count = struct.unpack_from("<I", data, pos)[0]
                    pos += 4
                    out: List[Tuple[str, str]] = []
                    for _ in range(count):
                        if pos + 4 > len(data):
                            break
                        slen = struct.unpack_from("<I", data, pos)[0]
                        pos += 4
                        if pos + slen > len(data):
                            break
                        text = data[pos:pos + slen].decode("utf-8", errors="replace")
                        pos += slen
                        if "=" in text:
                            k, v = text.split("=", 1)
                            out.append((k.upper(), v))
                    return out
                if last:
                    return []
                f.seek(length, os.SEEK_CUR)
    except OSError:
        return []


def _format_tag_value(v) -> str:
    if v is None:
        return ""
    if isinstance(v, (list, tuple)):
        if len(v) == 2 and all(isinstance(x, int) for x in v):
            return f"{v[0]}/{v[1]}" if v[1] else str(v[0])
        return ", ".join(str(x) for x in v if x is not None)
    return str(v)


def read_tags(path: str) -> List[Tuple[str, str]]:
    raw: List[Tuple[str, str]] = []
    ext = Path(path).suffix.lower()

    if ext == ".flac":
        raw = _flac_vorbis_tags(path)

    if not raw:
        try:
            import mutagen

            audio = mutagen.File(path, easy=False)
            if audio is not None and audio.tags is not None:
                for key, val in audio.tags.items():
                    k = str(key).upper()
                    # Normalize ID3 frame names like TDRC: -> TDRC
                    if ":" in k:
                        k = k.split(":", 1)[0]
                    if hasattr(val, "text"):
                        s = _format_tag_value(val.text)
                    else:
                        s = _format_tag_value(val)
                    if s:
                        raw.append((k, s))
        except Exception:
            pass

    out: List[Tuple[str, str]] = []
    for label, keys in _TAG_MAP:
        for rk, rv in raw:
            if rk in keys and rv.strip():
                out.append((label, rv))
                break
    return out


def looks_garbled(s: str) -> bool:
    if "\uFFFD" in s:
        return True
    run = 0
    for ch in s:
        cp = ord(ch)
        if 0x80 <= cp <= 0x9F or cp == 0xFFFD:
            return True
        if 0xA0 <= cp <= 0xFF:
            run += 1
            if run >= 3:
                return True
        else:
            run = 0
    if "Ã" in s or "Â" in s or "â€" in s:
        return True
    return False


# --- Colormap & spectrogram ---

_STOPS: List[Tuple[float, Tuple[float, float, float]]] = [
    (0.0, (0.0, 0.0, 0.02)),
    (0.2, (0.2, 0.03, 0.4)),
    (0.4, (0.55, 0.1, 0.4)),
    (0.6, (0.9, 0.3, 0.2)),
    (0.8, (0.99, 0.65, 0.1)),
    (1.0, (1.0, 1.0, 0.8)),
]


def make_spectrogram_rgb(columns: List[np.ndarray]) -> Optional[np.ndarray]:
    if not columns:
        return None
    # mat shape: (BANDS, W), top row = highest frequency
    mat = np.stack(columns, axis=1)[::-1, :]
    x = np.clip((mat + 130.0) / 120.0, 0.0, 1.0)

    stop_x = np.array([s[0] for s in _STOPS], dtype=np.float32)
    stop_r = np.array([s[1][0] for s in _STOPS], dtype=np.float32)
    stop_g = np.array([s[1][1] for s in _STOPS], dtype=np.float32)
    stop_b = np.array([s[1][2] for s in _STOPS], dtype=np.float32)

    r = np.interp(x, stop_x, stop_r)
    g = np.interp(x, stop_x, stop_g)
    b = np.interp(x, stop_x, stop_b)
    rgb = np.stack([r, g, b], axis=-1)
    return np.clip(rgb * 255.0, 0, 255).astype(np.uint8)


# --- Cutoff detection (matching Analyzer.swift) ---

def detect_cutoff(bands_db: np.ndarray, sample_rate: float) -> Tuple[bool, float, Optional[float]]:
    nyq = sample_rate / 2.0
    bin_hz = nyq / float(BANDS)
    w = max(3, int(round(1000.0 / bin_hz)))
    best_d = 0.0
    best_i = -1
    climb = 0
    i_min = max(w, int(4000.0 / bin_hz))
    if i_min < BANDS - w - 1:
        for i in range(i_min, BANDS - w - 1):
            hi = float(np.sum(bands_db[i - w + 1:i + 1]))
            lo = float(np.sum(bands_db[i + 1:i + 1 + w]))
            d = (hi - lo) / float(w)
            if d >= 25.0 and best_i < 0:
                best_i = i
                best_d = d
            elif best_i >= 0 and i == best_i + 1 + climb and d > best_d:
                best_i = i
                best_d = d
                climb += 1
    has_cliff = best_i >= 0 and best_d >= 25.0
    full_band = not has_cliff
    cutoff = float(best_i + 1) * bin_hz if has_cliff else nyq
    slope = float(best_d) if has_cliff else None
    return full_band, cutoff, slope


def _trailing_zeros(val: int) -> int:
    if val == 0:
        return 64
    return (val & -val).bit_length() - 1


# --- Decoders ---

def _open_soundfile(path: str):
    import soundfile as sf

    info = sf.info(path)
    sr = float(info.samplerate)
    ch = int(info.channels)
    length = int(info.frames)
    ext = Path(path).suffix.upper().lstrip(".")
    fmt = (info.format or ext).upper()
    subtype = (info.subtype or "").upper()
    lossy = fmt in {"MP3", "OGG", "VORBIS", "OPUS", "AAC"} or "MP3" in subtype or "VORBIS" in subtype

    declared: Optional[int] = None
    codec = fmt
    if fmt == "FLAC":
        codec = "FLAC"
        declared = _flac_streaminfo_bits(path)
        if declared is None:
            if "24" in subtype:
                declared = 24
            elif "32" in subtype:
                declared = 32
            elif "16" in subtype:
                declared = 16
            elif "8" in subtype:
                declared = 8
    elif "FLOAT" in subtype or "DOUBLE" in subtype:
        codec = "PCM Float"
        declared = 32 if "FLOAT" in subtype else 64
    elif "PCM_16" in subtype:
        codec = "PCM"
        declared = 16
    elif "PCM_24" in subtype:
        codec = "PCM"
        declared = 24
    elif "PCM_32" in subtype:
        codec = "PCM"
        declared = 32
    elif "PCM_U8" in subtype or "PCM_S8" in subtype:
        codec = "PCM"
        declared = 8
    elif lossy:
        declared = None

    read_int32 = (not lossy) and (codec != "PCM Float") and (declared in (8, 16, 20, 24, 32))
    shift = max(0, 32 - declared) if (read_int32 and declared is not None) else 0

    def iter_chunks(chunk_size: int):
        with sf.SoundFile(path, mode="r") as f:
            while True:
                if read_int32:
                    raw = f.read(chunk_size, dtype="int32", always_2d=True)
                    if raw.shape[0] == 0:
                        break
                    # float64 -> float32 normalized to [-1, 1]
                    flt = (raw.astype(np.float32) / float(1 << 31))
                    yield flt, raw >> shift
                else:
                    raw = f.read(chunk_size, dtype="float32", always_2d=True)
                    if raw.shape[0] == 0:
                        break
                    yield raw, None

    return sr, ch, length, codec, lossy, declared, iter_chunks


def _open_pyav(path: str):
    import av

    container = av.open(path)
    audio_streams = [s for s in container.streams if s.type == "audio"]
    if not audio_streams:
        container.close()
        raise AnalyzeError(localize_error("no_audio_track", lang="zh"), code="no_audio_track")
    stream = audio_streams[0]
    codec_name = (stream.codec_context.name or "").lower()
    sr = float(stream.codec_context.sample_rate or 0)
    ch = int(stream.codec_context.channels or 0)
    if sr <= 0 or ch <= 0:
        container.close()
        raise AnalyzeError(localize_error("invalid_audio_params", lang="zh"), code="invalid_audio_params")

    if stream.duration is not None and stream.time_base is not None:
        length = int(round(float(stream.duration * stream.time_base) * sr))
    elif container.duration is not None:
        length = int(round(float(container.duration) / float(av.time_base) * sr))
    else:
        length = 0

    lossy = False
    codec = codec_name.upper()
    declared: Optional[int] = None
    if codec_name == "flac":
        codec = "FLAC"
        declared = _flac_streaminfo_bits(path)
    elif codec_name == "alac":
        codec = "ALAC"
        declared = stream.codec_context.bits_per_raw_sample or None
        if not declared:
            fmt_name = (stream.codec_context.format.name if stream.codec_context.format else "")
            if "16" in fmt_name:
                declared = 16
            elif "32" in fmt_name:
                declared = 24
    elif codec_name.startswith("pcm_"):
        codec = "PCM Float" if "f" in codec_name[4:5] else "PCM"
        if "16" in codec_name:
            declared = 16
        elif "24" in codec_name:
            declared = 24
        elif "32" in codec_name:
            declared = 32
        elif "64" in codec_name:
            declared = 64
        elif "8" in codec_name:
            declared = 8
    elif codec_name in {"mp3", "mp3float"}:
        codec = "MP3"
        lossy = True
    elif codec_name in {"aac", "aac_latm"}:
        codec = "AAC"
        lossy = True
    elif codec_name in {"vorbis", "opus", "wmav1", "wmav2"}:
        lossy = True

    if lossy:
        declared = None

    def iter_chunks(chunk_size: int):
        resampler = av.AudioResampler(format="flt", layout=stream.codec_context.layout, rate=int(sr))
        buf_parts: List[np.ndarray] = []
        buf_len = 0
        try:
            for frame in container.decode(stream):
                for rf in resampler.resample(frame):
                    arr = rf.to_ndarray()  # shape (1, samples*ch) for packed flt
                    arr = arr.reshape(-1, ch)
                    buf_parts.append(arr)
                    buf_len += arr.shape[0]
                    while buf_len >= chunk_size:
                        joined = np.concatenate(buf_parts, axis=0)
                        yield joined[:chunk_size], None
                        rem = joined[chunk_size:]
                        buf_parts = [rem] if rem.shape[0] > 0 else []
                        buf_len = rem.shape[0]
            # flush remaining
            for rf in resampler.resample(None):
                arr = rf.to_ndarray().reshape(-1, ch)
                buf_parts.append(arr)
                buf_len += arr.shape[0]
            if buf_len > 0:
                joined = np.concatenate(buf_parts, axis=0)
                yield joined, None
        finally:
            container.close()

    return sr, ch, length, codec, lossy, declared, iter_chunks


def format_findings(report: AudioReport, lang: str = "zh") -> List[str]:
    l = lang if lang in ("zh", "en") else "zh"
    codec = report.codec
    sr = report.sample_rate
    nyq = sr / 2.0
    declared = report.declared_bits
    eff_bits = report.effective_bits
    cutoff = report.cutoff_hz if report.cutoff_hz is not None else nyq
    slope = report.cutoff_slope_db
    lossy = report.lossy or report.verdict == Verdict.LOSSY_FORMAT
    full_band = report.full_band
    claims_hires = sr > 48000 or (declared or 0) >= 24

    findings: List[str] = []
    cut_k = cutoff / 1000.0
    bad = False

    if lossy:
        if l == "en":
            findings.append(f"{codec} is a lossy compressed format and not Hi-Res.")
            findings.append(f"Effective frequency ceiling is around {cut_k:.1f} kHz.")
        else:
            findings.append(f"{codec} 為有損壓縮格式，不屬於 Hi-Res。")
            findings.append(f"頻譜有效上限約 {cut_k:.1f} kHz。")
    else:
        if sr > 48000 and cutoff < 23000:
            bad = True
            if l == "en":
                findings.append(
                    f"Sample rate is {sr / 1000.0:.1f} kHz, but the spectrum cuts off around "
                    f"{cut_k:.1f} kHz — consistent with upsampling from a 44.1/48 kHz (CD or lossy) source."
                )
            else:
                findings.append(
                    f"取樣率 {sr / 1000.0:.1f} kHz，但頻譜在約 {cut_k:.1f} kHz 即截止 —— "
                    "與 44.1/48 kHz 來源（或 CD / 有損檔）升頻後的特徵相符。"
                )
        if cutoff < 20800 and (slope or 0.0) > 18.0:
            bad = True
            if l == "en":
                if cut_k < 17.0:
                    guess = "~128 kbps MP3/AAC"
                elif cut_k < 19.5:
                    guess = "~192–256 kbps MP3/AAC"
                else:
                    guess = "high-bitrate MP3/AAC"
                findings.append(
                    f"Steep low-pass cutoff around {cut_k:.1f} kHz (slope {slope or 0.0:.0f} dB), "
                    f"typical of lossy encoding ({guess})."
                )
            else:
                if cut_k < 17.0:
                    guess = "約 128 kbps MP3/AAC"
                elif cut_k < 19.5:
                    guess = "約 192–256 kbps MP3/AAC"
                else:
                    guess = "高碼率 MP3/AAC"
                findings.append(
                    f"約 {cut_k:.1f} kHz 處有陡峭的低通截止（斜率 {slope or 0.0:.0f} dB），"
                    f"典型有損編碼特徵（{guess}）。"
                )
        if declared is not None and declared >= 24 and eff_bits is not None and eff_bits <= 16:
            bad = True
            if l == "en":
                findings.append(
                    f"Declared {declared}-bit, but only {eff_bits} bits are actually used "
                    "(lower bits are all zero) — zero-padded 16-bit content."
                )
            else:
                findings.append(
                    f"宣稱 {declared} bit，但實際只用到 {eff_bits} bit（低位元全為 0）—— 16 bit 內容補零而成。"
                )

        if not bad:
            if claims_hires:
                if full_band:
                    if l == "en":
                        findings.append(
                            f"Spectrum extends near Nyquist ({nyq / 1000.0:.1f} kHz) with no artificial cutoff."
                        )
                    else:
                        findings.append(
                            f"頻譜延伸至接近 Nyquist（{nyq / 1000.0:.1f} kHz），沒有人為截止。"
                        )
                else:
                    if l == "en":
                        findings.append(
                            f"Spectrum extends to around {cut_k:.1f} kHz, beyond CD bandwidth, with no obvious upsampling cutoff."
                        )
                    else:
                        findings.append(
                            f"頻譜延伸至約 {cut_k:.1f} kHz，超過 CD 頻寬，無明顯升頻截止。"
                        )
                if declared is not None and declared >= 24 and eff_bits is not None:
                    if l == "en":
                        findings.append(f"Effective bit depth is approximately {eff_bits} bit.")
                    else:
                        findings.append(f"實際使用位元深度約 {eff_bits} bit。")
            else:
                if l == "en":
                    findings.append(f"Spectrum extends to around {cut_k:.1f} kHz with no abnormal cutoff.")
                else:
                    findings.append(f"頻譜延伸至約 {cut_k:.1f} kHz，沒有異常截止。")

    if l == "en":
        findings.append(
            "Note: Heuristic spectral analysis for reference only; recordings with naturally limited bandwidth "
            "(e.g., vintage recordings) may trigger false positives."
        )
    else:
        findings.append("※ 為頻譜啟發式判斷，僅供參考；本身頻寬有限的錄音（如老錄音）可能誤判。")
    return findings


def analyze(path: str) -> AudioReport:
    if not os.path.isfile(path):
        raise AnalyzeError(localize_error("file_not_found", lang="zh"), code="file_not_found")

    size = os.path.getsize(path)
    ext = Path(path).suffix.upper().lstrip(".")

    try:
        sr, ch, length, codec, lossy, declared, iter_chunks = _open_soundfile(path)
    except Exception as sf_err:
        try:
            sr, ch, length, codec, lossy, declared, iter_chunks = _open_pyav(path)
        except AnalyzeError:
            raise
        except Exception as av_err:
            detail = f"{av_err} (soundfile: {sf_err})"
            raise AnalyzeError(
                localize_error("unsupported_format", detail=detail, lang="zh"),
                code="unsupported_format",
                detail=detail,
            )

    if length <= 0 and size > 0:
        # fallback estimate so chunk stride works
        length = int(max(1, size * 2 // max(1, ch * ((declared or 16) // 8))))
    if sr <= 0 or ch <= 0 or length <= 0:
        raise AnalyzeError(localize_error("no_audio_data", lang="zh"), code="no_audio_data")

    duration = length / sr
    read_len = int(min(16384, length))
    count = max(1, min(240, int(length // read_len)))
    total_chunks = int((length + read_len - 1) // read_len)
    stride = max(1, total_chunks // count)

    n = FFT_N
    half = n // 2
    per_band = half // BANDS
    window = np.hanning(n).astype(np.float32)
    scale = 1.0 / float((n // 2) * (n // 2))

    avg_power = np.zeros(half, dtype=np.float64)
    used = 0
    columns: List[np.ndarray] = []
    all_cols: List[np.ndarray] = []
    peak = 0.0
    or_bits = 0
    has_int_or = False
    or_int = 0
    actual_frames = 0

    for chunk_idx, (flt, int_arr) in enumerate(iter_chunks(read_len)):
        actual_frames += flt.shape[0]
        if chunk_idx % stride != 0:
            continue
        fl = flt.shape[0]
        if fl <= 0:
            continue

        pk = float(np.max(np.abs(flt)))
        if pk > peak:
            peak = pk

        if int_arr is not None:
            has_int_or = True
            or_int |= int(np.bitwise_or.reduce(int_arr.ravel()))
        else:
            v = np.rint(flt * 8388608.0).astype(np.int32)
            or_bits |= int(np.bitwise_or.reduce(v.ravel()))

        mix = np.zeros(n, dtype=np.float32)
        m = min(fl, n)
        mix[:m] = np.mean(flt[:m, :], axis=1)
        rms = float(np.sqrt(np.mean(mix * mix)))

        spec = np.fft.rfft(mix * window)[:half]
        mag2 = (spec.real * spec.real + spec.imag * spec.imag).astype(np.float32) * scale
        if half > 1:
            mag2[0] = mag2[1]

        band_mean = mag2[:BANDS * per_band].reshape(BANDS, per_band).mean(axis=1)
        col = (10.0 * np.log10(band_mean + 1e-20)).astype(np.float32)
        all_cols.append(col)
        if rms > 1e-4:
            columns.append(col)
            avg_power += mag2.astype(np.float64)
            used += 1

    if actual_frames > 0 and length <= 0:
        duration = actual_frames / sr

    if used == 0:
        columns = all_cols
    if not columns:
        raise AnalyzeError(localize_error("no_audio_samples", lang="zh"), code="no_audio_samples")

    norm = float(max(used, 1))
    avg_band_mean = avg_power[:BANDS * per_band].reshape(BANDS, per_band).mean(axis=1) / norm
    bands_db = (10.0 * np.log10(avg_band_mean + 1e-20)).astype(np.float32)

    full_band, cutoff, slope = detect_cutoff(bands_db, sr)
    nyq = sr / 2.0

    if has_int_or:
        eff_bits: Optional[int] = None if or_int == 0 else max(1, (declared or 32) - _trailing_zeros(or_int))
    else:
        eff_bits = None if or_bits == 0 else max(1, 24 - _trailing_zeros(or_bits))

    peak_db: Optional[float] = 20.0 * math.log10(peak) if peak > 0 else None
    bitrate = (size * 8.0 / duration / 1000.0) if duration > 0 else 0.0

    # Verdict (exact port of Analyzer.swift)
    verdict = Verdict.STANDARD
    claims_hires = sr > 48000 or (declared or 0) >= 24
    bad = False

    if lossy:
        verdict = Verdict.LOSSY_FORMAT
    else:
        if sr > 48000 and cutoff < 23000:
            bad = True
        if cutoff < 20800 and (slope or 0.0) > 18.0:
            bad = True
        if declared is not None and declared >= 24 and eff_bits is not None and eff_bits <= 16:
            bad = True

        if not bad:
            verdict = Verdict.GENUINE if claims_hires else Verdict.STANDARD
        else:
            is_fake = claims_hires and (
                (sr > 48000 and cutoff < 23000)
                or ((declared or 0) >= 24 and (eff_bits or 24) <= 16)
            )
            verdict = Verdict.FAKE_HIRES if is_fake else Verdict.LOSSY_TRANSCODE

    tags = read_tags(path)
    tag_suspect = any(looks_garbled(v) for _, v in tags)
    spec_rgb = make_spectrogram_rgb(all_cols if all_cols else columns)

    report = AudioReport(
        file_name=os.path.basename(path),
        path=path,
        container=ext,
        codec=codec,
        sample_rate=sr,
        channels=ch,
        declared_bits=declared,
        effective_bits=eff_bits,
        duration=duration,
        file_size=size,
        bitrate_kbps=bitrate,
        peak_db=peak_db,
        cutoff_hz=cutoff,
        cutoff_slope_db=slope,
        verdict=verdict,
        findings=[],
        bands_db=bands_db,
        spectrogram_rgb=spec_rgb,
        tags=tags,
        tag_suspect=tag_suspect,
        lossy=lossy,
        full_band=full_band,
    )
    report.findings = format_findings(report, "zh")
    return report


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: python analyzer.py <audio_file> [...]")
        sys.exit(1)
    for fp in sys.argv[1:]:
        try:
            r = analyze(fp)
            print(
                f"{r.file_name} | {r.codec} | {r.sample_rate:g} Hz | "
                f"declared={r.declared_bits} | eff={r.effective_bits} | "
                f"cutoff={r.cutoff_hz:.1f} Hz | {r.verdict.title} | "
                f"tags={r.tags} suspect={r.tag_suspect}"
            )
        except Exception as exc:
            print(f"{fp} | ERR: {exc}")
