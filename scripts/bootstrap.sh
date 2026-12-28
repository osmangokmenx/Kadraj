#!/usr/bin/env bash
# Checks the tools and creates the Xcode project from project.yml.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
need xcodebuild "Install Xcode 26 or newer."
need xcodegen "Install it with: brew install xcodegen"
command -v swiftlint >/dev/null || echo "Optional: brew install swiftlint (used by scripts/test.sh --lint)"
if [[ ! -f Config/Local.xcconfig ]]; then
  echo "No Config/Local.xcconfig. Builds are signed ad hoc; macOS then asks for Screen Recording again after every build."
  echo "Copy Config/Local.example.xcconfig and add your team to avoid that."
fi
xcodegen generate
