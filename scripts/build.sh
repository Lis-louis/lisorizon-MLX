#!/bin/zsh
# アプリと測定の道具をまとめてビルドする
set -e
cd "${0:h}/.."
S=$(xcodebuild -list 2>/dev/null | sed -n '/Schemes:/,$p' | grep -E '^ *lisorizon-MLX(-Package)?$' | tail -1 | tr -d ' ')
[[ -n "$S" ]] || { echo "error: scheme not found"; exit 1; }
# OTHER_CFLAGS：できたものに、組み立てた場所の名前を残さない
xcodebuild build -scheme "$S" -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/derived -skipMacroValidation -skipPackagePluginValidation -quiet \
  "OTHER_CFLAGS=\$(inherited) -ffile-prefix-map=$PWD/="
