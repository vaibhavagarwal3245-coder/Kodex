#!/bin/bash
# Downloads the BeeWare Python-Apple-support package and places Python.xcframework at the project root.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/deps.env

if [ -f Python.xcframework/Info.plist ] && [ -f ".deps-stamp-python-${PYTHON_SUPPORT_TAG}" ]; then
  echo "Python.xcframework ${PYTHON_SUPPORT_TAG} already present."; exit 0
fi

URL="https://github.com/beeware/Python-Apple-support/releases/download/${PYTHON_SUPPORT_TAG}/Python-${PYTHON_VERSION}-iOS-support.${PYTHON_SUPPORT_BUILD}.tar.gz"
WORK="build/python-support"
rm -rf "$WORK" Python.xcframework && mkdir -p "$WORK"
echo "Downloading $URL"
curl -fL --retry 4 --retry-delay 3 -o "$WORK/support.tar.gz" "$URL"
ACTUAL=$(shasum -a 256 "$WORK/support.tar.gz" | awk '{print $1}')
echo "sha256: $ACTUAL"
if [ -n "${PYTHON_SUPPORT_SHA256:-}" ] && [ "$ACTUAL" != "$PYTHON_SUPPORT_SHA256" ]; then
  echo "error: checksum mismatch (expected $PYTHON_SUPPORT_SHA256)"; exit 1
fi
tar -xzf "$WORK/support.tar.gz" -C "$WORK"
SRC=$(find "$WORK" -maxdepth 2 -name Python.xcframework -type d | head -n1)
[ -n "$SRC" ] || { echo "error: Python.xcframework not found in the archive"; exit 1; }
mv "$SRC" Python.xcframework

# Sanity checks on the layout the Xcode script phase relies on.
[ -f Python.xcframework/Info.plist ] || { echo "error: xcframework Info.plist missing"; exit 1; }
if [ ! -f Python.xcframework/build/utils.sh ] && [ ! -f Python.xcframework/build/build_utils.sh ]; then
  echo "error: Python.xcframework/build/utils.sh missing; the support package layout changed"; exit 1
fi
ls -d Python.xcframework/ios-* >/dev/null 2>&1 || { echo "error: no ios-* slices in the xcframework"; exit 1; }
echo "Slices:"; ls -d Python.xcframework/ios-*
touch ".deps-stamp-python-${PYTHON_SUPPORT_TAG}"
du -sh Python.xcframework
