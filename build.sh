#!/bin/bash
# Собирает dist/VirtualPatchcord.app (Universal arm64 + x86_64, ad-hoc подпись) без Xcode IDE.
set -euo pipefail
cd "$(dirname "$0")"

APP="dist/VirtualPatchcord.app"
mkdir -p dist
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"

# Каждая архитектура отдельным swift build (работает и с одними Command Line Tools), затем lipo.
for arch in arm64 x86_64; do
    swift build -c release --arch "$arch" --scratch-path ".build-$arch" >/dev/null
done
for bin in VirtualPatchcord PatchcordHelper; do
    out="$bin"; [ "$bin" = "PatchcordHelper" ] && out="patchcord-helper"
    lipo -create ".build-arm64/release/$bin" ".build-x86_64/release/$bin" -output "$APP/Contents/MacOS/$out"
done

# Иконка
ICONSET="$(mktemp -d)/AppIcon.iconset"; mkdir -p "$ICONSET"
swift tools/make_icon.swift "$ICONSET/base.png"
for s in 16 32 128 256 512; do
    sips -z $s $s "$ICONSET/base.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$ICONSET/base.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
rm "$ICONSET/base.png"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>VirtualPatchcord</string>
  <key>CFBundleIdentifier</key><string>local.virtualpatchcord</string>
  <key>CFBundleName</key><string>VirtualPatchcord</string>
  <key>CFBundleDisplayName</key><string>Виртуальный патчкорд</string>
  <key>CFBundleDevelopmentRegion</key><string>ru</string>
  <key>CFBundleLocalizations</key><array><string>ru</string></array>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.1.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP" && echo "Подпись: OK"
for f in VirtualPatchcord patchcord-helper; do lipo -archs "$APP/Contents/MacOS/$f"; done
echo "Готово: $APP"
