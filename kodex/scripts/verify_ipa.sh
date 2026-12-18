#!/bin/bash
# Verifies the structure of the unsigned IPA. Usage: scripts/verify_ipa.sh <ipa> <expected-version> <expected-build>
set -uo pipefail
# Runs every check and reports all failures at once (saves CI round trips).
FAILS=0
IPA="$1"; VERSION="$2"; BUILD="$3"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
fail () { echo "IPA CHECK FAILED: $*"; FAILS=$((FAILS+1)); }
die () { echo "IPA CHECK FATAL: $*"; exit 1; }
ok () { echo "ok: $*"; }

unzip -tq "$IPA" >/dev/null || die "zip archive is corrupt"; ok "zip integrity"
unzip -q "$IPA" -d "$WORK"
[ "$(ls "$WORK")" = "Payload" ] || die "top level must contain only Payload/"
APPS=("$WORK"/Payload/*.app); [ ${#APPS[@]} -eq 1 ] || die "expected exactly one .app in Payload"
APP="${APPS[0]}"; ok "Payload/$(basename "$APP")"
PLIST="$APP/Info.plist"; plutil -lint "$PLIST" >/dev/null || fail "Info.plist invalid"
pb () { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST"; }
[ "$(pb CFBundleIdentifier)" = "com.atharv.atharvcode" ] || fail "bundle id"
[ "$(pb CFBundleShortVersionString)" = "$VERSION" ] || fail "version is $(pb CFBundleShortVersionString), expected $VERSION"
[ "$(pb CFBundleVersion)" = "$BUILD" ] || fail "build number"
[ "$(pb UIFileSharingEnabled)" = "true" ] || fail "UIFileSharingEnabled"
[ "$(pb CFBundleDisplayName)" = "Kodex" ] || fail "display name is $(pb CFBundleDisplayName), expected Kodex"
pb NSHumanReadableCopyright | grep -q "Made by Atharv" || fail "Info is missing the Made by Atharv credit"
ok "name Kodex, credit: $(pb NSHumanReadableCopyright)"
EXE="$APP/$(pb CFBundleExecutable)"; [ -f "$EXE" ] || fail "executable missing"
lipo -archs "$EXE" | grep -qx 'arm64' || fail "executable is not arm64 only: $(lipo -archs "$EXE")"; ok "executable arm64"
otool -L "$EXE" | grep -q 'Python.framework/Python' || fail "executable does not link Python.framework"; ok "links Python.framework"
otool -l "$EXE" | grep -A2 LC_RPATH | grep -q '@executable_path/Frameworks' || fail "missing @executable_path/Frameworks rpath"; ok "rpath"

# App icon
[ -f "$APP/Assets.car" ] || fail "Assets.car (app icon) missing"; ok "asset catalog"

# Python
PYFW="$APP/Frameworks/Python.framework"
[ -f "$PYFW/Python" ] && [ -f "$PYFW/Info.plist" ] || fail "embedded Python.framework incomplete"
lipo -archs "$PYFW/Python" | grep -qx 'arm64' || fail "Python.framework is not arm64"; ok "Python.framework arm64"
[ -d "$APP/python/lib" ] || fail "python/lib (standard library) missing"
STDLIB=$(ls -d "$APP"/python/lib/python3.* 2>/dev/null | head -n1)
for f in os.py json/__init__.py re/__init__.py; do [ -f "$STDLIB/$f" ] || fail "stdlib file missing: $f"; done
ok "stdlib at ${STDLIB#$APP/}"
[ -f "$APP/app/atharv_runner.py" ] || fail "app/atharv_runner.py missing"; ok "runner module"
# Binary extension modules must live in Frameworks/, not loose in the bundle.
LOOSE=$(find "$APP" -name '*.so' -not -path "$APP/Frameworks/*" | head -5)
[ -z "$LOOSE" ] || fail "loose .so files outside Frameworks/: $LOOSE"; ok "no loose .so files"
NFW=$(find "$APP/Frameworks" -maxdepth 1 -name '*.framework' | wc -l | tr -d ' ')
ok "$NFW embedded frameworks"
for fw in "$APP"/Frameworks/*.framework; do
  [ -f "$fw/Info.plist" ] || fail "framework without Info.plist: $fw"
done; ok "every framework has an Info.plist"

# C/C++ toolchain
T="$APP/Toolchain"
for f in host.html host.js clang/gen/bundle.js; do [ -f "$T/$f" ] || fail "Toolchain/$f missing"; done
WASM=$(find "$T/clang" -name '*.wasm' | wc -l | tr -d ' ')
[ "$WASM" -ge 1 ] || fail "no .wasm files in Toolchain/clang"; ok "toolchain: $WASM wasm module(s)"

echo "--- sizes ---"
du -sh "$APP" "$APP/python" "$APP/Frameworks" "$T" 2>/dev/null
ls -lh "$IPA" | awk '{print "IPA size: " $5}'
[ "$FAILS" -eq 0 ] || { echo "IPA STRUCTURE CHECK FAILED: $FAILS problem(s) above"; exit 1; }
echo "IPA STRUCTURE OK"
