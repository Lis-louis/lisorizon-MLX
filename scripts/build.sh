#!/bin/zsh
# アプリと測定の道具をまとめてビルドする
set -e
cd "${0:h}/.."
S=$(xcodebuild -list 2>/dev/null | sed -n '/Schemes:/,$p' | grep -E '^ *lisorizon-MLX(-Package)?$' | tail -1 | tr -d ' ')
[[ -n "$S" ]] || { echo "error: scheme not found"; exit 1; }
xcodebuild build -scheme "$S" -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/derived -skipMacroValidation -skipPackagePluginValidation -quiet
