# Feature status

What was checked, and how. "Live" means with the real screen, microphone or camera of a Mac. The build machine had not granted Screen Recording access to Kadraj, so everything that reads the real screen was tested with an invented desktop, synthetic frames and synthetic sound instead.

- **Verified**: covered by automated tests or exercised in the running app, with the result looked at.
- **Not verified live**: implemented, and tested with synthetic input. The step that talks to the real screen, device or permission still needs a try on a Mac.
- **Missing**: not there.

| # | Feature | Status | How it was checked |
|---|---|---|---|
| 1 | Area capture: frozen screen, crosshair, optional magnifier, live size, Space, Shift, Option, arrows, Escape, several displays | Not verified live | Selection geometry and mixed display scales in tests, overlay rendered and inspected |
| 2 | Window capture with real transparency, shadow, backdrops and padding; one or all displays | Not verified live | Composition and alpha in tests, window picker inspected |
| 3 | Repeat last area, timer with cancellable countdown | Not verified live | Flow tests with the invented desktop |
| 4 | All-in-one: handles, exact size, ratios, toolbar fixed at the bottom, every mode | Not verified live | Flow tests, toolbar inspected in both languages |
| 5 | Scrolling capture, down and sideways, live preview, auto-scroll | Not verified live | Stitching tests with pixel-exact results; auto-scroll needs Accessibility access |
| 6 | Text and code recognition to the clipboard | Not verified live | Recognition runs on synthetic pictures in tests |
| 7 | Colour picker in HEX, RGB and HSL | Not verified live | Conversions and overlay |
| 8 | Hide desktop icons and widgets in captures only | Not verified live | Uses a capture filter; Finder is never touched |
| 9 | Floating cards | Verified | Tests and inspection |
| 10 | Pins | Verified | Tests and inspection |
| 11 | History with search, filters, limits and an off switch | Verified | Store tests and inspection |
| 12 | Annotation tools, irreversible redaction | Verified | Tests, including that covered pixels are gone from every export |
| 13 | Editing objects, undo, shortcuts, presets, zoom, combining images | Verified | Tests and inspection |
| 14 | Backgrounds | Verified | Render tests and inspection |
| 15 | `.kadraj` projects; PNG, JPEG, HEIC and TIFF export | Verified | Round trips, versions, metadata. WebP is not offered: macOS cannot write it |
| 16 | Recording to MP4 and GIF, pause, start over, stop, discard, countdown | Not verified live | Complete recordings from synthetic frames, decoded and compared |
| 17 | System sound, microphone, level, mix or separate tracks | Not verified live | Synchronisation measured in written files, including pauses and device changes |
| 18 | Click effects, keystrokes, camera | Not verified live | Compositor tests and inspected frames; never tried with a real camera or keyboard monitor |
| 19 | Video editor: trim, split, speed, volume, zooms, crop, background, restyling of editable recordings, export | Verified | Tests with synthetic recordings: every edit, undo, saving, cancelling, a full disk, and preview against exported file. All states inspected. Only the recordings it opens were never made from a real screen |
| 20 | Menu bar app, shortcuts, login item, links, App Intents, Services | Not verified live | Link parsing, shortcut conflicts and flows in tests |
| 21 | Settings, onboarding, permissions | Verified | Tests, every page inspected. Granting a permission was not tried |
| 22 | English and Turkish | Verified | A test fails on any missing translation or hard-coded text |
| 23 | Captures stay on the Mac | Verified | The only networking code is the update check in `App/Sources/System/Updater.swift` |
| 24 | Pixel measuring | Not verified live | Edge detection, snapping, units, direction, magnifier, keeping, copying and capturing are tested on the synthetic desktop and reviewed in both languages and themes |
| 25 | Update check, download, verification and replacement | Not verified live | Tests with invented answers and small signed apps, including wrong checksums, other signers and changed files. No release existed yet to update from |

## Measurements

28 December 2026, macOS 26.5, Apple silicon, Xcode 26.4.1. 190 core tests and 74 app tests pass. The version before
the last interface fixes also passed under Address Sanitizer, and without a data race under Thread Sanitizer. No build warnings, SwiftLint strict without findings.

**Recording.** `scripts/benchmark.sh --seconds 10`: synthetic frames that change every time, both sound sources, HEVC.
Capturing the real screen adds the work macOS does for ScreenCaptureKit, which is not part of these numbers.

| | Frames | Dropped | Frame time median / 95 % / 99 % / worst | CPU, one core = 100 % |
|---|---|---|---|---|
| 3024 × 1964, 60 fps | 600 of 600 | 0 | 3.21 / 4.01 / 4.86 / 10.11 ms | 22 % |
| With a background, 3184 × 2124, 60 fps | 600 of 600 | 0 | 4.06 / 4.70 / 5.71 / 9.70 ms | 23 % |
| Kept editable, 60 fps | 600 of 600 | 0 | 2.09 / 2.75 / 3.33 / 5.52 ms | 30 % |
| 3024 × 1964, 120 fps | 1200 of 1200 | 0 | 1.95 / 2.12 / 2.34 / 5.72 ms | 29 % |

Peak memory was 992 MB at 60 fps, 543 MB of which are the prepared test frames.

**Keep recordings editable** costs 141 MB more per minute in this test, more than doubling the space, and about 8 % of one
core. That is why it is off by default: most recordings are never restyled, and cutting, zooming, cropping and backgrounds
work without it.

**Video editor**, with a 3024 × 1964 layered recording cut into nine sections: a new picture while scrubbing took 6.5 ms in
the median and 9.2 ms for 95 %, and all 180 pointer moves got one. Redrawing the timeline took 1.7 ms, 2.2 ms for 95 %.

**Measuring.** Finding the edges takes 0.05 ms off the main thread; a pointer move costs the main thread 1.0 ms in the
median and 1.9 ms for 99 %.

**Idle**, release build: 22 MB of memory and 0.06 s of CPU time in one minute.
