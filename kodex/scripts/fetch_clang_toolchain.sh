#!/bin/bash
# Fetches the YoWASP Clang/LLD (WebAssembly) npm package and unpacks it into ATHARVCode/Toolchain/clang/gen.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/deps.env

DEST="ATHARVCode/Toolchain/clang"
if [ -f "$DEST/gen/bundle.js" ] && [ -f "$DEST/.version" ] && [ "$(cat "$DEST/.version")" = "$YOWASP_CLANG_VERSION" ]; then
  echo "@yowasp/clang ${YOWASP_CLANG_VERSION} already present."; exit 0
fi
WORK="build/clang-npm"
rm -rf "$WORK" "$DEST" && mkdir -p "$WORK" "$DEST"
( cd "$WORK" && npm pack "@yowasp/clang@${YOWASP_CLANG_VERSION}" --silent )
TARBALL=$(ls "$WORK"/*.tgz | head -n1)
echo "sha256: $(shasum -a 256 "$TARBALL" | awk '{print $1}')"
tar -xzf "$TARBALL" -C "$WORK"
[ -d "$WORK/package/gen" ] || { echo "error: package/gen missing in the npm tarball"; exit 1; }
cp -R "$WORK/package/gen" "$DEST/gen"
cp "$WORK/package/LICENSE.txt" "$DEST/" 2>/dev/null || true
cp "$WORK/package/package.json" "$DEST/"
echo "$YOWASP_CLANG_VERSION" > "$DEST/.version"
[ -f "$DEST/gen/bundle.js" ] || { echo "error: gen/bundle.js missing"; exit 1; }
echo "Toolchain files:"; ls -la "$DEST/gen" | head -30
du -sh "$DEST"
