#!/bin/zsh
# 使い方：scripts/build.sh [scheme]
set -e
cd "${0:h}/.."
xcodebuild build -scheme "${1:-lisorizon-MLX}" -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/derived -skipMacroValidation -skipPackagePluginValidation -quiet
