import XCTest
@testable import Snap

final class AnnotationRenderingTests: XCTestCase {
    private func whiteImage(width: Int, height: Int) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    private func stripedImage(width: Int, height: Int) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        for y in 0..<height {
            let fraction = CGFloat(y) / CGFloat(max(height - 1, 1))
            ctx.setFillColor(CGColor(red: fraction, green: 0.25, blue: 1 - fraction, alpha: 1))
            ctx.fill(CGRect(x: 0, y: y, width: width, height: 1))
        }
        return ctx.makeImage()!
    }

    /// (r,g,b,a) 0–255 at image pixel (x, y) in top-left-origin coordinates.
    private func pixel(_ image: CGImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
        let width = image.width
        let height = image.height
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let offset = y * ctx.bytesPerRow + x * 4
        return (data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
    }

    func testStepBadgeFillsColorAndLeavesBackground() {
        let source = whiteImage(width: 100, height: 100)
        let manager = AnnotationManager()
        manager.add(Annotation(type: .stepBadge, badgeNumber: 1, center: NSPoint(x: 50, y: 50), diameter: 40, color: .red))
        let output = manager.composite(onto: source)!

        // Inside the badge ring (left of the centered digit) is the badge color.
        let fill = pixel(output, x: 35, y: 50)
        XCTAssertGreaterThan(fill.0, 180, "red channel")
        XCTAssertLessThan(fill.1, 90, "green channel")
        XCTAssertLessThan(fill.2, 90, "blue channel")

        // A corner well outside the badge stays white (compositing didn't smear).
        let corner = pixel(output, x: 5, y: 5)
        XCTAssertGreaterThan(corner.0, 230)
        XCTAssertGreaterThan(corner.1, 230)
        XCTAssertGreaterThan(corner.2, 230)
    }

    @MainActor
    func testEditorShowsTheSameTopAndBottomAsTheCapture() throws {
        let source = stripedImage(width: 40, height: 40)
        let view = AnnotationView(image: source)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let preview = try XCTUnwrap(rep.cgImage)
        XCTAssertGreaterThan(pixel(preview, x: 10, y: 2).0, 200)
        XCTAssertGreaterThan(pixel(preview, x: 10, y: preview.height - 3).2, 200)
    }

    func testBlurSamplesTheSelectedRowsAndPreservesOverlappingRedactions() throws {
        let source = stripedImage(width: 100, height: 100)
        let manager = AnnotationManager()
        manager.add(Annotation(type: .redact, rect: CGRect(x: 10, y: 10, width: 30, height: 20), color: .red))
        manager.add(Annotation(type: .blur, rect: CGRect(x: 10, y: 5, width: 80, height: 30), color: .red))
        let output = try XCTUnwrap(manager.composite(onto: source))
        let masked = pixel(output, x: 20, y: 20)
        XCTAssertEqual([masked.0, masked.1, masked.2, masked.3], [0, 0, 0, 255])
        let upper = pixel(output, x: 70, y: 12)
        XCTAssertGreaterThan(upper.0, upper.2)
        XCTAssertEqual(upper.3, 255)
    }

    func testFailedAnnotationOrCropDoesNotExportOriginal() {
        let source = whiteImage(width: 40, height: 40)
        let manager = AnnotationManager()
        XCTAssertNil(manager.composite(onto: source, croppedTo: CGRect(x: 100, y: 100, width: 10, height: 10)))
        manager.add(Annotation(type: .line, rect: .zero, color: .black))
        XCTAssertNil(manager.composite(onto: source))
    }

    @MainActor
    private func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint, in window: AnnotationWindow) throws -> NSEvent {
        let canvas = window.annotationView
        let location = canvas.convert(CGPoint(x: point.x, y: canvas.bounds.height - point.y), to: nil)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 1))
    }

    @MainActor
    func testOutputWaitsForRedactionAndCropToBeCommitted() throws {
        let window = AnnotationWindow(image: whiteImage(width: 80, height: 60),
                                      captureScaleFactor: 1, displayScaleFactor: 1, origin: .zero)
        defer { window.close() }
        let canvas = window.annotationView
        let start = CGPoint(x: 10, y: 10)
        let end = CGPoint(x: 60, y: 40)
        canvas.currentTool = .redact
        canvas.mouseDown(with: try mouseEvent(.leftMouseDown, at: start, in: window))
        canvas.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: end, in: window))
        XCTAssertNil(window.outputImage())
        canvas.mouseUp(with: try mouseEvent(.leftMouseUp, at: end, in: window))
        let masked = pixel(try XCTUnwrap(window.outputImage()), x: 25, y: 25)
        XCTAssertEqual([masked.0, masked.1, masked.2, masked.3], [0, 0, 0, 255])

        window.actionToolbar.onCrop?()
        canvas.mouseDown(with: try mouseEvent(.leftMouseDown, at: start, in: window))
        canvas.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: end, in: window))
        XCTAssertNil(window.outputImage())
        canvas.mouseUp(with: try mouseEvent(.leftMouseUp, at: end, in: window))
        let cropped = try XCTUnwrap(window.outputImage())
        XCTAssertEqual(cropped.width, 50)
        XCTAssertEqual(cropped.height, 30)
    }

    @MainActor
    func testCopyShortcutTargetsCaptionSelectionWhileEditing() throws {
        final class FieldEditor: NSTextView {
            var copied: String?
            override func copy(_ sender: Any?) {
                copied = (string as NSString).substring(with: selectedRange())
            }
        }
        @MainActor
        final class Delegate: NSObject, NSWindowDelegate {
            let editor = FieldEditor()
            func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
                editor.isFieldEditor = true
                return editor
            }
        }
        let window = AnnotationWindow(image: whiteImage(width: 300, height: 100),
                                      captureScaleFactor: 1, displayScaleFactor: 1, origin: .zero)
        let delegate = Delegate()
        window.delegate = delegate
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        var imageCopies = 0
        window.onCopy = { imageCopies += 1 }
        let canvas = window.annotationView
        canvas.currentTool = .text
        canvas.mouseDown(with: try mouseEvent(.leftMouseDown, at: CGPoint(x: 10, y: 10), in: window))
        let editor = try XCTUnwrap(window.firstResponder as? FieldEditor)
        XCTAssertTrue(editor === delegate.editor)
        editor.string = "Selected text"
        editor.setSelectedRange(NSRange(location: 0, length: 8))
        let copy = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "c",
            charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
        XCTAssertTrue(window.performKeyEquivalent(with: copy))
        XCTAssertEqual(editor.copied, "Selected")
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(imageCopies, 0)
        canvas.commitActiveText()
        XCTAssertTrue(window.performKeyEquivalent(with: copy))
        XCTAssertEqual(imageCopies, 1)
    }

    @MainActor
    func testShiftCommandZRestoresUndoneAnnotation() throws {
        let canvas = AnnotationView(image: whiteImage(width: 80, height: 60))
        let annotation = Annotation(type: .redact, rect: canvas.bounds, color: .white)
        canvas.annotationManager.add(annotation)
        func sendZ(_ character: String, flags: NSEvent.ModifierFlags) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: 6))
            canvas.keyDown(with: event)
        }
        try sendZ("z", flags: .command)
        XCTAssertTrue(canvas.annotationManager.annotations.isEmpty)
        try sendZ("Z", flags: [.command, .shift])
        XCTAssertEqual(canvas.annotationManager.annotations.first?.id, annotation.id)
    }

    @MainActor
    func testCropAndClearCropUndoWithoutRemovingEarlierRedaction() throws {
        let window = AnnotationWindow(image: whiteImage(width: 80, height: 60),
                                      captureScaleFactor: 1, displayScaleFactor: 1, origin: .zero)
        defer { window.close() }
        let canvas = window.annotationView
        let redaction = Annotation(type: .redact, rect: CGRect(x: 12, y: 12, width: 20, height: 15), color: .white)
        canvas.annotationManager.add(redaction)
        let crop = CGRect(x: 5, y: 10, width: 50, height: 30)
        let end = CGPoint(x: crop.maxX, y: crop.maxY)
        window.actionToolbar.onCrop?()
        canvas.mouseDown(with: try mouseEvent(.leftMouseDown, at: crop.origin, in: window))
        canvas.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: end, in: window))
        canvas.mouseUp(with: try mouseEvent(.leftMouseUp, at: end, in: window))
        XCTAssertEqual(canvas.cropRect, crop)

        window.editingToolbar.onUndo?()
        XCTAssertNil(canvas.cropRect)
        XCTAssertEqual(canvas.annotationManager.annotations.first?.id, redaction.id)
        window.editingToolbar.onRedo?()
        XCTAssertEqual(canvas.cropRect, crop)
        window.actionToolbar.onClearCrop?()
        XCTAssertNil(canvas.cropRect)
        window.editingToolbar.onUndo?()
        XCTAssertEqual(canvas.cropRect, crop)
        window.editingToolbar.onRedo?()
        XCTAssertNil(canvas.cropRect)
        let masked = pixel(try XCTUnwrap(window.outputImage()), x: 20, y: 20)
        XCTAssertEqual([masked.0, masked.1, masked.2, masked.3], [0, 0, 0, 255])
    }

    @MainActor
    func testEditorRedactBlurCropAndSaveMatchesPreview() throws {
        let width = 180, height = 120
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 60, width: width, height: 60))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 14),
                                                     .foregroundColor: NSColor.white]
        ("PRIVATE" as NSString).draw(at: CGPoint(x: 12, y: 87), withAttributes: attrs)
        ("PIXELATE" as NSString).draw(at: CGPoint(x: 90, y: 87), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        let source = try XCTUnwrap(ctx.makeImage())
        let delegate = AppDelegate()
        let window = try XCTUnwrap(delegate.showAnnotationWindow(image: source, scaleFactor: 1))
        defer { window.onClose?() }
        let canvas = window.annotationView
        func drag(from start: CGPoint, to end: CGPoint) throws {
            canvas.mouseDown(with: try mouseEvent(.leftMouseDown, at: start, in: window))
            canvas.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: end, in: window))
            canvas.mouseUp(with: try mouseEvent(.leftMouseUp, at: end, in: window))
        }
        canvas.currentTool = .redact
        try drag(from: CGPoint(x: 8, y: 8), to: CGPoint(x: 78, y: 40))
        canvas.currentTool = .blur
        try drag(from: CGPoint(x: 80, y: 8), to: CGPoint(x: 174, y: 40))
        window.actionToolbar.onCrop?()
        try drag(from: CGPoint(x: 3, y: 5), to: CGPoint(x: 177, y: 83))
        let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        let preview = try XCTUnwrap(rep.cgImage)

        let prefs = PreferencesManager.shared
        let previous = (prefs.saveDirectory, prefs.imageFormat)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            (prefs.saveDirectory, prefs.imageFormat) = previous
            try? FileManager.default.removeItem(at: directory)
        }
        prefs.saveDirectory = directory
        prefs.imageFormat = "png"
        window.actionToolbar.onSave?()
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let png = try XCTUnwrap(CGImageSourceCreateWithURL(try XCTUnwrap(files.first) as CFURL, nil))
        let saved = try XCTUnwrap(CGImageSourceCreateImageAtIndex(png, 0, nil))
        XCTAssertEqual(saved.width, 174)
        XCTAssertEqual(saved.height, 78)
        for (x, y, expected) in [(20, 20, [0, 0, 0]), (165, 25, [255, 0, 0]), (10, 72, [0, 0, 255])] {
            let a = pixel(saved, x: x - 3, y: y - 5)
            let b = pixel(preview, x: x * preview.width / width, y: y * preview.height / height)
            for (actual, wanted) in zip([a.0, a.1, a.2], expected) { XCTAssertEqual(Int(actual), wanted, accuracy: 2) }
            // AppKit may color-match the display preview.
            for (actual, wanted) in zip([b.0, b.1, b.2], expected) { XCTAssertEqual(Int(actual), wanted, accuracy: 60) }
        }
        // The white lettering must actually be obscured, even when the patch samples the correct rows.
        let original = NSBitmapImageRep(cgImage: source)
        let result = NSBitmapImageRep(cgImage: saved)
        var changedLabelPixel = false
        for y in 12..<38 {
            for x in 90..<160 {
                let before = original.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                let after = result.colorAt(x: x - 3, y: y - 5)?.usingColorSpace(.sRGB)
                if let before, let after, before.greenComponent - after.greenComponent > 0.25 {
                    changedLabelPixel = true
                }
            }
        }
        XCTAssertTrue(changedLabelPixel)
    }

    func testEmptyManagerReturnsSource() {
        let source = whiteImage(width: 10, height: 10)
        let output = AnnotationManager().composite(onto: source)
        XCTAssertEqual(output?.width, 10)
        XCTAssertEqual(output?.height, 10)
    }

    func testSolidRedactionExportsOpaqueBlackPixels() {
        let source = whiteImage(width: 40, height: 40)
        let manager = AnnotationManager()
        manager.add(
            Annotation(
                type: .redact,
                rect: NSRect(x: 10, y: 12, width: 20, height: 16),
                color: .systemPink
            )
        )

        let output = manager.composite(onto: source)!
        let covered = pixel(output, x: 20, y: 20)
        XCTAssertLessThan(covered.0, 5)
        XCTAssertLessThan(covered.1, 5)
        XCTAssertLessThan(covered.2, 5)
        XCTAssertEqual(covered.3, 255)

        let uncovered = pixel(output, x: 4, y: 4)
        XCTAssertGreaterThan(uncovered.0, 245)
        XCTAssertGreaterThan(uncovered.1, 245)
        XCTAssertGreaterThan(uncovered.2, 245)
    }

    func testCropUsesTopLeftImageCoordinates() {
        let source = stripedImage(width: 40, height: 30)
        let manager = AnnotationManager()
        let crop = NSRect(x: 7, y: 3, width: 18, height: 11)

        let output = manager.composite(onto: source, croppedTo: crop)!

        XCTAssertEqual(output.width, 18)
        XCTAssertEqual(output.height, 11)
        let expected = pixel(source, x: 12, y: 8)
        let actual = pixel(output, x: 5, y: 5)
        XCTAssertLessThanOrEqual(abs(Int(actual.0) - Int(expected.0)), 2)
        XCTAssertLessThanOrEqual(abs(Int(actual.1) - Int(expected.1)), 2)
        XCTAssertLessThanOrEqual(abs(Int(actual.2) - Int(expected.2)), 2)
        XCTAssertEqual(actual.3, expected.3)
    }
}
