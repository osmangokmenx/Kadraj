#!/usr/bin/env bash
# Builds the Release app and packs it: a DMG for people and a ZIP for the update inside the app.
#
# Without variables the result is for this Mac only. To distribute it, set:
#   SIGN_IDENTITY   "Developer ID Application: …", or the certificate from scripts/make-certificate.sh
#   NOTARY_PROFILE  name of a profile made with: xcrun notarytool store-credentials
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
if [[ -n "${NOTARY_PROFILE:-}" && -z "${SIGN_IDENTITY:-}" ]]; then
  echo "NOTARY_PROFILE needs SIGN_IDENTITY as well." >&2
  exit 1
fi
scripts/build.sh Release
APP="build/Kadraj.app"
lipo "$APP/Contents/MacOS/Kadraj" -verify_arch arm64 x86_64 || { echo "The app is not built for both Apple silicon and Intel." >&2; exit 1; }
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  # Only Apple's own certificates need a timestamp.
  TIMESTAMP=--timestamp=none
  if [[ -n "${NOTARY_PROFILE:-}" || "$SIGN_IDENTITY" == "Developer ID"* ]]; then TIMESTAMP=--timestamp; fi
  codesign --force --options runtime "$TIMESTAMP" --entitlements App/Kadraj.entitlements --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --strict --deep "$APP"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="build/Kadraj-$VERSION.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Kadraj.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
# The look of the window. It finds its background, App/Resources/InstallerBackground.jpg, through the name of the volume, so
# that name has to stay the same.
cp Config/DiskImage.DS_Store "$STAGE/.DS_Store"
hdiutil create -quiet -volname Kadraj -srcfolder "$STAGE" -format ULFO -fs APFS "$DMG"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then codesign "$TIMESTAMP" --sign "$SIGN_IDENTITY" "$DMG"; fi
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  # The ticket covers the app inside as well.
  xcrun stapler staple "$APP"
fi
ZIP="build/Kadraj-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
hdiutil verify -quiet "$DMG"
echo "$DMG"
echo "$ZIP"
