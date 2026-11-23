# Snap - Development Guide

## Project
Native macOS screenshot tool (Swift/AppKit, macOS 13+). See PRD.md for full spec.

## Commit Policy
- Make atomic, frequent commits after each meaningful unit of work
- Each commit should be self-contained and leave the project in a buildable state
- Prefer small, focused commits over large ones

## Build and test

Use Xcode 26.6 and XcodeGen 2.48.0. Regenerate from `project.yml` after changing targets or source membership, and commit the generated project with the change.

```bash
xcodegen generate
xcodebuild -project Snap.xcodeproj -scheme Snap -configuration Debug build
xcodebuild -project Snap.xcodeproj -scheme Snap -configuration Debug -destination 'platform=macOS' test
```

## Architecture

- `CaptureEngine` owns selection and capture through the last scrolling frame. `ScreenCapture` wraps ScreenCaptureKit.
- `AnnotationView` translates mouse locations into top-left image pixels. `AnnotationManager` draws annotations and flattens approved edits using Core Graphics and Core Image.
- `AppDelegate` routes captures to independent editors, the HUD, OCR or QR recognition. `OutputManager` handles export and the last-capture cache. `CaptureHistoryStore` owns the opt-in PNG history.
- Preferences use UserDefaults. The Swift 6 AppKit application targets macOS 13 and ships without external runtime dependencies.
