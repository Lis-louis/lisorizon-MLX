#!/bin/zsh
# 先に RELEASE=1 scripts/make-app.sh、後に scripts/make-appcast.sh。配布用の build/dist/lisorizon-MLX-<版>.zip と確認用の SHA-256 を作る
set -e
cd "${0:h}/.."
A=${1:-build/lisorizon-MLX.app}
[[ "$(plutil -extract SUPublicEDKey raw "$A/Contents/Info.plist" 2>/dev/null)" == "$(<Assets/update-public-key.txt)" ]] || { echo "error: build the app with RELEASE=1 scripts/make-app.sh"; exit 1; }
codesign --verify --deep --strict "$A"
V=$(plutil -extract CFBundleShortVersionString raw "$A/Contents/Info.plist")
rm -rf build/dist; mkdir -p build/dist
ditto -c -k --keepParent "$A" "build/dist/lisorizon-MLX-$V.zip"
(cd build/dist && shasum -a 256 *.zip | tee SHA256SUMS.txt)
