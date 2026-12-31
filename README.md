# Audio Inspector

<p align="center">
  <img width="49%" alt="AudioInspector Screenshot 1" src="https://github.com/user-attachments/assets/47178af1-b730-46c9-9dde-b80ed44d04df" />
  <img width="49%" alt="AudioInspector Screenshot 2" src="https://github.com/user-attachments/assets/8248ab21-9335-4374-bd50-26536c4d87d4" />
</p>



跨平台音訊規格與假 Hi-Res 檢測工具（macOS / Windows）。拖入音樂檔或資料夾即可檢視技術規格、內嵌標籤（含亂碼警告）、頻譜圖（標示 CD 22.05 kHz 界線），並進行假 Hi-Res 與有損來源轉檔的啟發式判斷。

A cross-platform audio specification & fake Hi-Res inspection tool for macOS and Windows. Drag and drop audio files or folders to inspect technical specs, embedded tags (with mojibake detection), spectrogram (with a CD 22.05 kHz marker), and heuristic fake Hi-Res / lossy-transcode checks.

---

## 功能特色 / Features

- 拖放多個音訊檔或整個資料夾（背景雙執行緒排隊分析，清除時自動取消排隊）
  / Drag and drop multiple files or folders (background queue with 2 worker threads and instant cancel on clear)
- 技術規格檢測：格式、取樣率、宣稱與實際有效位元深度、聲道、時長、檔案大小、平均位元率、峰值、頻譜上限
  / Technical specs: container/codec, sample rate, declared & effective bit depth, channels, duration, file size, average bitrate, peak dBFS, frequency ceiling
  <img width="798" height="452" alt="clean-redacted" src="https://github.com/user-attachments/assets/bcd08956-cb3a-41e9-adc8-94947443473f" />

- 互動式頻譜圖視覺化：懸停顯示精準 `m:ss · kHz · dBFS`，點擊放大檢視（Windows 支援右上角放大／還原／關閉與 `Esc`），超過 CD 頻寬時標出 `CD 22.05k` 參考線
  / Interactive spectrogram with hover crosshair (`m:ss · kHz · dBFS`), click-to-zoom modal (top-right maximize/restore/close & `Esc` on Windows), and a `CD 22.05k` reference line for Hi-Res files
- 內嵌標籤讀取、亂碼（Mojibake）偵測重解預覽與無損寫回（FLAC / MP3，預設另存新檔、可選覆蓋原檔）
  / Embedded tag viewer, mojibake re-decoding preview, and lossless write-back (FLAC / MP3; defaults to Save New Copy with optional Overwrite)
  <img width="645" height="471" alt="image" src="https://github.com/user-attachments/assets/b2682fe8-f667-47bc-ac92-91852b56155a" />

- 啟發式判斷：真 Hi-Res、規格正常、待人工確認（老錄音自然頻寬有限）、疑似假 Hi-Res（陡峭截斷／柔和濾波升頻／16-bit 補零／假 dither）、疑似有損來源轉檔、有損格式
  / Heuristic verdict: genuine Hi-Res, normal specs, needs review (naturally band-limited vintage recordings), suspected fake Hi-Res (brickwall / gentle-filter upsampling / zero-padded 16-bit / fake dither), suspected lossy transcode, or lossy format
- Light / Dark 深淺色模式切換（自動記憶偏好設定；Windows 同步標題列、macOS 同步系統外觀）
  / Light / Dark mode toggle (persisted; syncs title bar on Windows and app appearance on macOS)
- 繁體中文 / English 雙語介面即時切換（自動記憶偏好設定，涵蓋報告結論、標籤欄位與錯誤訊息）
  / Instant Traditional Chinese / English UI switching (persisted; covers verdicts, findings, tag labels, and errors)

## 支援格式與架構 / Supported Formats & Architecture

v2.0 起採用 **共用 Rust Core（`core/`）+ 原生 UI** 架構：macOS 維持原生 **SwiftUI**，Windows 全面改用原生 **Rust (`eframe`/`egui` + `wgpu` DX12/WARP)**，雙平台共用同一套解碼、FFT、真假 Hi-Res 判斷與亂碼修復演算法，免安裝 Python / FFmpeg。

| 平台 / Platform | 前端 UI | 檔案大小 | 支援格式 / Formats | 解碼方式 / Backend |
| --- | --- | --- | --- | --- |
| **macOS** | 原生 SwiftUI | ~5.4 MB | FLAC（含 32-bit/96kHz+）, WAV, AIFF, ALAC/M4A, MP3, AAC, CAF, MP4, OGG, Opus | 共用 Rust Core (`symphonia` + `rustfft` + 自訂 32-bit FLAC 解碼器) |
| **Windows** | 原生 Rust (`eframe`/`egui`) | ~8.5 MB | 同上 | 同上（支援硬體 DX12 與 RDP WARP 軟體渲染） |

## 專案結構 / Repository Structure

```text
AudioInspector/
├── README.md
├── .gitignore
├── core/                # 共用 Rust Core (symphonia, rustfft, flac32, repair, tags, C FFI)
├── macos/               # 原生 SwiftUI macOS App (Package.swift, Sources/, icon/, build.sh)
└── windows-rust/        # 原生 Rust Windows GUI App (Cargo.toml, src/, assets/, build.rs)
```

## 下載執行檔 / Downloads

預先編譯的執行檔請至 GitHub **Releases** 頁面下載：
Pre-built binaries are available on the GitHub **Releases** page:

- **macOS**：`AudioInspector-macOS.zip`（解壓後拖入 Applications 使用；適用於 macOS 13+ Apple Silicon）
- **Windows**：`AudioInspector-Windows.exe`（單一獨立執行檔，免安裝 Python / FFmpeg）

### 首次開啟提示 / First-Launch Security Warnings

因為未購買付費開發者簽章／公證憑證，首次開啟從瀏覽器下載的執行檔可能會被系統安全性機制攔截（僅需操作一次）：
Because the pre-built binaries are not signed with paid developer certificates, your OS may block the first launch (one-time step):

- **macOS（Gatekeeper：「無法驗證」/ "Apple could not verify"）**
  - **方法一（系統設定）**：先按「完成」，開啟 **系統設定 → 隱私權與安全性（私隱與保安）** → 往下捲找到「已阻擋『AudioInspector』」→ 點 **仍要打開**。
    / Click **Done**, open **System Settings → Privacy & Security**, scroll down to `"AudioInspector" was blocked`, and click **Open Anyway**.
  - **方法二（終端機移除下載隔離標記）**：
    ```bash
    xattr -cr /path/to/AudioInspector.app
    ```
  - *(若本機自行執行 `./macos/build.sh` 編譯則不會觸發此提示 / Building locally with `./macos/build.sh` avoids this prompt.)*
- **Windows（SmartScreen）**
  - 若出現藍色的「Windows 已保護您的電腦」畫面，點選 **其他資訊** → **仍要執行**。
    / If the "Windows protected your PC" prompt appears, click **More info** → **Run anyway**.

## 從原始碼建置 / Build from Source

### macOS（需要 macOS 13+、Rust toolchain 與 Swift / Xcode Command Line Tools）

```bash
./macos/build.sh
```

完成後會在 `macos/AudioInspector.app` 產生應用程式（預設目標為 `arm64-apple-macos13.0`）。

### Windows（需要 Rust toolchain）

```bash
cargo build --release --manifest-path windows-rust/Cargo.toml
```

完成後會輸出單一獨立執行檔至 `windows-rust/target/release/audio-inspector.exe`（已內嵌圖示與 DX12/WARP 軟體渲染支援）。

## 與其他 macOS 工具比較 / Comparison (macOS)

| 工具 / Tool | 定位 / Focus | 授權 / 價格 | 批次資料夾 / Batch | 頻譜圖 / Spectrogram | 假 Hi-Res 初判 | 標籤與亂碼修復 / Tags & Mojibake | 備註 / Notes |
| --- | --- | --- | --- | --- | --- | --- | --- |
| **Audio Inspector** | 原生專輯健檢（規格 + 頻譜 + 亂碼修復） | 免費開源 (MIT) | ✅ | ✅（含 `CD 22.05k` 參考線） | ✅ | ✅ 預覽＋FLAC/MP3 無損寫回 | Apple Silicon 原生 SwiftUI、免裝 FFmpeg、繁中/英文與深淺色 |
| **Spek** | 純頻譜圖檢視器 | 免費開源 | ❌（單檔） | ✅（完整刻度） | ❌（肉眼判讀） | ❌ | macOS 版更新較慢、介面較傳統 |
| **Fakin' The Funk** | 批次真偽檢測 | 商業付費（試用有限制） | ✅（表格總覽） | ✅ | ✅（多演算法） | ❌ | 偵測演算法成熟，非原生 Mac UI |
| **Lossless Audio Checker** | 無損檢測 | 免費閉源 | ✅ | ❌ | ✅ | ❌ | 介面陽春，無內建頻譜可供覆核 |
| **Audacity / iZotope RX** | 專業音訊編輯 | 免費 / 付費 | ❌ | ✅（高精細） | ❌ | ❌ | 適合單曲深挖，過重不適合快速掃描 |
| **Kid3 / Yate / Picard** | 標籤管理 | 免費 / 付費 | ✅ | ❌ | ❌ | ✅ 完整標籤編輯 | 專精標籤整理，不含頻譜與真偽檢測 |
| **MediaInfo** | 檔案規格檢視 | 免費 / MAS 付費 | ✅ | ❌ | ❌ | 僅檢視基本欄位 | 只看 header 宣稱規格，不會實際解碼分析 |

## 授權條款 / License

本專案採用 [MIT License](LICENSE) 授權。

This project is licensed under the [MIT License](LICENSE).

## 注意事項 / Notes

> 頻譜與位元深度判斷為啟發式分析，僅供參考；本身頻寬有限的錄音（如老錄音）可能會被誤判。
>
> Heuristic spectral analysis is for reference only; recordings with naturally limited bandwidth (e.g., vintage recordings) may trigger false positives.
