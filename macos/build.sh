#!/bin/bash
set -e
cd "$(dirname "$0")"

echo "Building shared Rust core..."
cargo build --release --lib --manifest-path ../core/Cargo.toml

mkdir -p .build/release
swiftc \
  -module-cache-path .build/mc \
  -O \
  -parse-as-library \
  -target arm64-apple-macos13.0 \
  -import-objc-header ../core/include/audio_inspector_core.h \
  Sources/AudioInspector/RustCoreBridge.swift \
  Sources/AudioInspector/App.swift \
  ../core/target/release/libaudio_inspector_core.a \
  -o .build/release/AudioInspector

APP="AudioInspector.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp .build/release/AudioInspector "$APP/Contents/MacOS/"
mkdir -p "$APP/Contents/Resources"; cp icon/AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Audio Inspector</string>
<key>CFBundleDisplayName</key><string>Audio Inspector</string>
<key>CFBundleIdentifier</key><string>local.audioinspector</string>
<key>CFBundleExecutable</key><string>AudioInspector</string>
<key>CFBundleIconFile</key><string>AppIcon</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.2.0</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP"
echo "Built $APP"
