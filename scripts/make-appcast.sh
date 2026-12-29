#!/bin/zsh
# 更新の一覧 build/dist/appcast.xml を作り、更新用の鍵で署名する（scripts/package.sh の後に使う）。
# リリースには ZIP・SHA256SUMS.txt と一緒に appcast.xml も載せる。載せ忘れると、アプリは新しい版に気づけない。
# 秘密の鍵はこの Mac のキーチェーン（アカウント com.lisorizon.mlx）から読む。試験では UPDATE_KEY_FILE でファイルを渡せる
set -e
cd "${0:h}/.."
D=${1:-build/dist}; T=build/derived/SourcePackages/artifacts/sparkle/Sparkle/bin
Z=("$D"/lisorizon-MLX-*.zip(N)); [[ ${#Z} == 1 ]] || { echo "error: expected one ZIP in $D"; exit 1; }
V=${${Z[1]:t:r}#lisorizon-MLX-}
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cp "$Z[1]" "$W/"
KEY=(--account com.lisorizon.mlx); [[ -n "$UPDATE_KEY_FILE" ]] && KEY=(--ed-key-file "$UPDATE_KEY_FILE")
"$T/generate_appcast" "${KEY[@]}" --maximum-deltas 0 --link "https://github.com/Lis-louis/lisorizon-MLX/releases" \
  --download-url-prefix "${UPDATE_PREFIX:-https://github.com/Lis-louis/lisorizon-MLX/releases/download/v$V/}" "$W"
grep -q 'sparkle:edSignature=' "$W/appcast.xml" || { echo "error: the update is not signed (does the app contain the public key?)"; exit 1; }
cp "$W/appcast.xml" "$D/"
echo "$D/appcast.xml ($V)"
