#!/bin/zsh
# ビルド済みの部品から build/lisorizon-MLX.app を作る（この Mac で試す用。配布用の署名はしていない）
set -e
cd "${0:h}/.."
P=build/derived/Build/Products/Release; A=build/lisorizon-MLX.app
rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
cp "$P/LisorizonApp" "$A/Contents/MacOS/lisorizon-MLX"
for b in "$P"/*.bundle; do cp -R "$b" "$A/Contents/Resources/"; done
cp LICENSE THIRD_PARTY_LICENSES.txt "$A/Contents/Resources/"
cat > "$A/Contents/Info.plist" <<X
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.lisorizon.mlx</string>
<key>CFBundleName</key><string>lisorizon-MLX</string>
<key>CFBundleExecutable</key><string>lisorizon-MLX</string>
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
