<p align="center"><img src="docs/images/icon.png" width="128" alt="Kadraj icon"></p>

<h1 align="center">Kadraj</h1>

<p align="center">Screenshots, screen recordings and measurements for the Mac.<br>Native, small, free, and your captures never leave your Mac.</p>

<p align="center"><a href="../../releases/latest"><b>Download for macOS</b></a> · <a href="README.tr.md">Türkçe</a> · <a href="CHANGELOG.md">What’s new</a></p>

![Annotating a screenshot](docs/images/editor.png)

## Install

1. Download `Kadraj-….dmg` from the [latest release](../../releases/latest), open it and drag Kadraj to Applications.
2. Open Kadraj. If macOS refuses, choose **System Settings → Privacy & Security → Open Anyway**. This happens once, when a
   release is not notarised by Apple.
3. Allow Screen Recording when the introduction asks for it, and choose whether Kadraj opens at login.

Kadraj then lives in the menu bar. It needs macOS 15 or newer. The app contains code for Apple silicon and Intel; it has been
tested on Apple silicon.

## What it does

**Capture.** An area, a window with real transparency, one or all screens, a page that scrolls, the same area again, or with
a timer. The screen freezes while you choose. One bar reaches every mode.

**After capture.** The picture stays as a small card that never takes the focus. Point at it to copy, save, edit or pin it,
or drag it into another app. The history finds earlier captures, also by the text in them.

**Annotate.** Arrows, shapes, text, numbered steps, highlighter, spotlight, blur, pixelate and solid redaction. Exports never
contain what was covered. Backgrounds, crops, several pictures in one, and `.kadraj` projects that stay editable.

**Record.** MP4 or GIF at full Retina resolution, up to 120 frames per second, with the Mac’s sound, a microphone, a camera, a
smooth pointer, click effects, shown keys and a background. The file is ready when you stop.

**Edit video.** Trim, split, change speed and volume, add smooth zooms, crop and export. The original is never touched.

**Measure.** Point at anything to see how wide the space is, click again for the height, or drag over an area.

**Read.** Copy text, QR codes and colours from the screen.

| | |
|---|---|
| ![Capture bar](docs/images/overlay.png) | ![Recording options](docs/images/record.png) |
| ![Video editor](docs/images/video.png) | ![Measuring](docs/images/measure.png) |
| ![Backgrounds](docs/images/background.png) | ![History](docs/images/history.png) |

The pictures show invented content. [docs/FEATURES.md](docs/FEATURES.md) lists every feature and how it was checked.

## Shortcuts

Every shortcut can be changed in Settings.

| | |
|---|---|
| ⌃⇧1 | All-in-one |
| ⌃⇧2 / ⌃⇧3 / ⌃⇧4 | Area / window / screen |
| ⌃⇧5, ⌃⇧P, ⌃⇧. | Start, pause, stop recording |
| ⌃⇧6 | Scrolling capture |
| ⌃⇧7 | Recognise text |
| ⌃⇧8 | Measure |
| ⌃⇧H | History |

While choosing an area: Space moves it, Shift locks a direction, Option grows it from the centre, arrows move by one pixel,
Escape cancels. In the video editor: Space plays, S splits, Z zooms, C crops, M mutes, I and O remove everything before or
after the playhead.

## Privacy

There is no account, analytics or telemetry, and captures are never uploaded. The only network connection is the update check:
once a day Kadraj asks GitHub for the newest release, and it downloads one only when you press Update. The request says
nothing about you or your Mac beyond what every web request does. You can turn it off in the introduction or under
Settings → About. All of it is in one file:

```sh
grep -rlE "URLSession|NWConnection|CFSocket" App/Sources Packages/KadrajCore/Sources   # App/Sources/System/Updater.swift
```

Captures stay in `~/Library/Application Support/Kadraj` and the folder you save to. The history can be limited or turned off.
Keys are read only while a recording shows them, and never while a password field is active.

| Permission | For | When it asks |
|---|---|---|
| Screen Recording | Every capture and recording | In the introduction |
| Microphone, Camera | Recording with them | When you turn them on |
| Accessibility | Automatic scrolling in a scrolling capture | When you use it |
| Input Monitoring | Showing pressed keys in a recording | When you turn it on |

Everything except Screen Recording is optional.

## Questions

**The icon is not in the menu bar.** On a full menu bar macOS hides icons behind the notch. Open Kadraj again from
Applications and choose Settings → General → Bring It Back. Hold ⌘ and drag the icon to move it.

**macOS asks for Screen Recording again after an update, or captures stay empty.** macOS ties the permission to the signature
of the app. Remove Kadraj from the list under Privacy & Security → Screen & System Audio Recording and allow it again.

**Remove it completely.** Turn off Open at login, quit, move the app to the Trash and delete
`~/Library/Application Support/Kadraj`.

## Automation

The Shortcuts app has actions for capturing, recording and the history. Links work everywhere:

```
kadraj://capture/area?delay=3&action=copy
kadraj://capture/{area,window,screen,all-screens,all-in-one,scrolling,text,color,measure,repeat}
kadraj://record/{start,stop,pause,resume}
kadraj://open/{history,settings,clipboard}
```

A link can only start what the menu can. None takes a path or deletes anything.

## Limits

- No WebP export, because macOS cannot write it.
- Blur and pixelate are irreversible in exports, but a solid cover is the safest choice for secrets.
- A scrolling capture needs content that moves as a whole; pages with animations may need a second try.

## Build it yourself

You need Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
scripts/bootstrap.sh       # checks the tools and creates the Xcode project
scripts/build.sh           # build/Kadraj.app
scripts/test.sh --lint     # tests, SwiftLint and missing translations
scripts/package.sh         # DMG and ZIP
```

[CONTRIBUTING.md](CONTRIBUTING.md) explains the setup, [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) the code,
[docs/RELEASING.md](docs/RELEASING.md) how a version is published and [docs/ROADMAP.md](docs/ROADMAP.md) what is planned.
Security problems go through [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). There are no third-party dependencies.
