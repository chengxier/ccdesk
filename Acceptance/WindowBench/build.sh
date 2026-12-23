#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
D="$1/Window Bench.app/Contents"
mkdir -p "$D/MacOS"
swiftc -swift-version 5 WindowBench.swift -o "$D/MacOS/WindowBench"
cat > "$D/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleName</key><string>Window Bench</string><key>CFBundleIdentifier</key><string>com.zhangcheng.WindowBench</string><key>CFBundleExecutable</key><string>WindowBench</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
if [[ "${2:-}" == "--demo" || "${2:-}" == "--overlay-check" ]]; then
    /usr/bin/plutil -insert LSUIElement -bool true "$D/Info.plist"
fi
codesign --force --sign - "$D/.."
if [[ "${2:-}" == "--demo" ]]; then exit 0; fi
swiftc -swift-version 5 PreviewCapture.swift -o "$1/pip"
if [[ "${2:-}" == "--overlay-check" ]]; then exit 0; fi
mkdir -p "$1/web"
W="$1/web/Web Bench.app/Contents"
mkdir -p "$W/MacOS"
cp WebBench.html "$1/web/"
swiftc -swift-version 5 WebBench.swift -o "$W/MacOS/WebBench"
sed -e 's/Window Bench/Web Bench/g' -e 's/WindowBench/WebBench/g' "$D/Info.plist" > "$W/Info.plist"
codesign --force --sign - "$W/.."
swiftc -swift-version 5 PreviewGesture.swift -o "$1/gesture"
swiftc -swift-version 5 -parse-as-library RecordPreview.swift -o "$1/record"
