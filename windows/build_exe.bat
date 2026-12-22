@echo off
setlocal
cd /d "%~dp0"

if not exist .venv (
    echo [1/3] Creating virtual environment...
    python -m venv .venv
)
call .venv\Scripts\activate.bat

echo [2/3] Installing dependencies...
pip install --upgrade pip
pip install -r requirements.txt pyinstaller

echo [3/3] Building AudioInspector.exe...
pyinstaller --noconfirm --clean --onefile --windowed ^
    --name AudioInspector ^
    --icon app_icon.ico ^
    --add-data "app_icon.ico;." ^
    --add-data "app_icon.png;." ^
    --collect-all soundfile ^
    --collect-all av ^
    app.py

echo.
echo Done! Executable is at: dist\AudioInspector.exe
pause
