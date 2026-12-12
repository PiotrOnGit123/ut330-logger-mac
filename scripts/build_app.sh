#!/bin/bash
# Builds "UNI-T UT330 THC Logger.app" (release, ad-hoc signed) and optionally installs it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")/.."
# The macOS 27 SDK in the Command Line Tools lacks the SwiftUI macro plugin; the 26.5 SDK works.
if [ -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ] && ! xcode-select -p | grep -q Xcode.app; then
  export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
fi
swift build -c release --product THCLogger
BIN=$(swift build -c release --show-bin-path)/THCLogger
APP="build/UNI-T UT330 THC Logger.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/UNI-T UT330 THC Logger"
VERSION=1.0.0
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>UNI-T UT330 THC Logger</string>
<key>CFBundleDisplayName</key><string>UNI-T UT330 THC Logger</string>
<key>CFBundleIdentifier</key><string>local.thclogger.app</string>
<key>CFBundleExecutable</key><string>UNI-T UT330 THC Logger</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSHumanReadableCopyright</key><string>Unofficial app, not affiliated with or endorsed by UNI-T. MIT License.</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDocumentTypes</key><array><dict>
  <key>CFBundleTypeName</key><string>CSV file</string>
  <key>CFBundleTypeRole</key><string>Viewer</string>
  <key>LSHandlerRank</key><string>Alternate</string>
  <key>LSItemContentTypes</key><array><string>public.comma-separated-values-text</string></array>
</dict></array>
</dict></plist>
PLIST
# Icon
TMP=$(mktemp -d)
swift scripts/make_icon.swift "$TMP/icon.png"
mkdir "$TMP/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$TMP"
codesign --force --deep --sign - "$APP"
echo "Built: $APP"
if [ "${1:-}" = "--install" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/UNI-T UT330 THC Logger.app"
  cp -R "$APP" "$HOME/Applications/"
  echo "Installed: $HOME/Applications/UNI-T UT330 THC Logger.app"
fi
