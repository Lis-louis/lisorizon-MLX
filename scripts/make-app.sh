#!/bin/zsh
# ビルド済みの部品から build/lisorizon-MLX.app を作る（この Mac で試す用。配布用の署名はしていない）
set -e
cd "${0:h}/.."
P=build/derived/Build/Products/Release; A=build/lisorizon-MLX.app
rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
cp "$P/LisorizonApp" "$A/Contents/MacOS/lisorizon-MLX"
for b in "$P"/*.bundle; do cp -R "$b" "$A/Contents/Resources/"; done
I=build/icon.iconset; rm -rf "$I"; mkdir -p "$I"
swift scripts/make-icon.swift build/icon.png
for z in 16 32 128 256 512; do
  sips -z $z $z build/icon.png --out "$I/icon_${z}x${z}.png" >/dev/null
  sips -z $((z*2)) $((z*2)) build/icon.png --out "$I/icon_${z}x${z}@2x.png" >/dev/null
done
iconutil -c icns "$I" -o "$A/Contents/Resources/AppIcon.icns"
cp LICENSE THIRD_PARTY_LICENSES.txt "$A/Contents/Resources/"
cat > "$A/Contents/Info.plist" <<X
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.lisorizon.mlx</string>
<key>CFBundleName</key><string>lisorizon-MLX</string>
<key>CFBundleExecutable</key><string>lisorizon-MLX</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>ja</string><string>en</string></array>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
X
codesign --force --sign - "$A"
