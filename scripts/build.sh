#!/usr/bin/env bash
# Builds the app. Usage: scripts/build.sh [Debug|Release]
#
# A Release build looks for updates at the GitHub repository it was built from: the one named in Config/Brand.xcconfig,
# else the one of the running workflow, else the remote "origin". Without any of them it never asks for updates.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
CONFIGURATION="${1:-Release}"
SETTINGS=()
if [[ "$CONFIGURATION" == Release ]] && ! grep -qE '^APP_REPOSITORY_URL = *[^ ]' Config/Brand.xcconfig; then
  if [[ -n "${GITHUB_REPOSITORY:-}" ]]; then
    REPOSITORY="$GITHUB_REPOSITORY"
  else
    REPOSITORY="$(git remote get-url origin 2>/dev/null | sed -nE 's#^(https://([^@/]*@)?github\.com/|git@github\.com:|ssh://git@github\.com/)([^/]+/[^/]+)$#\3#p' || true)"
  fi
  REPOSITORY="${REPOSITORY%.git}"
  if [[ -n "$REPOSITORY" ]]; then SETTINGS+=("APP_REPOSITORY_URL=https://github.com/$REPOSITORY"); fi
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then SETTINGS+=("CURRENT_PROJECT_VERSION=$BUILD_NUMBER"); fi
# A Release runs on Apple silicon and Intel. Some versions of Xcode build only for the Mac at hand unless told otherwise.
if [[ "$CONFIGURATION" == Release ]]; then
  DESTINATION='generic/platform=macOS'
  SETTINGS+=("ARCHS=arm64 x86_64" "ONLY_ACTIVE_ARCH=NO")
fi
xcode -configuration "$CONFIGURATION" -quiet ${SETTINGS[@]+"${SETTINGS[@]}"} build
mkdir -p build
rm -rf "build/Kadraj.app"
ditto "$DERIVED/Build/Products/$CONFIGURATION/Kadraj.app" "build/Kadraj.app"
# A second copy with the same identity could be opened by macOS in place of the finished one.
if [[ "$CONFIGURATION" == Release ]]; then rm -rf "$DERIVED/Build/Products/Release/Kadraj.app"; fi
echo "build/Kadraj.app"
