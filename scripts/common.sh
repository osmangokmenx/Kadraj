# Shared by the other scripts. Source it, do not run it.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$(pwd -P)"
# A stale SDKROOT in the shell makes the compiler look for the wrong SDK.
unset SDKROOT
DERIVED="$ROOT/build/DerivedData"
DESTINATION='platform=macOS'

xcode() {
  xcodebuild -project Kadraj.xcodeproj -scheme Kadraj -destination "$DESTINATION" -derivedDataPath "$DERIVED" "$@"
}

need() {
  command -v "$1" >/dev/null || { echo "Missing: $1. $2" >&2; exit 1; }
}
