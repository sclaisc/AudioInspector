//! Native cross-platform GUI using `eframe` / `egui`.
//! Full feature parity with macOS v1.2.0: drag-and-drop, CJK system font loading,
//! light/dark theme, Traditional Chinese / English toggle, interactive hover/zoom
//! spectrogram, and checkbox-based lossless FLAC/MP3 mojibake repair.

use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::thread;

use eframe::egui::{
    self, Align, Color32, ColorImage, FontData, FontDefinitions, FontFamily,
    FontId, Layout, Pos2, Rect, RichText, CornerRadius, Sense, Stroke, StrokeKind, TextureHandle, TextureOptions,
    Vec2, Visuals,
};

use audio_inspector_core::analyzer::{self, render_spectrogram_rgb, AudioReport, Verdict};
use audio_inspector_core::repair::TagWriteMode;
use audio_inspector_core::tags::{read_tag_entries, write_flac_tags, write_mp3_tags};

const SUPPORTED_EXTS: &[&str] = &[
    "flac", "wav", "wave", "aif", "aiff", "aifc", "m4a", "mp3", "alac", "caf", "aac", "mp4",
    "ogg", "opus",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Lang {
    Zh,
    En,
}

enum Msg {
    Analyzed {
        gen: u64,
        id: u64,
        result: Result<AudioReport, String>,
    },
    Repaired {
        gen: u64,
        id: u64,
        mode: TagWriteMode,
        result: Result<PathBuf, String>,
    },
}

enum ItemState {
    Analyzing,
    Done(Box<ReportUi>),
    Failed(String),
}

struct ReportUi {
    report: AudioReport,
    texture: Option<TextureHandle>,
    selected_fixes: HashMap<String, String>,
    is_writing: bool,
    result_path: Option<(PathBuf, TagWriteMode)>,
    error_msg: Option<String>,
}

struct Item {
    id: u64,
    path: PathBuf,
    state: ItemState,
}

struct PendingConfirm {
    item_id: u64,
    path: PathBuf,
    mode: TagWriteMode,
    updates: HashMap<String, String>,
    summary: String,
}

pub struct InspectorApp {
    lang: Lang,
    dark_mode: bool,
    write_mode: TagWriteMode,
    items: Vec<Item>,
    next_id: u64,
    generation: u64,
    tx: Sender<Msg>,
    rx: Receiver<Msg>,
    // Simple 2-worker pool queue
    pending_jobs: Arc<Mutex<Vec<(u64, u64, PathBuf)>>>,
    workers_started: bool,
    confirm: Option<PendingConfirm>,
    zoomed_item: Option<u64>,
    zoom_maximized: bool,
    zoom_maximized_parent: bool,
    copied_notice: Option<(String, std::time::Instant)>,
}

impl InspectorApp {
    pub fn new(cc: &eframe::CreationContext<'_>) -> Self {
        install_system_cjk_font(&cc.egui_ctx);
        let (tx, rx) = mpsc::channel();
        let app = Self {
            lang: Lang::Zh,
            dark_mode: true,
            write_mode: TagWriteMode::NewFile,
            items: Vec::new(),
            next_id: 1,
            generation: 0,
            tx,
            rx,
            pending_jobs: Arc::new(Mutex::new(Vec::new())),
            workers_started: false,
            confirm: None,
            zoomed_item: None,
            zoom_maximized: false,
            zoom_maximized_parent: false,
            copied_notice: None,
        };
        app.apply_theme(&cc.egui_ctx);
        app
    }

    fn apply_theme(&self, ctx: &egui::Context) {
        ctx.set_visuals(if self.dark_mode {
            Visuals::dark()
        } else {
            Visuals::light()
        });
    }

    fn ensure_workers(&mut self, ctx: &egui::Context) {
        if self.workers_started {
            return;
        }
        self.workers_started = true;
        for _ in 0..2 {
            let jobs = Arc::clone(&self.pending_jobs);
            let tx = self.tx.clone();
            let repaint = ctx.clone();
            thread::spawn(move || loop {
                let job = {
                    let mut q = jobs.lock().unwrap();
                    if q.is_empty() {
                        None
                    } else {
                        Some(q.remove(0))
                    }
                };
                if let Some((gen, id, path)) = job {
                    let res = analyzer::analyze(&path);
                    let _ = tx.send(Msg::Analyzed {
                        gen,
                        id,
                        result: res,
                    });
                    repaint.request_repaint();
                } else {
                    thread::sleep(std::time::Duration::from_millis(40));
                }
            });
        }
    }

    fn add_paths(&mut self, paths: Vec<PathBuf>, ctx: &egui::Context) {
        self.ensure_workers(ctx);
        let mut files = Vec::new();
        for p in paths {
            collect_audio_files(&p, &mut files);
        }
        files.sort();
        let gen = self.generation;
        let mut q = self.pending_jobs.lock().unwrap();
        for path in files {
            let id = self.next_id;
            self.next_id += 1;
            self.items.push(Item {
                id,
                path: path.clone(),
                state: ItemState::Analyzing,
            });
            q.push((gen, id, path));
        }
    }

    fn clear_all(&mut self) {
        self.generation += 1;
        self.pending_jobs.lock().unwrap().clear();
        self.items.clear();
        self.zoomed_item = None;
        self.zoom_maximized = false;
        self.confirm = None;
    }

    fn poll_messages(&mut self, ctx: &egui::Context) {
        while let Ok(msg) = self.rx.try_recv() {
            match msg {
                Msg::Analyzed { gen, id, result } => {
                    if gen != self.generation {
                        continue;
                    }
                    if let Some(it) = self.items.iter_mut().find(|x| x.id == id) {
                        it.state = match result {
                            Ok(report) => {
                                let texture = build_spec_texture(ctx, &report);
                                let mut selected = HashMap::new();
                                for e in &report.tag_entries {
                                    if e.is_garbled {
                                        if let Some(best) = e.candidates.first() {
                                            selected.insert(e.raw_key.clone(), best.text.clone());
                                        }
                                    }
                                }
                                ItemState::Done(Box::new(ReportUi {
                                    report,
                                    texture,
                                    selected_fixes: selected,
                                    is_writing: false,
                                    result_path: None,
                                    error_msg: None,
                                }))
                            }
                            Err(e) => ItemState::Failed(e),
                        };
                    }
                }
                Msg::Repaired {
                    gen,
                    id,
                    mode,
                    result,
                } => {
                    if gen != self.generation {
                        continue;
                    }
                    if let Some(it) = self.items.iter_mut().find(|x| x.id == id) {
                        if let ItemState::Done(ui) = &mut it.state {
                            ui.is_writing = false;
                            match result {
                                Ok(out_path) => {
                                    ui.result_path = Some((out_path, mode));
                                    ui.error_msg = None;
                                    if mode == TagWriteMode::Overwrite {
                                        let refreshed = read_tag_entries(&it.path);
                                        ui.report.tag_suspect =
                                            refreshed.iter().any(|t| t.is_garbled);
                                        ui.report.tag_entries = refreshed;
                                        ui.selected_fixes.clear();
                                    }
                                }
                                Err(e) => {
                                    ui.error_msg = Some(e);
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    fn start_repair(&mut self, confirm: PendingConfirm, ctx: &egui::Context) {
        if let Some(it) = self.items.iter_mut().find(|x| x.id == confirm.item_id) {
            if let ItemState::Done(ui) = &mut it.state {
                ui.is_writing = true;
                ui.error_msg = None;
                ui.result_path = None;
            }
        }
        let tx = self.tx.clone();
        let repaint = ctx.clone();
        let gen = self.generation;
        thread::spawn(move || {
            let ext = confirm
                .path
                .extension()
                .and_then(|s| s.to_str())
                .unwrap_or("")
                .to_lowercase();
            let res = if ext == "flac" {
                write_flac_tags(&confirm.path, &confirm.updates, confirm.mode)
            } else {
                write_mp3_tags(&confirm.path, &confirm.updates, confirm.mode)
            };
            let _ = tx.send(Msg::Repaired {
                gen,
                id: confirm.item_id,
                mode: confirm.mode,
                result: res,
            });
            repaint.request_repaint();
        });
    }
}

impl eframe::App for InspectorApp {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        self.poll_messages(ctx);

        // Handle dropped files anywhere on the window
        let dropped: Vec<PathBuf> = ctx.input(|i| {
            i.raw
                .dropped_files
                .iter()
                .filter_map(|f| f.path.clone())
                .collect()
        });
        if !dropped.is_empty() {
            self.add_paths(dropped, ctx);
        }
        let hovering_files = ctx.input(|i| !i.raw.hovered_files.is_empty());

        let lang = self.lang;

        // Top toolbar
        egui::TopBottomPanel::top("toolbar").show(ctx, |ui| {
            ui.horizontal(|ui| {
                if !self.items.is_empty() {
                    let hint = if lang == Lang::En {
                        "Drop more audio files or folders"
                    } else {
                        "拖入更多音樂檔或資料夾"
                    };
                    ui.label(RichText::new(hint).weak());
                }
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    let theme_btn = match (lang, self.dark_mode) {
                        (Lang::En, true) => "☀ Light",
                        (Lang::En, false) => "🌙 Dark",
                        (Lang::Zh, true) => "☀ 淺色",
                        (Lang::Zh, false) => "🌙 深色",
                    };
                    if ui.button(theme_btn).clicked() {
                        self.dark_mode = !self.dark_mode;
                        self.apply_theme(ctx);
                    }
                    let lang_btn = if lang == Lang::En { "中文" } else { "EN" };
                    if ui.button(lang_btn).clicked() {
                        self.lang = if lang == Lang::Zh { Lang::En } else { Lang::Zh };
                    }
                    if !self.items.is_empty() {
                        if ui
                            .button(if lang == Lang::En { "Clear" } else { "清除" })
                            .clicked()
                        {
                            self.clear_all();
                        }
                        if ui
                            .button(if lang == Lang::En {
                                "Open Folder…"
                            } else {
                                "開啟資料夾…"
                            })
                            .clicked()
                        {
                            if let Some(dir) = rfd::FileDialog::new().pick_folder() {
                                self.add_paths(vec![dir], ctx);
                            }
                        }
                        if ui
                            .button(if lang == Lang::En { "Open…" } else { "開啟…" })
                            .clicked()
                        {
                            if let Some(files) = rfd::FileDialog::new()
                                .add_filter("Audio", SUPPORTED_EXTS)
                                .pick_files()
                            {
                                self.add_paths(files, ctx);
                            }
                        }
                    }
                });
            });
        });

        // Main content
        egui::CentralPanel::default().show(ctx, |ui| {
            if self.items.is_empty() {
                let avail = ui.available_rect_before_wrap().shrink(18.0);
                let stroke_color = if hovering_files {
                    Color32::from_rgb(100, 149, 237)
                } else {
                    Color32::from_rgba_unmultiplied(128, 128, 128, 140)
                };
                ui.painter().rect_stroke(
                    avail,
                    CornerRadius::same(14),
                    Stroke::new(2.0, stroke_color),
                    StrokeKind::Inside,
                );
                if hovering_files {
                    ui.painter().rect_filled(
                        avail,
                        CornerRadius::same(14),
                        Color32::from_rgba_unmultiplied(100, 149, 237, 25),
                    );
                }

                ui.vertical_centered(|ui| {
                    ui.add_space((avail.height() * 0.34).max(40.0));
                    ui.label(
                        RichText::new(if lang == Lang::En {
                            "Drop audio files here"
                        } else {
                            "把音樂檔拖到這裡"
                        })
                        .size(22.0)
                        .strong(),
                    );
                    ui.add_space(6.0);
                    ui.label(
                        RichText::new(if lang == Lang::En {
                            "FLAC · WAV · AIFF · ALAC · MP3 · AAC · OGG  (Files or folders)"
                        } else {
                            "FLAC · WAV · AIFF · ALAC · MP3 · AAC · OGG　（可拖入多個檔案或資料夾）"
                        })
                        .weak(),
                    );
                    ui.add_space(14.0);
                    ui.horizontal(|ui| {
                        let pad = ((ui.available_width() - 220.0) / 2.0).max(0.0);
                        ui.add_space(pad);
                        if ui
                            .button(if lang == Lang::En {
                                "Choose Files…"
                            } else {
                                "選擇檔案…"
                            })
                            .clicked()
                        {
                            if let Some(files) = rfd::FileDialog::new()
                                .add_filter("Audio", SUPPORTED_EXTS)
                                .pick_files()
                            {
                                self.add_paths(files, ctx);
                            }
                        }
                        if ui
                            .button(if lang == Lang::En {
                                "Choose Folder…"
                            } else {
                                "選擇資料夾…"
                            })
                            .clicked()
                        {
                            if let Some(dir) = rfd::FileDialog::new().pick_folder() {
                                self.add_paths(vec![dir], ctx);
                            }
                        }
                    });
                });
            } else {
                let mut pending_confirm: Option<PendingConfirm> = None;
                let mut want_zoom: Option<u64> = None;
                let mut copied: Option<String> = None;
                let write_mode = &mut self.write_mode;

                egui::ScrollArea::vertical().show(ui, |ui| {
                    ui.add_space(6.0);
                    for item in &mut self.items {
                        egui::Frame::group(ui.style())
                            .corner_radius(CornerRadius::same(10))
                            .inner_margin(egui::Margin::same(12))
                            .show(ui, |ui| {
                                ui.set_width(ui.available_width());
                                match &mut item.state {
                                    ItemState::Analyzing => {
                                        ui.horizontal(|ui| {
                                            ui.spinner();
                                            let name = item
                                                .path
                                                .file_name()
                                                .and_then(|s| s.to_str())
                                                .unwrap_or("");
                                            ui.label(if lang == Lang::En {
                                                format!("Analyzing… {name}")
                                            } else {
                                                format!("分析中… {name}")
                                            });
                                        });
                                    }
                                    ItemState::Failed(msg) => {
                                        let name = item
                                            .path
                                            .file_name()
                                            .and_then(|s| s.to_str())
                                            .unwrap_or("");
                                        ui.colored_label(
                                            Color32::from_rgb(220, 53, 69),
                                            format!("✕  {name}"),
                                        );
                                        ui.label(RichText::new(msg.as_str()).small().weak());
                                    }
                                    ItemState::Done(rui) => {
                                        render_report_card(
                                            ui,
                                            item.id,
                                            &item.path,
                                            rui,
                                            lang,
                                            write_mode,
                                            &mut pending_confirm,
                                            &mut want_zoom,
                                            &mut copied,
                                        );
                                    }
                                }
                            });
                        ui.add_space(8.0);
                    }
                });

                if let Some(c) = pending_confirm {
                    self.confirm = Some(c);
                }
                if let Some(zid) = want_zoom {
                    self.zoomed_item = Some(zid);
                    self.zoom_maximized = false;
                }
                if let Some(txt) = copied {
                    ctx.copy_text(txt.clone());
                    self.copied_notice = Some((txt, std::time::Instant::now()));
                }
            }
        });

        // Confirmation dialog modal
        let mut do_repair: Option<PendingConfirm> = None;
        let mut close_confirm = false;
        if let Some(ref c) = self.confirm {
            let title = match (lang, c.mode) {
                (Lang::En, TagWriteMode::NewFile) => "Save repaired copy?",
                (Lang::En, TagWriteMode::Overwrite) => "Overwrite original file?",
                (Lang::Zh, TagWriteMode::NewFile) => "確定要另存修復後的新檔？",
                (Lang::Zh, TagWriteMode::Overwrite) => "確定要直接覆蓋原檔？",
            };
            egui::Window::new(title)
                .collapsible(false)
                .resizable(false)
                .anchor(egui::Align2::CENTER_CENTER, Vec2::ZERO)
                .show(ctx, |ui| {
                    ui.label(&c.summary);
                    ui.add_space(10.0);
                    ui.horizontal(|ui| {
                        let ok_lbl = match (lang, c.mode) {
                            (Lang::En, TagWriteMode::NewFile) => "Save Copy",
                            (Lang::En, TagWriteMode::Overwrite) => "Overwrite",
                            (Lang::Zh, TagWriteMode::NewFile) => "另存新檔",
                            (Lang::Zh, TagWriteMode::Overwrite) => "覆蓋寫入",
                        };
                        if ui.button(ok_lbl).clicked() {
                            do_repair = Some(PendingConfirm {
                                item_id: c.item_id,
                                path: c.path.clone(),
                                mode: c.mode,
                                updates: c.updates.clone(),
                                summary: c.summary.clone(),
                            });
                            close_confirm = true;
                        }
                        if ui
                            .button(if lang == Lang::En { "Cancel" } else { "取消" })
                            .clicked()
                        {
                            close_confirm = true;
                        }
                    });
                });
        }
        if close_confirm {
            self.confirm = None;
        }
        if let Some(c) = do_repair {
            self.start_repair(c, ctx);
        }

        // Zoomed spectrogram modal window (Windows-style top-right Maximize & Close buttons)
        let mut close_zoom = false;
        if let Some(zid) = self.zoomed_item {
            if ctx.input(|i| i.key_pressed(egui::Key::Escape)) {
                close_zoom = true;
            }
            if let Some(it) = self.items.iter().find(|x| x.id == zid) {
                if let ItemState::Done(rui) = &it.state {
                    let screen = ctx.screen_rect();
                    let (win_w, win_h) = if self.zoom_maximized {
                        ((screen.width() - 16.0).max(400.0), (screen.height() - 16.0).max(300.0))
                    } else {
                        (
                            (screen.width() - 48.0).clamp(420.0, 960.0),
                            (screen.height() - 64.0).clamp(300.0, 620.0),
                        )
                    };
                    let title = rui.report.file_name.clone();
                    let spec_h = (win_h - 90.0).max(200.0);
                    egui::Window::new("zoom_spectrogram_modal")
                        .id(egui::Id::new("zoom_spectrogram_modal"))
                        .title_bar(false)
                        .collapsible(false)
                        .resizable(false)
                        .fixed_size(Vec2::new(win_w, win_h))
                        .anchor(egui::Align2::CENTER_CENTER, Vec2::ZERO)
                        .show(ctx, |ui| {
                            ui.set_width(win_w - 16.0);
                            ui.horizontal(|ui| {
                                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                                    let close_btn = ui
                                        .add(
                                            egui::Button::new(RichText::new("×").size(16.0))
                                                .min_size(Vec2::new(28.0, 24.0)),
                                        )
                                        .on_hover_text(if lang == Lang::En {
                                            "Close (Esc)"
                                        } else {
                                            "關閉 (Esc)"
                                        });
                                    if close_btn.clicked() {
                                        close_zoom = true;
                                    }

                                    let max_glyph = if self.zoom_maximized { "❐" } else { "□" };
                                    let max_tip = match (lang, self.zoom_maximized) {
                                        (Lang::En, true) => "Restore",
                                        (Lang::En, false) => "Maximize",
                                        (Lang::Zh, true) => "還原",
                                        (Lang::Zh, false) => "放大",
                                    };
                                    if ui
                                        .add(
                                            egui::Button::new(RichText::new(max_glyph).size(13.0))
                                                .min_size(Vec2::new(28.0, 24.0)),
                                        )
                                        .on_hover_text(max_tip)
                                        .clicked()
                                    {
                                        if !self.zoom_maximized {
                                            let already_max = ctx
                                                .input(|i| i.viewport().maximized.unwrap_or(false));
                                            if !already_max {
                                                self.zoom_maximized_parent = true;
                                                ctx.send_viewport_cmd(
                                                    egui::ViewportCommand::Maximized(true),
                                                );
                                            }
                                            self.zoom_maximized = true;
                                        } else {
                                            if self.zoom_maximized_parent {
                                                ctx.send_viewport_cmd(
                                                    egui::ViewportCommand::Maximized(false),
                                                );
                                                self.zoom_maximized_parent = false;
                                            }
                                            self.zoom_maximized = false;
                                        }
                                    }

                                    ui.with_layout(Layout::left_to_right(Align::Center), |ui| {
                                        ui.add(
                                            egui::Label::new(RichText::new(&title).strong())
                                                .truncate(),
                                        );
                                    });
                                });
                            });
                            ui.separator();
                            ui.add_space(4.0);
                            render_spectrogram(
                                ui,
                                &rui.report,
                                rui.texture.as_ref(),
                                spec_h,
                                false,
                                true,
                                lang,
                            );
                        });
                }
            }
        }
        if close_zoom {
            if self.zoom_maximized_parent {
                ctx.send_viewport_cmd(egui::ViewportCommand::Maximized(false));
                self.zoom_maximized_parent = false;
            }
            self.zoomed_item = None;
            self.zoom_maximized = false;
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn render_report_card(
    ui: &mut egui::Ui,
    item_id: u64,
    path: &Path,
    rui: &mut ReportUi,
    lang: Lang,
    write_mode: &mut TagWriteMode,
    pending_confirm: &mut Option<PendingConfirm>,
    want_zoom: &mut Option<u64>,
    copied: &mut Option<String>,
) {
    let r = &rui.report;
    let v_color = match r.verdict {
        Verdict::Genuine | Verdict::Standard => Color32::from_rgb(34, 160, 85),
        Verdict::FakeHiRes | Verdict::LossyTranscode => Color32::from_rgb(220, 53, 69),
        Verdict::LossyFormat | Verdict::NeedsReview => Color32::from_rgb(224, 123, 26),
    };

    // Header
    ui.horizontal(|ui| {
        ui.vertical(|ui| {
            ui.label(RichText::new(&r.file_name).strong().size(15.0));
            ui.label(RichText::new(&r.path).small().weak());
        });
        ui.with_layout(Layout::right_to_left(Align::TOP), |ui| {
            let v_title = match (r.verdict, lang) {
                (Verdict::Genuine, Lang::En) => "Likely Genuine Hi-Res",
                (Verdict::Standard, Lang::En) => "Normal Specs",
                (Verdict::NeedsReview, Lang::En) => "Needs Review",
                (Verdict::FakeHiRes, Lang::En) => "Suspected Fake Hi-Res",
                (Verdict::LossyTranscode, Lang::En) => "Suspected Lossy Transcode",
                (Verdict::LossyFormat, Lang::En) => "Lossy Format",
                (v, Lang::Zh) => v.title_zh(),
            };
            egui::Frame::NONE
                .fill(v_color.linear_multiply(0.18))
                .corner_radius(CornerRadius::same(12))
                .inner_margin(egui::Margin::symmetric(10, 4))
                .show(ui, |ui| {
                    ui.colored_label(v_color, RichText::new(v_title).strong().small());
                });
        });
    });

    ui.add_space(6.0);

    // Specs grid
    let ch_str = match (r.channels, lang) {
        (1, Lang::En) => "Mono".to_string(),
        (1, Lang::Zh) => "單聲道".to_string(),
        (2, Lang::En) => "Stereo".to_string(),
        (2, Lang::Zh) => "立體聲".to_string(),
        (n, Lang::En) => format!("{n} ch"),
        (n, Lang::Zh) => format!("{n} 聲道"),
    };
    let mut specs = vec![
        (
            if lang == Lang::En { "Format" } else { "格式" },
            format!("{} / {}", r.container, r.codec),
        ),
        (
            if lang == Lang::En { "Sample Rate" } else { "取樣率" },
            format!("{} kHz", r.sample_rate / 1000.0),
        ),
        (
            if lang == Lang::En { "Bit Depth" } else { "位元深度" },
            r.declared_bits
                .map(|b| format!("{b} bit"))
                .unwrap_or_else(|| "—".to_string()),
        ),
        (if lang == Lang::En { "Channels" } else { "聲道" }, ch_str),
        (
            if lang == Lang::En { "Duration" } else { "時長" },
            fmt_time(r.duration),
        ),
        (
            if lang == Lang::En { "File Size" } else { "檔案大小" },
            fmt_size(r.file_size),
        ),
        (
            if lang == Lang::En { "Avg Bitrate" } else { "平均位元率" },
            format!("{:.0} kbps", r.bitrate_kbps),
        ),
        (
            if lang == Lang::En { "Freq Ceiling" } else { "頻譜上限" },
            format!("{:.1} kHz", r.cutoff_hz / 1000.0),
        ),
    ];
    if let Some(e) = r.effective_bits {
        specs.push((
            if lang == Lang::En {
                "Effective Depth"
            } else {
                "實際位元深度"
            },
            format!("{e} bit"),
        ));
    }
    if let Some(p) = r.peak_db {
        specs.push((
            if lang == Lang::En { "Peak" } else { "峰值" },
            format!("{p:.1} dBFS"),
        ));
    }

    for (row_idx, chunk) in specs.chunks(5).enumerate() {
        if row_idx > 0 {
            ui.add_space(8.0);
        }
        ui.columns(5, |cols| {
            for (i, (k, v)) in chunk.iter().enumerate() {
                cols[i].vertical(|ui| {
                    ui.add(
                        egui::Label::new(RichText::new(*k).small().weak())
                            .wrap_mode(egui::TextWrapMode::Extend),
                    );
                    ui.add(
                        egui::Label::new(RichText::new(v).strong())
                            .wrap_mode(egui::TextWrapMode::Extend),
                    );
                });
            }
        });
    }

    ui.add_space(6.0);

    // Tags section with checkbox selection + unified Apply button
    let has_suggestions = r
        .tag_entries
        .iter()
        .any(|e| e.is_garbled && !e.candidates.is_empty());
    let bg = if r.tag_suspect {
        Color32::from_rgba_unmultiplied(220, 53, 69, 20)
    } else {
        Color32::from_rgba_unmultiplied(128, 128, 128, 18)
    };
    egui::Frame::NONE
        .fill(bg)
        .corner_radius(CornerRadius::same(8))
        .inner_margin(egui::Margin::same(8))
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.horizontal(|ui| {
                ui.label(
                    RichText::new(if lang == Lang::En { "Tags" } else { "標籤" })
                        .small()
                        .strong()
                        .weak(),
                );
                if r.tag_suspect {
                    ui.colored_label(
                        Color32::from_rgb(220, 53, 69),
                        RichText::new(if lang == Lang::En {
                            "⚠ Possible Mojibake"
                        } else {
                            "⚠ 疑似亂碼"
                        })
                        .small()
                        .strong(),
                    );
                }
                if has_suggestions && r.can_write_tags {
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        let count = rui.selected_fixes.len();
                        let apply_lbl = if lang == Lang::En {
                            format!("Apply ({count})")
                        } else {
                            format!("套用所選 ({count})")
                        };
                        if ui
                            .add_enabled(!rui.is_writing && count > 0, egui::Button::new(apply_lbl))
                            .clicked()
                        {
                            let lines: Vec<String> = r
                                .tag_entries
                                .iter()
                                .filter_map(|e| {
                                    let chosen = rui.selected_fixes.get(&e.raw_key)?;
                                    Some(format!(
                                        "{}: {} → {}",
                                        tag_label(&e.key, lang),
                                        e.value,
                                        chosen
                                    ))
                                })
                                .collect();
                            *pending_confirm = Some(PendingConfirm {
                                item_id,
                                path: path.to_path_buf(),
                                mode: *write_mode,
                                updates: rui.selected_fixes.clone(),
                                summary: lines.join("\n"),
                            });
                        }
                        ui.selectable_value(
                            write_mode,
                            TagWriteMode::Overwrite,
                            if lang == Lang::En { "Overwrite" } else { "覆蓋原檔" },
                        );
                        ui.selectable_value(
                            write_mode,
                            TagWriteMode::NewFile,
                            if lang == Lang::En { "Save Copy" } else { "另存新檔" },
                        );
                    });
                }
            });

            if r.tag_entries.is_empty() {
                ui.colored_label(
                    Color32::from_rgb(224, 123, 26),
                    if lang == Lang::En {
                        "No tags found"
                    } else {
                        "沒有讀到標籤"
                    },
                );
            } else {
                for entry in &r.tag_entries {
                    ui.horizontal(|ui| {
                        ui.add_sized(
                            [76.0, 18.0],
                            egui::Label::new(RichText::new(tag_label(&entry.key, lang)).weak()),
                        );
                        if entry.is_garbled {
                            ui.colored_label(
                                Color32::from_rgb(220, 53, 69),
                                format!("{}  ⚠", entry.value),
                            );
                        } else {
                            ui.label(&entry.value);
                        }
                    });
                    if entry.is_garbled && !entry.candidates.is_empty() {
                        ui.indent(format!("fix_{}_{}", item_id, entry.raw_key), |ui| {
                            for cand in &entry.candidates {
                                let is_sel = rui
                                    .selected_fixes
                                    .get(&entry.raw_key)
                                    .map(|s| s == &cand.text)
                                    .unwrap_or(false);
                                ui.horizontal(|ui| {
                                    if r.can_write_tags {
                                        let mut checked = is_sel;
                                        if ui.checkbox(&mut checked, "").changed() {
                                            if checked {
                                                rui.selected_fixes
                                                    .insert(entry.raw_key.clone(), cand.text.clone());
                                            } else {
                                                rui.selected_fixes.remove(&entry.raw_key);
                                            }
                                        }
                                    }
                                    ui.label(
                                        RichText::new(cand.encoding_name)
                                            .small()
                                            .strong()
                                            .color(Color32::from_rgb(100, 149, 237)),
                                    );
                                    ui.label(&cand.text);
                                    if ui.small_button("📋").clicked() {
                                        *copied = Some(cand.text.clone());
                                    }
                                });
                            }
                        });
                    }
                }
            }

            if rui.is_writing {
                ui.horizontal(|ui| {
                    ui.spinner();
                    ui.label(if lang == Lang::En {
                        "Writing tags…"
                    } else {
                        "寫入標籤中…"
                    });
                });
            }
            if let Some((ref out_path, mode)) = rui.result_path {
                let name = out_path.file_name().and_then(|s| s.to_str()).unwrap_or("");
                let msg = match (lang, mode) {
                    (Lang::En, TagWriteMode::NewFile) => format!("✓ Saved repaired copy: {name}"),
                    (Lang::En, TagWriteMode::Overwrite) => format!("✓ Updated tags in: {name}"),
                    (Lang::Zh, TagWriteMode::NewFile) => format!("✓ 已另存修復檔：{name}"),
                    (Lang::Zh, TagWriteMode::Overwrite) => format!("✓ 已寫回更新標籤：{name}"),
                };
                ui.colored_label(Color32::from_rgb(34, 160, 85), msg);
            }
            if let Some(ref err) = rui.error_msg {
                ui.colored_label(Color32::from_rgb(220, 53, 69), format!("✕ {err}"));
            }
        });

    ui.add_space(6.0);

    // Interactive spectrogram (click to zoom)
    if render_spectrogram(ui, r, rui.texture.as_ref(), 190.0, true, false, lang) {
        *want_zoom = Some(item_id);
    }

    ui.add_space(4.0);
    // Concise findings
    for line in format_findings(r, lang) {
        let is_note = line.starts_with('※') || line.starts_with("Note:");
        if is_note {
            ui.label(RichText::new(format!("• {line}")).small().weak());
        } else {
            ui.label(format!("• {line}"));
        }
    }
}

fn render_spectrogram(
    ui: &mut egui::Ui,
    r: &AudioReport,
    texture: Option<&TextureHandle>,
    height: f32,
    allow_zoom: bool,
    show_time_axis: bool,
    lang: Lang,
) -> bool {
    let w = ui.available_width();
    let sense = if allow_zoom {
        Sense::click().union(Sense::hover())
    } else {
        Sense::hover()
    };
    let (rect, resp) = ui.allocate_exact_size(Vec2::new(w, height), sense);
    let painter = ui.painter_at(rect);

    if let Some(tex) = texture {
        painter.image(
            tex.id(),
            rect,
            Rect::from_min_max(Pos2::ZERO, Pos2::new(1.0, 1.0)),
            Color32::WHITE,
        );
    } else {
        painter.rect_filled(rect, CornerRadius::same(6), Color32::from_rgb(12, 8, 22));
    }

    let nyq = r.sample_rate / 2.0 / 1000.0;
    let step = if nyq > 40.0 {
        10.0
    } else if nyq > 20.0 {
        5.0
    } else {
        4.0
    };
    let mut f = step;
    while f < nyq {
        let y = rect.bottom() - (f / nyq) as f32 * rect.height();
        painter.line_segment(
            [Pos2::new(rect.left(), y), Pos2::new(rect.right(), y)],
            Stroke::new(0.6, Color32::from_rgba_unmultiplied(255, 255, 255, 50)),
        );
        painter.text(
            Pos2::new(rect.left() + 6.0, y - 2.0),
            egui::Align2::LEFT_BOTTOM,
            format!("{}k", f as i32),
            FontId::proportional(10.0),
            Color32::from_rgba_unmultiplied(255, 255, 255, 210),
        );
        f += step;
    }

    if nyq > 22.5 {
        let y = rect.bottom() - (22.05 / nyq) as f32 * rect.height();
        let mut x = rect.left();
        while x < rect.right() {
            painter.line_segment(
                [
                    Pos2::new(x, y),
                    Pos2::new((x + 6.0).min(rect.right()), y),
                ],
                Stroke::new(1.2, Color32::from_rgb(0, 230, 255)),
            );
            x += 10.0;
        }
        painter.text(
            Pos2::new(rect.right() - 6.0, y - 3.0),
            egui::Align2::RIGHT_BOTTOM,
            "CD 22.05k",
            FontId::proportional(10.0),
            Color32::from_rgb(0, 230, 255),
        );
    }

    // Hover crosshair & readout
    if let Some(pos) = resp.hover_pos() {
        let nx = ((pos.x - rect.left()) / rect.width()).clamp(0.0, 1.0) as f64;
        let ny = ((pos.y - rect.top()) / rect.height()).clamp(0.0, 1.0) as f64;
        let freq_khz = (1.0 - ny) * nyq;
        let time_s = nx * r.duration;
        let db = if !r.spectrogram_cols.is_empty() {
            let ci = ((nx * r.spectrogram_cols.len() as f64) as usize)
                .min(r.spectrogram_cols.len() - 1);
            let col = &r.spectrogram_cols[ci];
            let bi = (((1.0 - ny) * col.len() as f64) as usize).min(col.len() - 1);
            Some(col[bi])
        } else {
            None
        };
        let dash = Stroke::new(0.8, Color32::from_rgba_unmultiplied(255, 255, 255, 170));
        painter.line_segment([Pos2::new(pos.x, rect.top()), Pos2::new(pos.x, rect.bottom())], dash);
        painter.line_segment([Pos2::new(rect.left(), pos.y), Pos2::new(rect.right(), pos.y)], dash);

        let db_str = db
            .map(|v| format!("{v:.1} dBFS"))
            .unwrap_or_else(|| "—".to_string());
        let label = format!("{}  ·  {freq_khz:.2} kHz  ·  {db_str}", fmt_time(time_s));
        let tx = if pos.x > rect.center().x {
            pos.x - 10.0
        } else {
            pos.x + 10.0
        };
        let align = if pos.x > rect.center().x {
            egui::Align2::RIGHT_BOTTOM
        } else {
            egui::Align2::LEFT_BOTTOM
        };
        let galley = painter.layout_no_wrap(label, FontId::monospace(11.0), Color32::WHITE);
        let box_pos = if align == egui::Align2::RIGHT_BOTTOM {
            Pos2::new(tx - galley.size().x - 10.0, (pos.y - galley.size().y - 10.0).max(rect.top() + 2.0))
        } else {
            Pos2::new(tx, (pos.y - galley.size().y - 10.0).max(rect.top() + 2.0))
        };
        let bg_rect = Rect::from_min_size(box_pos, galley.size() + Vec2::new(10.0, 6.0));
        painter.rect_filled(bg_rect, CornerRadius::same(4), Color32::from_rgba_unmultiplied(0, 0, 0, 200));
        painter.galley(box_pos + Vec2::new(5.0, 3.0), galley, Color32::WHITE);
    }

    if allow_zoom {
        let nyq_str = format!("{nyq:.2}").trim_end_matches('0').trim_end_matches('.').to_string();
        let cap = if lang == Lang::En {
            format!("0–{nyq_str} kHz · Hover to inspect · Click to zoom")
        } else {
            format!("0–{nyq_str} kHz · 滑鼠懸停看數值 · 點擊放大")
        };
        painter.text(
            Pos2::new(rect.left() + 6.0, rect.bottom() - 4.0),
            egui::Align2::LEFT_BOTTOM,
            cap,
            FontId::proportional(9.5),
            Color32::from_rgba_unmultiplied(255, 255, 255, 190),
        );
    }

    if show_time_axis {
        ui.horizontal(|ui| {
            for i in 0..=5 {
                ui.label(
                    RichText::new(fmt_time(r.duration * i as f64 / 5.0))
                        .small()
                        .weak(),
                );
                if i < 5 {
                    ui.add_space((w / 5.0 - 36.0).max(0.0));
                }
            }
        });
    }

    allow_zoom && resp.clicked()
}

fn build_spec_texture(ctx: &egui::Context, r: &AudioReport) -> Option<TextureHandle> {
    let (w, h, rgb) = render_spectrogram_rgb(&r.spectrogram_cols);
    if w == 0 || h == 0 {
        return None;
    }
    let img = ColorImage::from_rgb([w, h], &rgb);
    Some(ctx.load_texture(format!("spec_{}", r.path), img, TextureOptions::LINEAR))
}

fn collect_audio_files(path: &Path, out: &mut Vec<PathBuf>) {
    if path.is_dir() {
        if let Ok(rd) = fs::read_dir(path) {
            for entry in rd.flatten() {
                let p = entry.path();
                if let Some(name) = p.file_name().and_then(|s| s.to_str()) {
                    if name.starts_with('.') {
                        continue;
                    }
                }
                collect_audio_files(&p, out);
            }
        }
    } else if path.is_file() {
        let ext = path
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_lowercase();
        if SUPPORTED_EXTS.contains(&ext.as_str()) {
            out.push(path.to_path_buf());
        }
    }
}

fn fmt_time(sec: f64) -> String {
    let s = sec.max(0.0) as u64;
    format!("{}:{:02}", s / 60, s % 60)
}

fn fmt_size(bytes: u64) -> String {
    let mut v = bytes as f64;
    for unit in ["B", "KB", "MB", "GB", "TB"] {
        if v < 1024.0 || unit == "TB" {
            return if unit == "B" {
                format!("{v:.0} {unit}")
            } else {
                format!("{v:.1} {unit}")
            };
        }
        v /= 1024.0;
    }
    format!("{bytes} B")
}

fn tag_label(key: &str, lang: Lang) -> &'static str {
    match (key, lang) {
        ("title", Lang::Zh) => "曲名",
        ("title", Lang::En) => "Title",
        ("artist", Lang::Zh) => "演出者",
        ("artist", Lang::En) => "Artist",
        ("album", Lang::Zh) => "專輯",
        ("album", Lang::En) => "Album",
        ("album_artist", Lang::Zh) => "專輯演出者",
        ("album_artist", Lang::En) => "Album Artist",
        ("track", Lang::Zh) => "音軌",
        ("track", Lang::En) => "Track",
        ("disc", Lang::Zh) => "碟號",
        ("disc", Lang::En) => "Disc",
        ("date", Lang::Zh) => "日期",
        ("date", Lang::En) => "Date",
        ("genre", Lang::Zh) => "類型",
        ("genre", Lang::En) => "Genre",
        ("composer", Lang::Zh) => "作曲",
        ("composer", Lang::En) => "Composer",
        _ => "—",
    }
}

fn format_findings(r: &AudioReport, lang: Lang) -> Vec<String> {
    let mut out = Vec::new();
    let nyq = r.sample_rate / 2.0;
    let cut_k = r.cutoff_hz / 1000.0;
    let sr_k = r.sample_rate / 1000.0;
    if r.lossy {
        if lang == Lang::En {
            out.push(format!("{} is a lossy compressed format and not Hi-Res.", r.codec));
            out.push(format!("Effective frequency ceiling is around {cut_k:.1} kHz."));
        } else {
            out.push(format!("{} 為有損壓縮格式，不屬於 Hi-Res。", r.codec));
            out.push(format!("頻譜有效上限約 {cut_k:.1} kHz。"));
        }
    } else {
        if r.sample_rate > 48000.0 && r.cutoff_hz < 23000.0 {
            out.push(if lang == Lang::En {
                format!("Sample rate is {sr_k:.1} kHz, but the spectrum cuts off around {cut_k:.1} kHz — consistent with upsampling.")
            } else {
                format!("取樣率 {sr_k:.1} kHz，但頻譜在約 {cut_k:.1} kHz 即截止 —— 與 44.1/48 kHz 來源升頻特徵相符。")
            });
        }
        if r.gentle_upsample {
            let drop = r.ultrasonic_drop_db.unwrap_or(0.0);
            out.push(if lang == Lang::En {
                format!("Energy above 22.5 kHz drops by ~{drop:.0} dB compared to 15–20 kHz — consistent with gentle-filter upsampling.")
            } else {
                format!("22.5 kHz 以上能量較 15–20 kHz 劇降約 {drop:.0} dB —— 符合柔和濾波器升頻特徵。")
            });
        }
        if r.dither_suspect {
            let nf = r.noise_floor_db.unwrap_or(-96.0);
            out.push(if lang == Lang::En {
                format!("Flat high-frequency noise floor near {nf:.1} dBFS (close to 16-bit dither level).")
            } else {
                format!("偵測到接近 {nf:.1} dBFS 的平坦高頻底噪（接近 16-bit 理論 dither 水準）。")
            });
        }
        if r.limited_bandwidth_vintage {
            out.push(if lang == Lang::En {
                "High-frequency energy is naturally weak with no sharp artificial cutoff — please verify with the spectrogram.".to_string()
            } else {
                "高頻能量本身偏弱但無明顯人為磚牆截止，建議點擊頻譜圖人工確認。".to_string()
            });
        }
        if let (Some(d), Some(e)) = (r.declared_bits, r.effective_bits) {
            if d >= 24 && e <= 16 {
                out.push(if lang == Lang::En {
                    format!("Declared {d}-bit, but only {e} bits are used — zero-padded 16-bit content.")
                } else {
                    format!("宣稱 {d} bit，但實際只用到 {e} bit（低位元全為 0）—— 16 bit 內容補零而成。")
                });
            }
        }
        if matches!(r.verdict, Verdict::Genuine | Verdict::Standard) {
            out.push(if lang == Lang::En {
                format!("Spectrum extends to around {cut_k:.1} kHz (Nyquist {:.1} kHz) with no abnormal cutoff.", nyq / 1000.0)
            } else {
                format!("頻譜延伸至約 {cut_k:.1} kHz（Nyquist {:.1} kHz），沒有異常截止。", nyq / 1000.0)
            });
        }
    }
    out.push(if lang == Lang::En {
        "Note: Heuristic spectral analysis for reference only.".to_string()
    } else {
        "※ 為頻譜啟發式判斷，僅供參考；本身頻寬有限的老錄音可能誤判。".to_string()
    });
    out
}

/// Loads an OS-installed CJK font so Chinese/Japanese tags render sharply without bloating the .exe.
fn install_system_cjk_font(ctx: &egui::Context) {
    let candidates = [
        // Windows
        r"C:\Windows\Fonts\msjh.ttc",
        r"C:\Windows\Fonts\msyh.ttc",
        r"C:\Windows\Fonts\meiryo.ttc",
        r"C:\Windows\Fonts\YuGothR.ttc",
        // macOS
        "/System/Library/Fonts/PingFang.ttc",
        "/System/Library/Fonts/STHeiti Light.ttc",
        "/System/Library/Fonts/Hiragino Sans GB.ttc",
        // Linux
        "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
    ];
    for p in candidates {
        if let Ok(bytes) = fs::read(p) {
            let mut fonts = FontDefinitions::default();
            fonts
                .font_data
                .insert("cjk".to_owned(), Arc::new(FontData::from_owned(bytes)));
            fonts
                .families
                .entry(FontFamily::Proportional)
                .or_default()
                .push("cjk".to_owned());
            fonts
                .families
                .entry(FontFamily::Monospace)
                .or_default()
                .push("cjk".to_owned());
            ctx.set_fonts(fonts);
            return;
        }
    }
}
