#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod gui;

use std::collections::HashMap;
use std::path::Path;

use audio_inspector_core::{analyzer, repair::TagWriteMode, tags};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();

    // CLI testing modes
    if args.len() >= 3 && args[0] == "--test-repair" {
        let mode = if args[1] == "overwrite" {
            TagWriteMode::Overwrite
        } else {
            TagWriteMode::NewFile
        };
        let p = Path::new(&args[2]);
        let entries = tags::read_tag_entries(p);
        let mut updates = HashMap::new();
        for e in &entries {
            if e.is_garbled {
                if let Some(best) = e.candidates.first() {
                    updates.insert(e.raw_key.clone(), best.text.clone());
                }
            }
        }
        if updates.is_empty() {
            println!("NO_REPAIR_NEEDED");
            return;
        }
        let ext = p
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_lowercase();
        let res = if ext == "flac" {
            tags::write_flac_tags(p, &updates, mode)
        } else {
            tags::write_mp3_tags(p, &updates, mode)
        };
        match res {
            Ok(out) => println!("REPAIRED_OK {} {:?}", out.display(), updates),
            Err(e) => {
                eprintln!("REPAIRED_ERR {}", e);
                std::process::exit(1);
            }
        }
        return;
    }

    if args.len() >= 2 && args[0] == "--cli" {
        for arg in &args[1..] {
            let p = Path::new(arg);
            match analyzer::analyze(p) {
                Ok(r) => {
                    println!(
                        "{} | {} | {:.0} Hz | declared={:?} | eff={:?} | cutoff={:.1} Hz | slope={:.1} | {} | suspect={}",
                        r.file_name,
                        r.codec,
                        r.sample_rate,
                        r.declared_bits,
                        r.effective_bits,
                        r.cutoff_hz,
                        r.cutoff_slope_db.unwrap_or(0.0),
                        r.verdict.title_zh(),
                        r.tag_suspect
                    );
                }
                Err(e) => eprintln!("{} | ERR: {}", arg, e),
            }
        }
        return;
    }

    // Show visible error dialogs if a panic occurs in Windows GUI mode
    std::panic::set_hook(Box::new(|info| {
        let msg = format!("Audio Inspector panic:\n{info}");
        let _ = std::fs::write("audio-inspector-error.log", &msg);
        let _ = rfd::MessageDialog::new()
            .set_level(rfd::MessageLevel::Error)
            .set_title("Audio Inspector Error")
            .set_description(&msg)
            .show();
    }));

    // Launch native GUI (uses wgpu: DX12/Vulkan/Metal with automatic software fallback on RDP)
    let opts = eframe::NativeOptions {
        viewport: eframe::egui::ViewportBuilder::default()
            .with_inner_size([860.0, 680.0])
            .with_min_inner_size([680.0, 520.0])
            .with_title("Audio Inspector")
            .with_drag_and_drop(true),
        ..Default::default()
    };
    if let Err(err) = eframe::run_native(
        "Audio Inspector",
        opts,
        Box::new(|cc| Ok(Box::new(gui::InspectorApp::new(cc)))),
    ) {
        let msg = format!("Failed to start Audio Inspector GUI:\n{err}");
        let _ = std::fs::write("audio-inspector-error.log", &msg);
        let _ = rfd::MessageDialog::new()
            .set_level(rfd::MessageLevel::Error)
            .set_title("Audio Inspector Error")
            .set_description(&msg)
            .show();
        std::process::exit(1);
    }
}
