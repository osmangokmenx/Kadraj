# Contributing

Thank you for helping. Small, focused changes are the easiest to review.

## Set up

1. Install Xcode 26 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen). SwiftLint is optional.
2. Run `scripts/bootstrap.sh`, then open `Kadraj.xcodeproj`.
3. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig` and add your team. Without it macOS forgets the
   Screen Recording permission after every build. Git ignores that file; never commit an identity or team ID.

The project file is generated. Change `project.yml` and run `xcodegen generate` instead of editing it in Xcode.

## Before you open a pull request

- `scripts/test.sh --lint` passes without warnings.
- New behaviour has a test. Logic belongs in `KadrajCore`, where it can be tested without a window.
- New text exists in English and Turkish. `scripts/localize.sh` collects new strings, and tests fail
  if one is missing from the catalog or has no translation.
- A visible change comes with a screenshot. `scripts/screenshots.sh out` renders every screen on an invented desktop, so
  nothing personal ends up in the picture.

## Ground rules

- No analytics or third-party runtime dependencies, and no network access outside `App/Sources/System/Updater.swift`.
- Original work only: no code, artwork or text copied from other products.
- Nothing may leave a window on screen that Escape cannot close.
- Spacing, colour and motion values come from `App/Sources/Design/DesignSystem.swift`.

Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for a map of the code.
