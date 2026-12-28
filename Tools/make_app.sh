#!/bin/bash
# Builds "HX-Effects Editor.app" into build (or the folder given). Signed for this Mac only.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out="${1:-build}"
app="$out/HX-Effects Editor.app"
swift build -c release --product HXBuilder
bin="$(swift build -c release --show-bin-path)"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/HXBuilder" "$app/Contents/MacOS/"
cp -R "$bin/HXEffectsBuilder_HXCore.bundle" "$app/Contents/Resources/"
icon=""
if [ -d Artwork ]; then                       # Tools/get_artwork.js
  cp Artwork/AppIcon.icns "$app/Contents/Resources/"
  mkdir "$app/Contents/Resources/Artwork"
  cp -R Artwork/models Artwork/models.json "$app/Contents/Resources/Artwork/"
  for logo in logo.png hx-effects.png tone3000.svg unit.png unit-rings.png; do
    if [ -f "Artwork/$logo" ]; then cp "Artwork/$logo" "$app/Contents/Resources/Artwork/"; fi
  done
  icon="<key>CFBundleIconFile</key><string>AppIcon</string>"
fi
cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>HX-Effects Editor</string>
<key>CFBundleExecutable</key><string>HXBuilder</string>
<key>CFBundleIdentifier</key><string>hx-effects-nam-lite.preset-builder</string>
$icon
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.music</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>HX Edit Preset</string>
<key>CFBundleTypeExtensions</key><array><string>hlx</string></array>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>LSHandlerRank</key><string>Alternate</string>
</dict></array>
</dict></plist>
P
codesign --force --sign - "$app"
echo "$(cd "$app" && pwd)"
