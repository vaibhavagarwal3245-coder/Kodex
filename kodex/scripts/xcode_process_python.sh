#!/bin/bash
# Xcode "Process Python libraries" build phase.
# Installs the Python standard library into the app bundle and converts binary extension modules
# (.so) into individual frameworks, as required on iOS (see docs.python.org/3/using/ios.html).
set -e

UTILS="$PROJECT_DIR/Python.xcframework/build/utils.sh"
[ -f "$UTILS" ] || UTILS="$PROJECT_DIR/Python.xcframework/build/build_utils.sh"
if [ ! -f "$UTILS" ]; then
  echo "error: Python.xcframework build utilities not found. Run scripts/fetch_python.sh first."
  exit 1
fi

# Unsigned CI/IPA builds have no signing identity. Use an ad-hoc identity so the framework
# conversion step can still run; SideStore re-signs every Mach-O in the app anyway.
if [ -z "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
  export EXPANDED_CODE_SIGN_IDENTITY="-"
  export EXPANDED_CODE_SIGN_IDENTITY_NAME="ad-hoc"
fi

# shellcheck disable=SC1090
source "$UTILS"
install_python Python.xcframework app
