#!/bin/zsh
# 配布用の build/dist/lisorizon-MLX-<版>.zip と確認用の SHA-256 を作る
set -e
cd "${0:h}/.."
A=build/lisorizon-MLX.app
codesign --verify --deep --strict "$A"
V=$(plutil -extract CFBundleShortVersionString raw "$A/Contents/Info.plist")
rm -rf build/dist; mkdir -p build/dist
ditto -c -k --keepParent "$A" "build/dist/lisorizon-MLX-$V.zip"
(cd build/dist && shasum -a 256 *.zip | tee SHA256SUMS.txt)
