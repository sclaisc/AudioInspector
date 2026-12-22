# Audio Inspector (Windows 版)

功能與 macOS 版相同：拖入音樂檔或資料夾即可檢視規格、標籤（含亂碼提示）、頻譜圖（標出 CD 22.05 kHz 界線），並判斷是否為假 Hi-Res 或有損來源轉檔。另外支援 **Light / Dark 深淺色模式切換**（同步 Windows 標題列）與 **繁體中文／英文介面即時切換**（自動記憶偏好設定）。

支援格式：FLAC（含 32-bit/96kHz+）、WAV、AIFF、ALAC / M4A、MP3、AAC、OGG、Opus。內建 `soundfile` 與 `PyAV` 解碼器，**不需要額外安裝 FFmpeg**。

## 使用方法（二選一）

### 方法 1：直接執行（需要 Windows 已安裝 Python 3.10+）
雙擊 **`run.bat`**。第一次會自動建立 `.venv` 並安裝套件，之後會直接啟動視窗。

### 方法 2：打包成獨立 `AudioInspector.exe`
雙擊 **`build_exe.bat`**，完成後會在 `dist\AudioInspector.exe` 產生單一執行檔（已包含圖示與所有相依套件），可單獨複製到其他 Windows 電腦使用。

## 檔案說明
- `app.py`：PySide6 GUI 主程式（支援原生拖放、背景雙執行緒排隊分析、清除時取消排隊）
- `analyzer.py`：音訊解碼、FFT 頻譜、截止頻率偵測、位元深度偵測、標籤與亂碼判斷（也可 CLI 使用：`python analyzer.py 音樂檔.flac`）
- `app_icon.ico` / `app_icon.png`：與 macOS 版相同的應用程式圖示
- `requirements.txt`：Python 相依套件
- `run.bat`：直接啟動
- `build_exe.bat`：打包成 `.exe`
