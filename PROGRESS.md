# Snap — Implementation Progress

Updated November 23, 2026

## Status

All three planned milestones are implemented. The app targets macOS 13+ with Swift 6, complete concurrency checking, and Hardened Runtime.

| Milestone | Status | Delivered |
|---|---|---|
| M1 — Core capture | Complete | Area/full-screen capture, per-display overlays, selection editing, clipboard and file output, preferences |
| M2 — Annotation | Complete | Editable annotation tools, style controls, native-resolution compositing, undo/redo, Retina-aware editor |
| M3 — Polish | Complete | JPEG, print, reverse-search handoff, share sheet, OCR, delayed capture, permission recovery, launch at login |

## Current capabilities

### Capture

- Customizable global shortcuts default to ⌘⇧⌥4 for area capture and ⌘⇧⌥3 for full screen.
- Area selections can be drawn, moved, resized, nudged, and constrained to a
  square. All displays receive an overlay; capture is performed on the display
  where the selection starts.
- Window, full-screen, delayed, repeat-area, scrolling, OCR, and QR capture modes. Scrolling can be stopped from the menu bar.
- Screen Recording and Accessibility permission prompting and recovery.
- ScreenCaptureKit one-shot capture on macOS 14+, with a timeout-protected
  stream fallback on macOS 13.
- Display-native color-space capture and optional cursor inclusion.

### Annotation

- Line, arrow, freehand, rectangle, ellipse, text, pixelate, solid redaction, and numbered step
  badge tools.
- Color, stroke-width, and font-size controls remembered between captures.
- Shift-constrained geometry, delete-last, and full undo/redo.
- Native-resolution output with point-correct Retina text. Oversized captures
  zoom to fit so both toolbars remain reachable.

### Output and preferences

- PNG/JPEG/HEIC saves, configurable JPEG quality and save directory, Save As, and
  optional 1× Retina downscaling.
- PNG and TIFF clipboard representations.
- Native print and share sheets; reverse image search copies the image and opens
  Google Images for the user to paste.
- Optional automatic copy/save, editor opening, notifications, cursor capture,
  and launch at login.
- Optional review before output defers automatic copy, save, and local history until the edited screenshot is approved.
- A post-capture HUD keeps Copy, Save, and Annotate reachable by default.

## Quality gates

The shared Snap scheme runs unit, integration, pixel-rendering, and AppKit UI tests. CI records the test count and line coverage in its result bundle and enforces a 40% production line-coverage floor.

```bash
xcodegen generate
xcodebuild -scheme Snap -configuration Debug clean build
xcodebuild -scheme Snap -configuration Release -destination 'platform=macOS' analyze
xcodebuild -scheme Snap -configuration Debug -destination 'platform=macOS' test
```
