"""Audio Inspector - Windows GUI (PySide6).

Drag and drop audio files or folders to inspect technical specifications,
embedded tags (with garbled-text warning), spectrogram, and fake Hi-Res checks.
"""

from __future__ import annotations

import ctypes
import os
import sys
import uuid
from typing import Dict, List

from PySide6.QtCore import QLocale, QObject, QRunnable, QSettings, QSize, Qt, QThreadPool, Signal
from PySide6.QtGui import (
    QColor,
    QDragEnterEvent,
    QDropEvent,
    QFont,
    QIcon,
    QImage,
    QPainter,
    QPainterPath,
    QPen,
)
from PySide6.QtWidgets import (
    QApplication,
    QFileDialog,
    QFrame,
    QGridLayout,
    QHBoxLayout,
    QLabel,
    QMainWindow,
    QPushButton,
    QScrollArea,
    QSizePolicy,
    QVBoxLayout,
    QWidget,
)

from analyzer import (
    SUPPORTED_EXTS,
    AnalyzeError,
    AudioReport,
    analyze,
    format_findings,
    format_tag_label,
    localize_error,
    looks_garbled,
)


STRINGS: Dict[str, Dict[str, str]] = {
    "zh": {
        "tb_hint": "拖入更多音樂檔或資料夾",
        "open_files": "開啟檔案…",
        "open_folder": "開啟資料夾…",
        "clear": "清除",
        "theme_to_light": "☀ 淺色",
        "theme_to_dark": "☾ 深色",
        "theme_to_light_tip": "切換為淺色模式",
        "theme_to_dark_tip": "切換為深色模式",
        "lang_btn": "EN",
        "lang_btn_tip": "Switch to English",
        "drop_title": "把音樂檔拖到這裡",
        "drop_sub": "FLAC · WAV · AIFF · ALAC · MP3 · AAC · OGG　（可拖入多個檔案或資料夾）",
        "drop_btn": "或選擇檔案…",
        "dlg_open_files": "選擇音樂檔",
        "dlg_audio_filter": "音訊檔案 ({exts});;所有檔案 (*.*)",
        "dlg_open_folder": "選擇音樂資料夾",
        "analyzing": "分析中…  {name}",
        "spec_format": "格式",
        "spec_sample_rate": "取樣率",
        "spec_bit_depth": "位元深度",
        "spec_channels": "聲道",
        "spec_duration": "時長",
        "spec_file_size": "檔案大小",
        "spec_bitrate": "平均位元率",
        "spec_eff_bits": "實際位元深度",
        "spec_peak": "峰值",
        "spec_cutoff": "頻譜上限",
        "ch_mono": "單聲道",
        "ch_stereo": "立體聲",
        "ch_multi": "{n} 聲道",
        "tags_title": "標籤",
        "tags_garbled": "⚠ 疑似亂碼",
        "tags_empty": "沒有讀到標籤",
        "spec_caption": "頻譜圖（縱軸頻率 0–{nyq:g} kHz，橫軸時間）",
    },
    "en": {
        "tb_hint": "Drop more audio files or folders",
        "open_files": "Open Files…",
        "open_folder": "Open Folder…",
        "clear": "Clear",
        "theme_to_light": "☀ Light",
        "theme_to_dark": "☾ Dark",
        "theme_to_light_tip": "Switch to Light Mode",
        "theme_to_dark_tip": "Switch to Dark Mode",
        "lang_btn": "中文",
        "lang_btn_tip": "切換為繁體中文",
        "drop_title": "Drop audio files here",
        "drop_sub": "FLAC · WAV · AIFF · ALAC · MP3 · AAC · OGG  (Files or folders supported)",
        "drop_btn": "Or Choose Files…",
        "dlg_open_files": "Select Audio Files",
        "dlg_audio_filter": "Audio Files ({exts});;All Files (*.*)",
        "dlg_open_folder": "Select Music Folder",
        "analyzing": "Analyzing…  {name}",
        "spec_format": "Format",
        "spec_sample_rate": "Sample Rate",
        "spec_bit_depth": "Bit Depth",
        "spec_channels": "Channels",
        "spec_duration": "Duration",
        "spec_file_size": "File Size",
        "spec_bitrate": "Avg Bitrate",
        "spec_eff_bits": "Effective Depth",
        "spec_peak": "Peak",
        "spec_cutoff": "Freq Ceiling",
        "ch_mono": "Mono",
        "ch_stereo": "Stereo",
        "ch_multi": "{n} ch",
        "tags_title": "Tags",
        "tags_garbled": "⚠ Possible Mojibake",
        "tags_empty": "No tags found",
        "spec_caption": "Spectrogram (Y: 0–{nyq:g} kHz, X: Time)",
    },
}


def tr(lang: str, key: str, **kwargs) -> str:
    text = STRINGS.get(lang, STRINGS["zh"]).get(key, key)
    return text.format(**kwargs) if kwargs else text


def resource_path(name: str) -> str:
    base = getattr(sys, "_MEIPASS", os.path.dirname(os.path.abspath(__file__)))
    return os.path.join(base, name)


def fmt_time(seconds: float) -> str:
    s = max(0, int(seconds))
    return f"{s // 60}:{s % 60:02d}"


def fmt_size(num_bytes: int) -> str:
    value = float(num_bytes)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if value < 1024.0 or unit == "TB":
            return f"{value:.0f} {unit}" if unit == "B" else f"{value:.1f} {unit}"
        value /= 1024.0
    return f"{num_bytes} B"


# --- Theme palettes & helpers ---

THEMES: Dict[str, Dict[str, str]] = {
    "light": {
        "window_bg": "#f3f3f3",
        "card_bg": "#ffffff",
        "card_border": "rgba(0, 0, 0, 28)",
        "text": "#1a1a1a",
        "muted": "#666666",
        "divider": "rgba(0, 0, 0, 25)",
        "btn_bg": "#ffffff",
        "btn_hover": "#e9e9e9",
        "btn_pressed": "#dcdcdc",
        "btn_border": "rgba(0, 0, 0, 40)",
        "btn_text": "#1a1a1a",
        "tag_bg": "rgba(0, 0, 0, 12)",
        "tag_suspect_bg": "rgba(220, 53, 69, 24)",
        "accent": "#6b5ce7",
        "drop_border": "rgba(0, 0, 0, 75)",
        "drop_active_bg": "rgba(107, 92, 231, 22)",
        "toolbar_drag_bg": "rgba(107, 92, 231, 32)",
        "error": "#dc3545",
        "warning": "#c86a10",
        "verdict_green": "#1c8c4a",
        "verdict_green_bg": "rgba(28, 140, 74, 28)",
        "verdict_red": "#dc3545",
        "verdict_red_bg": "rgba(220, 53, 69, 28)",
        "verdict_orange": "#c86a10",
        "verdict_orange_bg": "rgba(224, 123, 26, 28)",
    },
    "dark": {
        "window_bg": "#1e1e1e",
        "card_bg": "#28282b",
        "card_border": "rgba(255, 255, 255, 28)",
        "text": "#f0f0f0",
        "muted": "#a0a0a8",
        "divider": "rgba(255, 255, 255, 25)",
        "btn_bg": "#333338",
        "btn_hover": "#3f3f46",
        "btn_pressed": "#2a2a2e",
        "btn_border": "rgba(255, 255, 255, 38)",
        "btn_text": "#f0f0f0",
        "tag_bg": "rgba(255, 255, 255, 14)",
        "tag_suspect_bg": "rgba(255, 92, 108, 34)",
        "accent": "#8b7cf6",
        "drop_border": "rgba(255, 255, 255, 70)",
        "drop_active_bg": "rgba(139, 124, 246, 30)",
        "toolbar_drag_bg": "rgba(139, 124, 246, 40)",
        "error": "#ff6b78",
        "warning": "#f09a42",
        "verdict_green": "#3dd67d",
        "verdict_green_bg": "rgba(61, 214, 125, 34)",
        "verdict_red": "#ff6b78",
        "verdict_red_bg": "rgba(255, 107, 120, 36)",
        "verdict_orange": "#f09a42",
        "verdict_orange_bg": "rgba(240, 154, 66, 36)",
    },
}


def build_stylesheet(theme: str) -> str:
    t = THEMES.get(theme, THEMES["light"])
    return f"""
        QMainWindow, QWidget#CentralRoot, QWidget#DropWrap, QScrollArea, QWidget#ListContainer {{
            background-color: {t["window_bg"]};
            color: {t["text"]};
        }}
        QWidget#Toolbar {{
            background-color: {t["window_bg"]};
        }}
        QWidget#Toolbar[dragging="true"] {{
            background-color: {t["toolbar_drag_bg"]};
        }}
        QFrame#Divider {{
            background-color: {t["divider"]};
            border: none;
        }}
        QFrame#ReportCard {{
            border: 1px solid {t["card_border"]};
            border-radius: 12px;
            background-color: {t["card_bg"]};
        }}
        QFrame#TagBox {{
            background-color: {t["tag_bg"]};
            border-radius: 8px;
        }}
        QFrame#TagBox[suspect="true"] {{
            background-color: {t["tag_suspect_bg"]};
        }}
        QFrame#DropZone {{
            border: 2px dashed {t["drop_border"]};
            border-radius: 16px;
            background-color: transparent;
        }}
        QFrame#DropZone[active="true"] {{
            border: 2px dashed {t["accent"]};
            background-color: {t["drop_active_bg"]};
        }}
        QLabel {{
            color: {t["text"]};
            background: transparent;
        }}
        QLabel[role="muted"] {{
            color: {t["muted"]};
        }}
        QLabel[role="error"] {{
            color: {t["error"]};
        }}
        QLabel[role="warning"] {{
            color: {t["warning"]};
        }}
        QLabel[role="accent"] {{
            color: {t["accent"]};
        }}
        QLabel[verdict="genuine"], QLabel[verdict="standard"] {{
            color: {t["verdict_green"]};
            background-color: {t["verdict_green_bg"]};
            font-weight: bold;
            font-size: 12px;
            border-radius: 11px;
            padding: 4px 12px;
        }}
        QLabel[verdict="fake_hires"], QLabel[verdict="lossy_transcode"] {{
            color: {t["verdict_red"]};
            background-color: {t["verdict_red_bg"]};
            font-weight: bold;
            font-size: 12px;
            border-radius: 11px;
            padding: 4px 12px;
        }}
        QLabel[verdict="lossy_format"] {{
            color: {t["verdict_orange"]};
            background-color: {t["verdict_orange_bg"]};
            font-weight: bold;
            font-size: 12px;
            border-radius: 11px;
            padding: 4px 12px;
        }}
        QPushButton {{
            background-color: {t["btn_bg"]};
            color: {t["btn_text"]};
            padding: 5px 14px;
            border-radius: 6px;
            border: 1px solid {t["btn_border"]};
        }}
        QPushButton:hover {{
            background-color: {t["btn_hover"]};
        }}
        QPushButton:pressed {{
            background-color: {t["btn_pressed"]};
        }}
    """


def _repolish(widget: QWidget) -> None:
    widget.style().unpolish(widget)
    widget.style().polish(widget)
    widget.update()


def apply_windows_titlebar_theme(hwnd: int, dark: bool) -> None:
    if sys.platform != "win32":
        return
    try:
        value = ctypes.c_int(1 if dark else 0)
        dwmapi = ctypes.windll.dwmapi
        res = dwmapi.DwmSetWindowAttribute(
            hwnd, 20, ctypes.byref(value), ctypes.sizeof(value)
        )
        if res != 0:
            dwmapi.DwmSetWindowAttribute(
                hwnd, 19, ctypes.byref(value), ctypes.sizeof(value)
            )
    except Exception:
        pass


# --- Background worker ---

class WorkerSignals(QObject):
    finished = Signal(int, str, object, str, str)  # generation, item_id, report_or_None, error_code, error_detail


class AnalyzeTask(QRunnable):
    def __init__(self, generation: int, item_id: str, path: str, signals: WorkerSignals):
        super().__init__()
        self.generation = generation
        self.item_id = item_id
        self.path = path
        self.signals = signals

    def run(self):
        try:
            report = analyze(self.path)
            self.signals.finished.emit(self.generation, self.item_id, report, "", "")
        except AnalyzeError as exc:
            self.signals.finished.emit(self.generation, self.item_id, None, exc.code, exc.detail or str(exc))
        except Exception as exc:
            self.signals.finished.emit(self.generation, self.item_id, None, "", str(exc))


class ScanSignals(QObject):
    found = Signal(int, list)  # generation, list of file paths


class ScanTask(QRunnable):
    def __init__(self, generation: int, paths: List[str], signals: ScanSignals):
        super().__init__()
        self.generation = generation
        self.paths = paths
        self.signals = signals

    def run(self):
        files: List[str] = []
        for p in self.paths:
            if os.path.isdir(p):
                for root, dirs, names in os.walk(p):
                    dirs[:] = sorted(d for d in dirs if not d.startswith("."))
                    for n in sorted(names):
                        if n.startswith("."):
                            continue
                        fp = os.path.join(root, n)
                        if os.path.splitext(n)[1].lower() in SUPPORTED_EXTS:
                            files.append(fp)
            elif os.path.isfile(p):
                if os.path.splitext(p)[1].lower() in SUPPORTED_EXTS:
                    files.append(p)
        files.sort()
        self.signals.found.emit(self.generation, files)


# --- Custom widgets ---

class SpectrogramWidget(QWidget):
    def __init__(self, report: AudioReport, lang: str = "zh", parent=None):
        super().__init__(parent)
        self.lang = lang
        self.nyq_khz = report.sample_rate / 2.0 / 1000.0
        self.setMinimumHeight(200)
        self.setMaximumHeight(200)
        self.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Fixed)

        self._qimg = None
        if report.spectrogram_rgb is not None:
            rgb = report.spectrogram_rgb
            h, w, _ = rgb.shape
            # Copy buffer so QImage owns its lifetime cleanly
            self._buf = rgb.tobytes()
            self._qimg = QImage(self._buf, w, h, w * 3, QImage.Format_RGB888).copy()

    def set_language(self, lang: str):
        self.lang = lang
        self.update()

    def paintEvent(self, event):
        p = QPainter(self)
        p.setRenderHint(QPainter.SmoothPixmapTransform, True)
        p.setRenderHint(QPainter.Antialiasing, True)
        rect = self.rect()

        # Clip rounded rectangle
        clip = QPainterPath()
        clip.addRoundedRect(rect.adjusted(0, 0, -1, -1), 6, 6)
        p.setClipPath(clip)

        if self._qimg is not None:
            p.drawImage(rect, self._qimg)
        else:
            p.fillRect(rect, QColor("#120c1f"))

        w, h = rect.width(), rect.height()
        nyq = self.nyq_khz
        if nyq > 0:
            step = 10.0 if nyq > 40 else (5.0 if nyq > 20 else 4.0)
            grid_pen = QPen(QColor(255, 255, 255, 48), 0.7)
            text_pen = QPen(QColor(255, 255, 255, 200))
            font = QFont()
            font.setPointSize(8)
            p.setFont(font)

            f = step
            while f < nyq:
                y = h * (1.0 - f / nyq)
                p.setPen(grid_pen)
                p.drawLine(0, int(y), w, int(y))
                p.setPen(text_pen)
                p.drawText(6, int(y) - 3, f"{int(f)}k")
                f += step

            if nyq > 22.5:
                y = h * (1.0 - 22.05 / nyq)
                cd_pen = QPen(QColor(0, 230, 255, 230), 1.2, Qt.DashLine)
                cd_pen.setDashPattern([5, 4])
                p.setPen(cd_pen)
                p.drawLine(0, int(y), w, int(y))
                bfont = QFont()
                bfont.setPointSize(8)
                bfont.setBold(True)
                p.setFont(bfont)
                p.drawText(w - 72, int(y) - 4, "CD 22.05k")

        p.setPen(QColor(255, 255, 255, 180))
        lfont = QFont()
        lfont.setPointSize(8)
        p.setFont(lfont)
        p.drawText(6, h - 6, tr(self.lang, "spec_caption", nyq=nyq))
        p.end()


class ReportCard(QFrame):
    def __init__(self, path: str, lang: str = "zh", parent=None):
        super().__init__(parent)
        self.path = path
        self.lang = lang
        self._state = "loading"
        self._report = None
        self._error_code = ""
        self._error_detail = ""
        self.setObjectName("ReportCard")
        self.setFrameShape(QFrame.StyledPanel)
        self._layout = QVBoxLayout(self)
        self._layout.setContentsMargins(14, 12, 14, 12)
        self._layout.setSpacing(10)

        self.show_loading()

    def _clear(self):
        while self._layout.count():
            item = self._layout.takeAt(0)
            w = item.widget()
            if w is not None:
                w.deleteLater()
            elif item.layout() is not None:
                self._delete_layout(item.layout())

    def _delete_layout(self, layout):
        while layout.count():
            it = layout.takeAt(0)
            if it.widget() is not None:
                it.widget().deleteLater()
            elif it.layout() is not None:
                self._delete_layout(it.layout())

    def set_language(self, lang: str):
        self.lang = lang
        if self._state == "report" and self._report is not None:
            self.show_report(self._report)
        elif self._state == "error":
            self.show_error(self._error_detail, self._error_code)
        else:
            self.show_loading()

    def show_loading(self):
        self._state = "loading"
        self._clear()
        self._status = QLabel(tr(self.lang, "analyzing", name=os.path.basename(self.path)))
        self._status.setProperty("role", "muted")
        self._status.setStyleSheet("font-size: 13px;")
        self._layout.addWidget(self._status)

    def show_error(self, msg: str, error_code: str = ""):
        self._state = "error"
        self._error_code = error_code
        self._error_detail = msg
        self._clear()
        title = QLabel(f"✕  {os.path.basename(self.path)}")
        title.setProperty("role", "error")
        title.setStyleSheet("font-weight: bold; font-size: 14px;")
        detail = QLabel(localize_error(error_code, msg, self.lang))
        detail.setWordWrap(True)
        detail.setProperty("role", "muted")
        detail.setStyleSheet("font-size: 12px;")
        self._layout.addWidget(title)
        self._layout.addWidget(detail)

    def show_report(self, r: AudioReport):
        self._state = "report"
        self._report = r
        self._clear()

        # Header
        hdr = QHBoxLayout()
        title_box = QVBoxLayout()
        title_box.setSpacing(2)
        name_lbl = QLabel(r.file_name)
        name_lbl.setStyleSheet("font-size: 15px; font-weight: bold;")
        name_lbl.setTextInteractionFlags(Qt.TextSelectableByMouse)
        path_lbl = QLabel(r.path)
        path_lbl.setProperty("role", "muted")
        path_lbl.setStyleSheet("font-size: 11px;")
        path_lbl.setTextInteractionFlags(Qt.TextSelectableByMouse)
        title_box.addWidget(name_lbl)
        title_box.addWidget(path_lbl)
        hdr.addLayout(title_box, 1)

        badge = QLabel(r.verdict.localized_title(self.lang))
        badge.setProperty("verdict", r.verdict.value)
        badge.setAlignment(Qt.AlignCenter)
        hdr.addWidget(badge, 0, Qt.AlignTop)
        self._layout.addLayout(hdr)

        # Specs grid
        ch_text = (
            tr(self.lang, "ch_mono")
            if r.channels == 1
            else (
                tr(self.lang, "ch_stereo")
                if r.channels == 2
                else tr(self.lang, "ch_multi", n=r.channels)
            )
        )
        specs = [
            (tr(self.lang, "spec_format"), f"{r.container} / {r.codec}"),
            (tr(self.lang, "spec_sample_rate"), f"{r.sample_rate / 1000.0:g} kHz"),
            (tr(self.lang, "spec_bit_depth"), f"{r.declared_bits} bit" if r.declared_bits else "—"),
            (tr(self.lang, "spec_channels"), ch_text),
            (tr(self.lang, "spec_duration"), fmt_time(r.duration)),
            (tr(self.lang, "spec_file_size"), fmt_size(r.file_size)),
            (tr(self.lang, "spec_bitrate"), f"{r.bitrate_kbps:.0f} kbps"),
        ]
        if r.effective_bits is not None and r.codec not in ("MP3", "AAC"):
            specs.append((tr(self.lang, "spec_eff_bits"), f"{r.effective_bits} bit"))
        if r.peak_db is not None:
            specs.append((tr(self.lang, "spec_peak"), f"{r.peak_db:.1f} dBFS"))
        if r.cutoff_hz is not None:
            specs.append((tr(self.lang, "spec_cutoff"), f"{r.cutoff_hz / 1000.0:.1f} kHz"))

        grid = QGridLayout()
        grid.setHorizontalSpacing(18)
        grid.setVerticalSpacing(8)
        cols = 5
        for idx, (k, v) in enumerate(specs):
            cell = QVBoxLayout()
            cell.setSpacing(1)
            kl = QLabel(k)
            kl.setProperty("role", "muted")
            kl.setStyleSheet("font-size: 11px;")
            vl = QLabel(v)
            vl.setStyleSheet("font-size: 13px; font-weight: 600;")
            cell.addWidget(kl)
            cell.addWidget(vl)
            grid.addLayout(cell, idx // cols, idx % cols)
        self._layout.addLayout(grid)

        # Tags box
        tag_frame = QFrame()
        tag_frame.setObjectName("TagBox")
        tag_frame.setProperty("suspect", bool(r.tag_suspect))
        tl = QVBoxLayout(tag_frame)
        tl.setContentsMargins(10, 8, 10, 8)
        tl.setSpacing(4)

        thdr = QHBoxLayout()
        tlabel = QLabel(tr(self.lang, "tags_title"))
        tlabel.setProperty("role", "muted")
        tlabel.setStyleSheet("font-size: 11px; font-weight: bold;")
        thdr.addWidget(tlabel)
        if r.tag_suspect:
            warn = QLabel(tr(self.lang, "tags_garbled"))
            warn.setProperty("role", "error")
            warn.setStyleSheet("font-size: 11px; font-weight: bold;")
            thdr.addWidget(warn)
        thdr.addStretch(1)
        tl.addLayout(thdr)

        if not r.tags:
            empty = QLabel(tr(self.lang, "tags_empty"))
            empty.setProperty("role", "warning")
            empty.setStyleSheet("font-size: 12px;")
            tl.addWidget(empty)
        else:
            for tk, tv in r.tags:
                bad = looks_garbled(tv)
                row = QHBoxLayout()
                kl = QLabel(format_tag_label(tk, self.lang))
                kl.setFixedWidth(92)
                kl.setProperty("role", "muted")
                kl.setStyleSheet("font-size: 12px;")
                vl = QLabel(tv + ("  ⚠" if bad else ""))
                vl.setWordWrap(True)
                vl.setTextInteractionFlags(Qt.TextSelectableByMouse)
                if bad:
                    vl.setProperty("role", "error")
                vl.setStyleSheet("font-size: 12px;")
                row.addWidget(kl, 0, Qt.AlignTop)
                row.addWidget(vl, 1)
                tl.addLayout(row)
        self._layout.addWidget(tag_frame)

        # Spectrogram
        self._layout.addWidget(SpectrogramWidget(r, lang=self.lang))

        # Findings
        fl = QVBoxLayout()
        fl.setSpacing(3)
        for ftxt in format_findings(r, self.lang):
            lbl = QLabel(f"• {ftxt}")
            lbl.setWordWrap(True)
            is_note = ftxt.startswith("※") or ftxt.startswith("Note:")
            if is_note:
                lbl.setProperty("role", "muted")
            lbl.setStyleSheet("font-size: 12px;")
            fl.addWidget(lbl)
        self._layout.addLayout(fl)


class DropZone(QFrame):
    clicked = Signal()

    def __init__(self, lang: str = "zh", parent=None):
        super().__init__(parent)
        self.setObjectName("DropZone")
        self._active = False
        self.lang = lang
        layout = QVBoxLayout(self)
        layout.setAlignment(Qt.AlignCenter)
        layout.setSpacing(12)

        icon_lbl = QLabel("♪")
        icon_lbl.setAlignment(Qt.AlignCenter)
        icon_lbl.setProperty("role", "accent")
        icon_lbl.setStyleSheet("font-size: 48px;")

        self.title_lbl = QLabel()
        self.title_lbl.setAlignment(Qt.AlignCenter)
        self.title_lbl.setStyleSheet("font-size: 20px; font-weight: bold;")

        self.sub_lbl = QLabel()
        self.sub_lbl.setAlignment(Qt.AlignCenter)
        self.sub_lbl.setProperty("role", "muted")
        self.sub_lbl.setStyleSheet("font-size: 12px;")

        self.btn = QPushButton()
        self.btn.setMinimumWidth(140)
        self.btn.clicked.connect(self.clicked.emit)

        layout.addWidget(icon_lbl)
        layout.addWidget(self.title_lbl)
        layout.addWidget(self.sub_lbl)
        layout.addWidget(self.btn, 0, Qt.AlignCenter)
        self.set_language(lang)
        self.set_active(False)

    def set_language(self, lang: str):
        self.lang = lang
        self.title_lbl.setText(tr(lang, "drop_title"))
        self.sub_lbl.setText(tr(lang, "drop_sub"))
        self.btn.setText(tr(lang, "drop_btn"))

    def set_active(self, active: bool):
        self._active = active
        self.setProperty("active", bool(active))
        _repolish(self)


# --- Main window ---

class MainWindow(QMainWindow):
    def __init__(self):
        super().__init__()
        self.setWindowTitle("Audio Inspector")
        self.resize(840, 680)
        self.setMinimumSize(680, 520)
        self.setAcceptDrops(True)

        icon_path = resource_path("app_icon.ico")
        if not os.path.exists(icon_path):
            icon_path = resource_path("app_icon.png")
        if os.path.exists(icon_path):
            self.setWindowIcon(QIcon(icon_path))

        self.pool = QThreadPool()
        self.pool.setMaxThreadCount(2)
        self.generation = 0
        self.cards: Dict[str, ReportCard] = {}

        self.worker_signals = WorkerSignals()
        self.worker_signals.finished.connect(self._on_analyzed)
        self.scan_signals = ScanSignals()
        self.scan_signals.found.connect(self._on_scanned)

        self.settings = QSettings("AudioInspector", "AudioInspector")
        saved_theme = str(self.settings.value("theme", "") or "")
        if saved_theme in THEMES:
            initial_theme = saved_theme
        else:
            app = QApplication.instance()
            is_dark = (
                app is not None
                and hasattr(app.styleHints(), "colorScheme")
                and app.styleHints().colorScheme() == Qt.ColorScheme.Dark
            )
            initial_theme = "dark" if is_dark else "light"
        self.theme = initial_theme
        saved_lang = str(self.settings.value("language", "") or "")
        if saved_lang in STRINGS:
            initial_lang = saved_lang
        else:
            initial_lang = "zh" if QLocale.system().name().lower().startswith("zh") else "en"
        self.lang = initial_lang
        self._titlebar_synced = False

        self._build_ui()
        self.apply_theme(self.theme, save=False)
        self.apply_language(self.lang, save=False)

    def _build_ui(self):
        root = QWidget()
        root.setObjectName("CentralRoot")
        self.setCentralWidget(root)
        self.root_layout = QVBoxLayout(root)
        self.root_layout.setContentsMargins(0, 0, 0, 0)
        self.root_layout.setSpacing(0)

        # Toolbar (always visible so language & theme toggles are always accessible)
        self.toolbar = QWidget()
        self.toolbar.setObjectName("Toolbar")
        self.toolbar.setProperty("dragging", False)
        tb = QHBoxLayout(self.toolbar)
        tb.setContentsMargins(12, 8, 12, 8)
        self.tb_hint = QLabel()
        self.tb_hint.setProperty("role", "muted")
        self.tb_hint.setStyleSheet("font-size: 12px;")
        self.open_btn = QPushButton()
        self.open_btn.clicked.connect(self.open_files)
        self.folder_btn = QPushButton()
        self.folder_btn.clicked.connect(self.open_folder)
        self.clear_btn = QPushButton()
        self.clear_btn.clicked.connect(self.clear_all)
        self.lang_btn = QPushButton()
        self.lang_btn.setCursor(Qt.PointingHandCursor)
        self.lang_btn.clicked.connect(self.toggle_language)
        self.theme_btn = QPushButton()
        self.theme_btn.setCursor(Qt.PointingHandCursor)
        self.theme_btn.clicked.connect(self.toggle_theme)
        tb.addWidget(self.tb_hint)
        tb.addStretch(1)
        tb.addWidget(self.open_btn)
        tb.addWidget(self.folder_btn)
        tb.addWidget(self.clear_btn)
        tb.addWidget(self.lang_btn)
        tb.addWidget(self.theme_btn)
        self.root_layout.addWidget(self.toolbar)

        self.divider = QFrame()
        self.divider.setObjectName("Divider")
        self.divider.setFixedHeight(1)
        self.root_layout.addWidget(self.divider)

        # Drop zone (shown when empty)
        self.drop_wrap = QWidget()
        self.drop_wrap.setObjectName("DropWrap")
        dw = QVBoxLayout(self.drop_wrap)
        dw.setContentsMargins(24, 8, 24, 24)
        self.drop_zone = DropZone(lang=self.lang)
        self.drop_zone.clicked.connect(self.open_files)
        dw.addWidget(self.drop_zone)
        self.root_layout.addWidget(self.drop_wrap, 1)

        # Scroll area (shown when list has items)
        self.scroll = QScrollArea()
        self.scroll.setWidgetResizable(True)
        self.scroll.setFrameShape(QFrame.NoFrame)
        self.list_container = QWidget()
        self.list_container.setObjectName("ListContainer")
        self.list_layout = QVBoxLayout(self.list_container)
        self.list_layout.setContentsMargins(16, 16, 16, 16)
        self.list_layout.setSpacing(14)
        self.list_layout.addStretch(1)
        self.scroll.setWidget(self.list_container)
        self.root_layout.addWidget(self.scroll, 1)

        self._switch_to_empty()

    def _switch_to_list(self):
        self.drop_wrap.setVisible(False)
        self.tb_hint.setVisible(True)
        self.open_btn.setVisible(True)
        self.folder_btn.setVisible(True)
        self.clear_btn.setVisible(True)
        self.divider.setVisible(True)
        self.scroll.setVisible(True)

    def _switch_to_empty(self):
        self.drop_wrap.setVisible(True)
        self.tb_hint.setVisible(False)
        self.open_btn.setVisible(False)
        self.folder_btn.setVisible(False)
        self.clear_btn.setVisible(False)
        self.divider.setVisible(False)
        self.scroll.setVisible(False)

    def _update_theme_btn(self):
        is_dark = self.theme == "dark"
        self.theme_btn.setText(tr(self.lang, "theme_to_light" if is_dark else "theme_to_dark"))
        self.theme_btn.setToolTip(tr(self.lang, "theme_to_light_tip" if is_dark else "theme_to_dark_tip"))

    def apply_theme(self, theme: str, save: bool = True):
        self.theme = "dark" if theme == "dark" else "light"
        is_dark = self.theme == "dark"
        app = QApplication.instance()
        if app is not None and hasattr(app.styleHints(), "setColorScheme"):
            app.styleHints().setColorScheme(
                Qt.ColorScheme.Dark if is_dark else Qt.ColorScheme.Light
            )
        self.setStyleSheet(build_stylesheet(self.theme))
        self._update_theme_btn()
        apply_windows_titlebar_theme(int(self.winId()), is_dark)
        if save:
            self.settings.setValue("theme", self.theme)

    def toggle_theme(self):
        self.apply_theme("light" if self.theme == "dark" else "dark", save=True)

    def apply_language(self, lang: str, save: bool = True):
        self.lang = "en" if lang == "en" else "zh"
        self.tb_hint.setText(tr(self.lang, "tb_hint"))
        self.open_btn.setText(tr(self.lang, "open_files"))
        self.folder_btn.setText(tr(self.lang, "open_folder"))
        self.clear_btn.setText(tr(self.lang, "clear"))
        self.lang_btn.setText(tr(self.lang, "lang_btn"))
        self.lang_btn.setToolTip(tr(self.lang, "lang_btn_tip"))
        self._update_theme_btn()
        self.drop_zone.set_language(self.lang)
        for card in self.cards.values():
            card.set_language(self.lang)
        if save:
            self.settings.setValue("language", self.lang)

    def toggle_language(self):
        self.apply_language("en" if self.lang == "zh" else "zh", save=True)

    def showEvent(self, event):
        super().showEvent(event)
        if not self._titlebar_synced:
            self._titlebar_synced = True
            apply_windows_titlebar_theme(int(self.winId()), self.theme == "dark")

    # --- Actions ---

    def open_files(self):
        exts = " ".join(f"*{e}" for e in sorted(SUPPORTED_EXTS))
        paths, _ = QFileDialog.getOpenFileNames(
            self,
            tr(self.lang, "dlg_open_files"),
            "",
            tr(self.lang, "dlg_audio_filter", exts=exts),
        )
        if paths:
            self.add_paths(paths)

    def open_folder(self):
        folder = QFileDialog.getExistingDirectory(self, tr(self.lang, "dlg_open_folder"))
        if folder:
            self.add_paths([folder])

    def clear_all(self):
        self.generation += 1
        self.pool.clear()
        for card in self.cards.values():
            self.list_layout.removeWidget(card)
            card.deleteLater()
        self.cards.clear()
        self._switch_to_empty()

    def add_paths(self, paths: List[str]):
        task = ScanTask(self.generation, paths, self.scan_signals)
        self.pool.start(task)

    def _on_scanned(self, gen: int, files: List[str]):
        if gen != self.generation or not files:
            return
        self._switch_to_list()
        for fp in files:
            item_id = uuid.uuid4().hex
            card = ReportCard(fp, lang=self.lang)
            self.cards[item_id] = card
            # insert before trailing stretch
            self.list_layout.insertWidget(self.list_layout.count() - 1, card)
            task = AnalyzeTask(gen, item_id, fp, self.worker_signals)
            self.pool.start(task)

    def _on_analyzed(self, gen: int, item_id: str, report, error_code: str, error_detail: str):
        if gen != self.generation:
            return
        card = self.cards.get(item_id)
        if card is None:
            return
        if report is not None:
            card.show_report(report)
        else:
            card.show_error(error_detail, error_code=error_code)

    # --- Drag & Drop ---

    def dragEnterEvent(self, event: QDragEnterEvent):
        if event.mimeData().hasUrls():
            event.acceptProposedAction()
            self.drop_zone.set_active(True)
            self.toolbar.setProperty("dragging", True)
            _repolish(self.toolbar)
        else:
            event.ignore()

    def dragLeaveEvent(self, event):
        self.drop_zone.set_active(False)
        self.toolbar.setProperty("dragging", False)
        _repolish(self.toolbar)

    def dropEvent(self, event: QDropEvent):
        self.drop_zone.set_active(False)
        self.toolbar.setProperty("dragging", False)
        _repolish(self.toolbar)
        urls = event.mimeData().urls()
        paths = [u.toLocalFile() for u in urls if u.isLocalFile()]
        if paths:
            self.add_paths(paths)
            event.acceptProposedAction()


def main():
    app = QApplication(sys.argv)
    app.setApplicationName("Audio Inspector")
    icon_path = resource_path("app_icon.ico")
    if not os.path.exists(icon_path):
        icon_path = resource_path("app_icon.png")
    if os.path.exists(icon_path):
        app.setWindowIcon(QIcon(icon_path))

    win = MainWindow()
    win.show()
    sys.exit(app.exec())


if __name__ == "__main__":
    main()
