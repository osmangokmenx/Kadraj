#!/usr/bin/env bash
# Collects new strings from the source into the catalog. Translate the ones that have no Turkish yet, then run the tests.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
xcode -configuration Debug -quiet build
find "$DERIVED/Build/Intermediates.noindex/Kadraj.build/Debug/Kadraj.build" -name '*.stringsdata' -print0 |
  xargs -0 xcrun xcstringstool sync App/Resources/Localizable.xcstrings --stringsdata
python3 - <<'PY'
import json
strings = json.load(open("App/Resources/Localizable.xcstrings"))["strings"]
missing = [key for key, entry in strings.items() if "tr" not in entry.get("localizations", {})]
print("\n".join(["Missing Turkish:"] + missing) if missing else "Every string has a Turkish translation.")
PY
