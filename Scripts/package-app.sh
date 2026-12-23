#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_DIR="$PROJECT_DIR/dist/Computer Use.app"

cd "$PROJECT_DIR"
swift build -c release --product AgentCUAApp
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$PROJECT_DIR/.build/release/AgentCUAApp" "$APP_DIR/Contents/MacOS/AgentCUAApp"
cp "$PROJECT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$PROJECT_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$PROJECT_DIR/Sources/AgentCUACore/Resources/session-widget.html" "$APP_DIR/Contents/Resources/session-widget.html"
# Use a persistent signing identity when one is installed. Ad-hoc signatures
# are still convenient for first launch, but macOS binds screen-recording
# authorization to each exact ad-hoc build, so re-builds require re-approval.
SIGNING_IDENTITY="${COMPUTER_USE_SIGNING_IDENTITY:-Computer Use Local Development}"
if security find-identity -p codesigning 2>/dev/null | grep -Fq "$SIGNING_IDENTITY"; then
  codesign --force --deep --sign "$SIGNING_IDENTITY" "$APP_DIR"
else
  codesign --force --deep --sign - "$APP_DIR"
  printf 'Warning: no persistent code-signing identity found; screen-capture permission may reset after rebuilds.\n' >&2
fi
printf 'Packaged %s\n' "$APP_DIR"
