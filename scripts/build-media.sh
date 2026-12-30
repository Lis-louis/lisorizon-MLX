#!/bin/zsh
# 画像を作る補助プログラム（build/media/lisorizon-media）を組み立てる。stable-diffusion.cpp は版を固定して取る
set -e
cd "${0:h}/.."
TAG=master-1352-400a530
COMMIT=400a53052b71177602590abfb33f8a39829d7d0a
S=build/sdcpp
CMAKE=${CMAKE:-$(command -v cmake || true)}
[[ -n "$CMAKE" ]] || CMAKE=build/tools/cmake/CMake.app/Contents/bin/cmake
[[ -x "$CMAKE" ]] || { echo "error: cmake not found (set CMAKE=/path/to/cmake)"; exit 1; }
[[ -d "$S" ]] || git -c advice.detachedHead=false clone -q --depth 1 --branch $TAG --recurse-submodules --shallow-submodules https://github.com/leejet/stable-diffusion.cpp "$S"
[[ "$(git -C "$S" rev-parse HEAD)" == "$COMMIT" ]] || { echo "error: $S is not at $COMMIT"; exit 1; }
# できたものに、組み立てた場所の名前を残さない
F="-ffile-prefix-map=$PWD/="
"$CMAKE" -S media -B build/media -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS="$F" -DCMAKE_CXX_FLAGS="$F" -DCMAKE_OBJC_FLAGS="$F" -DCMAKE_OBJCXX_FLAGS="$F" -DSDCPP_DIR="$PWD/$S" -DSD_METAL=ON \
  -DSD_WEBP=OFF -DSD_WEBM=OFF -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DCMAKE_OSX_ARCHITECTURES=arm64 > build/media-configure.log 2>&1 || { tail -20 build/media-configure.log; exit 1; }
"$CMAKE" --build build/media --target lisorizon-media -j 8 > build/media-build.log 2>&1 || { tail -20 build/media-build.log; exit 1; }
strip -x build/media/lisorizon-media
# macOS に入っている部品だけを使っているか
if otool -L build/media/lisorizon-media | tail -n +2 | grep -vE '^\s*(/usr/lib/|/System/)'; then echo "error: unexpected library"; exit 1; fi
