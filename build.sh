#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="${BUILD_DIR:-$PROJECT_DIR/.build}"
APPLICATIONS_DIR="${APPLICATIONS_DIR:-$HOME/Applications}"
APP_DIR="$APPLICATIONS_DIR/WhisperDictation.app"
DASHBOARD_APP_DIR="$APPLICATIONS_DIR/Dictation Control.app"

mkdir -p "$BUILD_DIR" "$APP_DIR/Contents/MacOS"
/usr/bin/swiftc \
  -parse-as-library \
  -framework AppKit \
  -framework AVFoundation \
  -framework ApplicationServices \
  "$PROJECT_DIR/WhisperDictation.swift" \
  -o "$BUILD_DIR/WhisperDictation"

/bin/cp "$BUILD_DIR/WhisperDictation" "$APP_DIR/Contents/MacOS/WhisperDictation"
/bin/cp "$PROJECT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
/usr/bin/plutil -lint "$APP_DIR/Contents/Info.plist"
/usr/bin/codesign \
  --force \
  --sign - \
  --identifier com.sz.whisperdictation \
  -r "$PROJECT_DIR/WhisperDictation.requirements" \
  "$APP_DIR"

mkdir -p "$DASHBOARD_APP_DIR/Contents/MacOS" "$DASHBOARD_APP_DIR/Contents/Resources"
/usr/bin/swiftc \
  -parse-as-library \
  -framework AppKit \
  -framework SwiftUI \
  "$PROJECT_DIR/WhisperDictationDashboard.swift" \
  -o "$BUILD_DIR/DictationControl"
/bin/cp "$BUILD_DIR/DictationControl" "$DASHBOARD_APP_DIR/Contents/MacOS/DictationControl"
/bin/cp "$PROJECT_DIR/DictationControlInfo.plist" "$DASHBOARD_APP_DIR/Contents/Info.plist"
/bin/cp "$PROJECT_DIR/assets/DictationControl.icns" "$DASHBOARD_APP_DIR/Contents/Resources/DictationControl.icns"
/bin/cp "$PROJECT_DIR/assets/DictationControlMark.png" "$DASHBOARD_APP_DIR/Contents/Resources/DictationControlMark.png"
/usr/bin/plutil -lint "$DASHBOARD_APP_DIR/Contents/Info.plist"
/usr/bin/codesign \
  --force \
  --sign - \
  --identifier com.sz.dictationcontrol \
  -r "$PROJECT_DIR/DictationControl.requirements" \
  "$DASHBOARD_APP_DIR"

echo "Built $APP_DIR and $DASHBOARD_APP_DIR"
