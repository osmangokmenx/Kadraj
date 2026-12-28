#!/usr/bin/env bash
# Renders every screen on an invented desktop. Usage: scripts/screenshots.sh <folder> [en|tr] [scene]
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
FOLDER="${1:?folder missing}"
LANGUAGE="${2:-en}"
xcode -configuration Debug -quiet build
SUPPORT="$(mktemp -d)"
trap 'rm -rf "$SUPPORT"' EXIT
"$DERIVED/Build/Products/Debug/Kadraj.app/Contents/MacOS/Kadraj" --demo "$FOLDER" ${3:+--only "$3"} \
  -AppleLanguages "($LANGUAGE)" -AppleLocale "$([[ $LANGUAGE == tr ]] && echo tr_TR || echo en_US)" -SupportFolder "$SUPPORT" -SettingsSuite io.github.kadraj.demo
