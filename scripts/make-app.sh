#!/bin/zsh
# ビルド済みの部品から build/lisorizon-MLX.app（引数があればそこ）を作る（この Mac で試す用。配布用の署名はしていない）
set -e
cd "${0:h}/.."
P=build/derived/Build/Products/Release; A=${1:-build/lisorizon-MLX.app}   # 開いているアプリを上書きしないよう、別の場所にも作れる
[[ -x build/media/lisorizon-media ]] || { echo "error: run scripts/build-media.sh first"; exit 1; }
rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" "$A/Contents/Helpers"
# 画像を作る補助プログラム（作るときだけ動く）
cp build/media/lisorizon-media "$A/Contents/Helpers/"
cp "$P/LisorizonApp" "$A/Contents/MacOS/lisorizon-MLX"
# 端末のコマンド（設定の「CLI」から /usr/local/bin にリンクを置ける）
cp "$P/lisorizon" "$A/Contents/MacOS/lisorizon"
# 会話の学習をする補助プログラム（学習のときだけ動く。計算の部品を Resources から読むので MacOS に置く）
cp "$P/lisorizon-train" "$A/Contents/MacOS/lisorizon-train"
# 更新の部品（Sparkle）。サンドボックスのアプリ用の XPC は使わないので入れない
F="$A/Contents/Frameworks/Sparkle.framework"; mkdir -p "$A/Contents/Frameworks"
ditto "$P/Sparkle.framework" "$F"; rm -rf "$F/XPCServices" "$F/Versions/B/XPCServices"
for b in "$P"/*.bundle; do cp -R "$b" "$A/Contents/Resources/"; done
I=build/icon.iconset; rm -rf "$I"; mkdir -p "$I"
for z in 16 32 128 256 512; do
  sips -z $z $z Assets/app-icon.png --out "$I/icon_${z}x${z}.png" >/dev/null
  sips -z $((z*2)) $((z*2)) Assets/app-icon.png --out "$I/icon_${z}x${z}@2x.png" >/dev/null
done
iconutil -c icns "$I" -o "$A/Contents/Resources/AppIcon.icns"
cp LICENSE "$A/Contents/Resources/LICENSE.txt"
cp BRAND_GUIDELINES.md THIRD_PARTY_LICENSES.txt "$A/Contents/Resources/"
# ロゴは MIT の対象外。改変版を配るときは Assets/lisorizon_logo.png を消す（なければ起動画面は出ない）
[[ -f Assets/lisorizon_logo.png ]] && cp Assets/lisorizon_logo.png "$A/Contents/Resources/"
cat > "$A/Contents/Info.plist" <<X
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.lisorizon.mlx</string>
<key>CFBundleName</key><string>lisorizon-MLX</string>
<key>CFBundleExecutable</key><string>lisorizon-MLX</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.9.0</string>
<key>CFBundleVersion</key><string>16</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>ja</string><string>en</string></array>
<key>NSHumanReadableCopyright</key><string>Copyright (c) 2026 Lis-louis. Code: MIT License. The lisorizon logo is not covered by the MIT License.</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSCalendarsFullAccessUsageDescription</key><string>AI がカレンダーの予定を見たり足したりするときに使います。The AI uses this to read and add calendar events when you ask.</string>
<key>NSRemindersFullAccessUsageDescription</key><string>AI がリマインダーを見たり足したりするときに使います。The AI uses this to read and add reminders when you ask.</string>
<key>NSAppleEventsUsageDescription</key><string>設定で選んだとき、ブラウザの長く見ていないタブを閉じてメモリを空けるために使います。lisorizon コマンドを入れるときのパスワードの確認にも使います。Used to close browser tabs you have not viewed for a while, if you turn that on, and to ask for a password when installing the lisorizon command.</string>
</dict></plist>
X
# 配布用（RELEASE=1）だけ、アプリの中からの更新を使えるようにする。ほかは新しい版を知らせるだけ（自分で直した版が公式の版で置き換わらないように）
I="$A/Contents/Info.plist"; K=$UPDATE_PUBLIC_KEY
[[ -z "$K" && "$RELEASE" == 1 ]] && K=$(<Assets/update-public-key.txt)
if [[ -n "$K" ]]; then
  plutil -insert SUPublicEDKey -string "$K" "$I"
  plutil -insert SUFeedURL -string "${UPDATE_FEED:-https://github.com/Lis-louis/lisorizon-MLX/releases/latest/download/appcast.xml}" "$I"
  plutil -insert SURequireSignedFeed -bool YES "$I"; plutil -insert SUVerifyUpdateBeforeExtraction -bool YES "$I"; plutil -insert SURequireFeedBundleIdentifier -bool YES "$I"
fi
# 試験的なモデル（MiniMax H3）は、自分で使う組み立てだけ。配るには、利用条件が求める悪用防止の仕組みと報告先が要る
[[ "$RELEASE" == 1 ]] || plutil -insert LisorizonExperimental -bool YES "$I"
codesign --force --sign - "$F/Versions/B/Autoupdate"
codesign --force --sign - "$F/Versions/B/Updater.app"
codesign --force --sign - "$F"
codesign --force --sign - "$A/Contents/Helpers/lisorizon-media"
codesign --force --sign - "$A/Contents/MacOS/lisorizon"
codesign --force --sign - "$A/Contents/MacOS/lisorizon-train"
codesign --force --sign - "$A"
