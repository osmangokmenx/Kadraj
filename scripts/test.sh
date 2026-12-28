#!/usr/bin/env bash
# Runs every test. Usage: scripts/test.sh [--lint] [--thread | --address]
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
EXTRA=()
CHECK_STRINGS=0
for argument in "$@"; do
  case "$argument" in
    --lint) need swiftlint "Install it with: brew install swiftlint"; swiftlint lint --strict --quiet; CHECK_STRINGS=1 ;;
    --thread) EXTRA+=(-enableThreadSanitizer YES); DERIVED="$ROOT/build/DerivedData-sanitizer" ;;
    --address) EXTRA+=(-enableAddressSanitizer YES); DERIVED="$ROOT/build/DerivedData-sanitizer" ;;
    *) echo "Unknown option: $argument" >&2; exit 2 ;;
  esac
done
# xcodebuild hands variables with this prefix to the tests.
if [[ -n "${CI:-}" ]]; then export TEST_RUNNER_CI="$CI"; fi
xcode ${EXTRA[@]+"${EXTRA[@]}"} test
if [ "$CHECK_STRINGS" = 1 ]; then
  # A text that is only in the code would silently appear in English. The catalog has to know every one of them.
  COPY="$(mktemp -d)/Localizable.xcstrings"
  cp App/Resources/Localizable.xcstrings "$COPY"
  find "$DERIVED" -path "*Debug*" -name "*.stringsdata" -print0 | xargs -0 xcrun xcstringstool sync "$COPY" --stringsdata
  python3 - "$COPY" <<'PYTHON'
import json, sys
strings = json.load(open(sys.argv[1]))["strings"]
missing = [key for key, entry in strings.items() if entry.get("shouldTranslate", True) and "tr" not in entry.get("localizations", {})]
if missing:
    sys.exit("Not translated yet, run scripts/localize.sh: " + ", ".join(sorted(missing)))
print("Every text is translated.")
PYTHON
fi
