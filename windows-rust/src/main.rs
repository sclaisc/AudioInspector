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

    // Launch native GUI (uses wgpu: prefers hardware GPU, falls back to software WARP on RDP)
    use eframe::{egui_wgpu, wgpu};
    use std::sync::Arc;

    let mut wgpu_options = egui_wgpu::WgpuConfiguration::default();
    let mut create_new = egui_wgpu::WgpuSetupCreateNew::default();
    create_new.instance_descriptor.backends =
        wgpu::Backends::from_env().unwrap_or(wgpu::Backends::PRIMARY | wgpu::Backends::GL);
    create_new.native_adapter_selector = Some(Arc::new(|adapters, surface| {
        let mut candidates: Vec<&wgpu::Adapter> = adapters
            .iter()
            .filter(|a| match surface {
                Some(s) => a.is_surface_supported(s),
                None => true,
            })
            .collect();

        let adapter_rank = |a: &wgpu::Adapter| -> (u8, u8) {
            let info = a.get_info();
            let dev_rank = match info.device_type {
                wgpu::DeviceType::DiscreteGpu => 0,
                wgpu::DeviceType::IntegratedGpu => 1,
                wgpu::DeviceType::VirtualGpu => 2,
                wgpu::DeviceType::Cpu => 3, // Windows WARP software renderer (fixes RDP)
                wgpu::DeviceType::Other => 4,
            };
            let backend_rank = match info.backend {
                wgpu::Backend::Metal => 0,
                wgpu::Backend::Dx12 => 1,
                wgpu::Backend::Vulkan => 2,
                wgpu::Backend::Gl => 3,
                _ => 4,
            };
            (dev_rank, backend_rank)
        };

        candidates.sort_by_key(|a| adapter_rank(a));
        if let Some(best) = candidates.first() {
            return Ok((*best).clone());
        }

        let details: Vec<String> = adapters
            .iter()
            .map(|a| {
                let info = a.get_info();
                let compat = surface.map(|s| a.is_surface_supported(s));
                format!(
                    "- {} ({:?}, {:?}, surface_supported={:?})",
                    info.name, info.backend, info.device_type, compat
                )
            })
            .collect();
        Err(format!(
            "No compatible wgpu adapter found. Enumerated {} adapter(s):\n{}",
            adapters.len(),
            if details.is_empty() {
                "  (none)".to_string()
            } else {
                details.join("\n")
            }
        ))
    }));
    wgpu_options.wgpu_setup = egui_wgpu::WgpuSetup::CreateNew(create_new);

    let mut viewport = eframe::egui::ViewportBuilder::default()
        .with_inner_size([860.0, 680.0])
        .with_min_inner_size([680.0, 520.0])
        .with_title("Audio Inspector")
        .with_drag_and_drop(true);
    if let Ok(icon) = eframe::icon_data::from_png_bytes(include_bytes!("../assets/app_icon.png")) {
        viewport = viewport.with_icon(Arc::new(icon));
    }

    let opts = eframe::NativeOptions {
        viewport,
        wgpu_options,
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
