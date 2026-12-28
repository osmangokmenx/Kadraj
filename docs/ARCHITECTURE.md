# Architecture

Kadraj is a menu bar app split into two parts.

```
Packages/KadrajCore   Everything that can be tested without a window or a permission
App/Sources           Windows, panels, system services and the wiring between them
```

## KadrajCore

| Folder | Responsibility |
| --- | --- |
| `Geometry` | Display layout and coordinate conversion, the area-selection state machine, aspect ratios, alignment snapping |
| `Annotation` | The document value type, items, hit testing, undo history, stroke smoothing |
| `Rendering` | One renderer used by both the editor canvas and every exporter; pixel effects; generated backgrounds |
| `Project` | The versioned `.kadraj` package |
| `Export` | PNG/JPEG/HEIC/TIFF encoding, DPI and colour profiles, filename templates |
| `Stitching` | Scrolling-capture matcher and the file-backed strip store |
| `Recognition` | Text and barcode recognition through Vision |
| `History` | SQLite index and retention rules |
| `Settings` | Codable settings, migration, shortcuts and conflict detection |
| `Automation` | `kadraj://` parsing |
| `Measuring` | Edge detection in a frozen picture, measurements, label placement and drawing |
| `Editing` | Edit list, time mapping, zooms, the composition shared by preview and export, video projects, waveform |
| `Updates` | Version comparison and reading a GitHub release |
| `Recording` | Pause timeline, pointer smoothing, frame compositor, audio mixer, movie writer, GIF encoder, recovery |

The package has no user-facing strings. Errors are typed enums that the app turns into localised messages.

## Coordinate spaces

1. **AppKit global**: points, origin bottom-left of the primary display. Used by windows.
2. **CG global**: points, origin top-left of the primary display. Used by window lists and ScreenCaptureKit.
3. **Display local**: points, origin top-left of one display. Used by the selection overlay.
4. **Document**: *pixels* of the base image, origin top-left. Used by annotations and rendering.

`DisplayLayout` is the only place that converts between the first three.

## Capture flow

A shortcut shows prewarmed overlay windows immediately. A snapshot of every display (without Kadraj's own panels)
is requested at the same time and slides in underneath the dimming layers when it arrives, which freezes the picture
without delaying the overlay. Confirming a selection crops that snapshot, or takes a fresh capture when freezing is off.

`ScreenCapturing` is the protocol in front of ScreenCaptureKit; tests and the snapshot mode use a synthetic provider.

## Editor

`AnnotationDocument` is a value type, so undo is a stack of values and image pixels are shared by reference through
`ImageStore`. The canvas gives every item its own Core Animation layer: moving an item only changes a layer position,
and resizing redraws a single layer. Export runs the same drawing code at full resolution.

Pixelate and blur replace pixels with values computed from a coarse, quantised grid, so the original cannot be
recovered by inverting a filter. A solid redaction carries no information at all and is the safest choice.

## Recording

```
SCStream video ──► latest frame ─┐
Pointer + clicks ► PointerTrack ─┤   fixed-rate
Keystrokes ──────► KeyTrack ─────┼─► frame clock ─► FrameCompositor (Metal) ─► MovieWriter ─► fragmented .mov
Webcam ──────────► latest frame ─┘   (look-ahead)                                 ▲
SCStream audio ─┐                                                                 │
Microphone ─────┴─► AudioMixer (48 kHz stereo timeline, soft limiter) ────────────┘
```

All timestamps are host time. `PauseTimeline` removes pauses. The frame clock renders a fixed distance behind real
time so the pointer smoother can look ahead; the audio carries its own timestamps, so the delay never affects sync.
Ticks where nothing changed are not encoded again, and the previous frame simply lasts longer.

Pointer, clicks, framing, keys, camera, sound and format are chosen before recording and rendered live, so a finished file
exists the moment recording stops. Editing is optional and starts from that file.

The working file is a fragmented movie, so a crash or a full disk leaves a playable file. It is remuxed to MP4 without
re-encoding when recording stops, and leftovers are offered for recovery on the next launch.

### Keystroke privacy

Key presses are read only while a recording with keystroke display runs, and never while macOS reports secure input
(password fields). They are drawn into the picture. The labels that were shown are also written to
the recording document when both keystroke display and "Keep recordings editable" were on for that recording, and dropped
otherwise. Nothing else in the app reads the keyboard; shortcuts are registered with the system, which only reports the
registered combination.

### Recordings that stay editable

With "Keep recordings editable" the engine gets a `RecordingPackageWriter` as a second output (`RecordingSink`): the plain
screen, the camera, each sound source and a `RecordingDocument` with pointer, clicks, keys and style. The finished video
goes to the history as always and the package beside it, in `History/Editing/<id>`. It is off by default because it more
than doubles the space a recording takes; [FEATURES.md](FEATURES.md) has the measurements.

## Video editor

```
finished MP4/MOV ─┐                      ┌─► PreviewPlayer (AVPlayer)
                  ├─► VideoSource ─► EditComposition
layered package ──┘   RecordingDocument  └─► VideoExporter ─► MovieWriter / GIFConverter
```

- `VideoSource` opens either kind and presents it the same way. Without layers there is nothing to restyle, so the
  inspector leaves the pointer controls out and says why.
- `EditList` holds sections in source order, each with speed and volume, plus zooms and the crop. Zooms are anchored in
  *source* time: cutting something out before a zoom does not move it to other content.
- `EditComposition` turns a document into an `AVComposition`, a custom video compositor and an audio mix. Preview and
  export use the same object, which is why they show the same picture. `testPreviewAndExportShowTheSameFrames` and
  `testExportMatchesThePreview` compare them.
- `PreviewPlayer` has two players. A changed cut loads in the hidden one and takes over once its first picture is ready;
  a changed look only swaps the drawing and playback goes on.
- `VideoEditorModel` keeps documents on the same `UndoHistory` as the picture editor and saves them by itself through
  `VideoProjectStore`. The video file is only ever read.
- The timeline is made of layers. Pictures belong to fixed moments of the source, so trimming uncovers them.

`RecordingDocument` is versioned, and fields written by a newer version survive editing (`testUnknownFieldsSurviveEditing`).

## Measuring

`EdgeDetector` works on one frozen bitmap per display, off the main thread, and only the newest pointer position is
answered (`LatestWorker`). `MeasureLabels` places the numbers for both the screen and the captured picture: it tries several
places around each measurement and avoids other labels, the toolbar and busy parts of the picture.

## Updates

`Updater` asks GitHub for the latest release once a day at most and is the only code that uses the network. The address of the
repository is put into Release builds by `scripts/build.sh`; other builds have none and never ask. `AppInstaller` unpacks and
checks a download next to the installed app, and `AppRestart` replaces and reopens the app as the very last step of quitting,
so open work is asked about first. [RELEASING.md](RELEASING.md) has the rules.

## Concurrency

The app target is main-actor isolated by default. Pixel work, encoding, Vision and disk access run on actors or serial
queues, and the types that cross those boundaries are either value types or guarded by a lock or queue.
