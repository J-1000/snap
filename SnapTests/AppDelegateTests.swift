import XCTest
@testable import Snap

@MainActor
final class AppDelegateTests: XCTestCase {

    func testCaptureExcludesVisibleHUDAndNotificationButKeepsPinnedReferences() {
        let image = createTestImage(width: 80, height: 60)
        let hud = CaptureHUD(image: image)
        let pin = PinnedScreenshotWindow(image: image, scaleFactor: 1)
        defer { hud.orderOut(nil); pin.orderOut(nil) }
        hud.present()
        pin.orderFrontRegardless()
        let before = CaptureFeedbackPanel.visibleWindowIDs
        XCTAssertTrue(before.contains(CGWindowID(hud.windowNumber)))
        XCTAssertFalse(before.contains(CGWindowID(pin.windowNumber)))

        let prefs = PreferencesManager.shared
        let original = prefs.showNotifications
        defer { prefs.showNotifications = original }
        prefs.showNotifications = true
        OutputManager.showNotification(title: "Snap", text: "Test")
        XCTAssertEqual(CaptureFeedbackPanel.visibleWindowIDs.subtracting(before).count, 1)
        hud.orderOut(nil)
        XCTAssertFalse(CaptureFeedbackPanel.visibleWindowIDs.contains(CGWindowID(hud.windowNumber)))
    }

    func testSameTitleWindowsKeepTheirIdentitiesInThePicker() {
        let windows = [NSObject(), NSObject(), NSObject()]
        let popup = NSPopUpButton()
        popup.menu = WindowCapturePicker.windowMenu(for: Array(zip(["A", "A", "B"], windows)))
        XCTAssertEqual(popup.itemTitles, ["A (1 of 2)", "A (2 of 2)", "B"])
        for index in windows.indices {
            popup.selectItem(at: index)
            XCTAssertTrue(popup.selectedItem?.representedObject as? NSObject === windows[index])
        }
    }

    func testOlderEditorSavesAtItsOwnScaleAndClosesIndependently() throws {
        let prefs = PreferencesManager.shared
        let oldDirectory = prefs.saveDirectory
        let oldDownscale = prefs.downscaleRetina
        let oldFormat = prefs.imageFormat
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            prefs.saveDirectory = oldDirectory
            prefs.downscaleRetina = oldDownscale
            prefs.imageFormat = oldFormat
            try? FileManager.default.removeItem(at: directory)
        }
        prefs.saveDirectory = directory
        prefs.downscaleRetina = true
        prefs.imageFormat = "png"
        let delegate = AppDelegate()
        let image = createTestImage(width: 80, height: 60)
        let first = try XCTUnwrap(delegate.showAnnotationWindow(image: image, scaleFactor: 2))
        let second = try XCTUnwrap(delegate.showAnnotationWindow(image: image, scaleFactor: 1))
        defer { second.onClose?() }
        first.onSave?()
        XCTAssertFalse(first.isVisible)
        XCTAssertTrue(second.isVisible)
        let saved = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: saved)))
        XCTAssertEqual(bitmap.pixelsWide, 40)
        XCTAssertEqual(bitmap.pixelsHigh, 30)
    }

    func testSaveDuringRedactionKeepsEditorOpenAndWritesOnlyAfterMouseUp() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let prefs = PreferencesManager.shared
        let prior = prefs.saveDirectory
        defer {
            prefs.saveDirectory = prior
            try? FileManager.default.removeItem(at: directory)
        }
        prefs.saveDirectory = directory
        let delegate = AppDelegate()
        let image = createTestImage(width: 120, height: 100)
        let window = try XCTUnwrap(delegate.showAnnotationWindow(image: image, scaleFactor: 1))
        defer { window.onClose?() }
        let canvas = window.annotationView
        canvas.currentTool = .redact
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: canvas.convert(CGPoint(x: x, y: y), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let save = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "s",
            charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
        canvas.mouseDown(with: try mouse(.leftMouseDown, 10, 90))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, 100, 10))
        XCTAssertTrue(window.performKeyEquivalent(with: save))
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        canvas.mouseUp(with: try mouse(.leftMouseUp, 100, 10))
        XCTAssertTrue(window.performKeyEquivalent(with: save))
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let saved = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: XCTUnwrap(files.first))))
        let pixel = try XCTUnwrap(saved.colorAt(x: 60, y: 50)?.usingColorSpace(.sRGB))
        XCTAssertLessThan(pixel.blueComponent, 0.01)
        XCTAssertEqual(pixel.alphaComponent, 1)
    }

    func testSaveIncludesCaptionStillInFieldEditor() throws {
        let delegate = AppDelegate()
        let image = createTestImage(width: 240, height: 120)
        let window = try XCTUnwrap(delegate.showAnnotationWindow(image: image, scaleFactor: 1))
        defer { window.onClose?() }
        let canvas = window.annotationView
        canvas.currentTool = .text
        canvas.currentColor = .white
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: canvas.convert(NSPoint(x: 20, y: 80), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        canvas.mouseDown(with: click)
        let fieldEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
        fieldEditor.insertText("Visible caption", replacementRange: fieldEditor.selectedRange())
        let prefs = PreferencesManager.shared
        let previousDirectory = prefs.saveDirectory
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            prefs.saveDirectory = previousDirectory
            try? FileManager.default.removeItem(at: directory)
        }
        prefs.saveDirectory = directory
        window.actionToolbar.onSave?()
        XCTAssertEqual(canvas.annotationManager.annotations.map(\.text), ["Visible caption"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)
        XCTAssertFalse(window.isVisible)
    }

    func testSensitiveCaptureOnlyPublishesApprovedPixels() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let saves = base.appendingPathComponent("saves")
        try FileManager.default.createDirectory(at: saves, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = CaptureHistoryStore(directory: base.appendingPathComponent("history"), isEnabled: { true })
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("previous clipboard", forType: .string)
        let delegate = AppDelegate(historyStore: store, capturePasteboard: board)
        let prefs = PreferencesManager.shared
        let prior = (prefs.reviewBeforeOutput, prefs.copyToClipboardAfterCapture, prefs.autoSaveAfterCapture,
                     prefs.saveDirectory, prefs.imageFormat, prefs.showNotifications)
        defer {
            (prefs.reviewBeforeOutput, prefs.copyToClipboardAfterCapture, prefs.autoSaveAfterCapture,
             prefs.saveDirectory, prefs.imageFormat, prefs.showNotifications) = prior
        }
        prefs.reviewBeforeOutput = true
        prefs.copyToClipboardAfterCapture = true
        prefs.autoSaveAfterCapture = true
        prefs.saveDirectory = saves
        prefs.imageFormat = "png"
        prefs.showNotifications = false
        let previous = createTestImage(width: 5, height: 5)
        OutputManager.cacheLastCapture(previous)
        let source = createTestImage(width: 50, height: 20)
        func capture() throws -> AnnotationWindow {
            delegate.handleCapturedImage(source)
            return try XCTUnwrap(NSApp.windows.compactMap { $0 as? AnnotationWindow }
                .first { $0.isVisible && $0.capturedImage === source })
        }
        try capture().onClose?()
        let window = try capture()
        defer { window.onClose?() }
        XCTAssertNil(window.onSave)
        XCTAssertNil(window.onShare)
        XCTAssertTrue(OutputManager.lastCapturedImage === previous)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: saves.path), [])
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(board.string(forType: .string), "previous clipboard")

        window.annotationView.annotationManager.add(Annotation(type: .redact,
            rect: CGRect(x: 0, y: 0, width: 50, height: 20), color: .white))
        try XCTUnwrap(window.actionToolbar.onApprove)()
        XCTAssertNil(window.actionToolbar.onApprove)
        XCTAssertNotNil(window.onSave)
        XCTAssertEqual(store.entries.count, 1)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: saves, includingPropertiesForKeys: nil).first)
        let saved = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: file)))
        let copied = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(board.data(forType: .png))))
        let history = NSBitmapImageRep(cgImage: try XCTUnwrap(store.image(for: store.entries[0])))
        let cached = NSBitmapImageRep(cgImage: try XCTUnwrap(OutputManager.lastCapturedImage))
        for image in [saved, copied, history, cached] {
            let color = try XCTUnwrap(image.colorAt(x: 10, y: 10)?.usingColorSpace(.sRGB))
            XCTAssertLessThan(color.blueComponent, 0.01)
            XCTAssertEqual(color.alphaComponent, 1)
        }
    }

    func testRecognitionPreservesNewerClipboardContents() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let delegate = AppDelegate(capturePasteboard: board)
        for mode in [AppDelegate.RecognitionMode.text, .qrCode] {
            let finish = delegate.recognitionCompletion(for: mode)
            board.clearContents()
            board.setString("Newer copy", forType: .string)
            let count = board.changeCount
            finish("Old result")
            XCTAssertEqual(board.changeCount, count)
            XCTAssertEqual(board.string(forType: .string), "Newer copy")
        }
    }

    func testOnlyLatestRecognitionCanPublishEvenWhenOlderRequestFinishesFirst() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let delegate = AppDelegate(capturePasteboard: board)
        let first = delegate.recognitionCompletion(for: .text)
        let latest = delegate.recognitionCompletion(for: .qrCode)
        first("Outdated")
        XCTAssertNil(board.string(forType: .string))
        latest("Latest")
        XCTAssertEqual(board.string(forType: .string), "Latest")
        first("Late callback")
        XCTAssertEqual(board.string(forType: .string), "Latest")
    }

    func testHandleCapturedImageCachesLastImageWithoutUI() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let delegate = AppDelegate(capturePasteboard: board)
        let prefs = PreferencesManager.shared
        let prior = (prefs.reviewBeforeOutput, prefs.autoSaveAfterCapture, prefs.copyToClipboardAfterCapture)
        defer { (prefs.reviewBeforeOutput, prefs.autoSaveAfterCapture, prefs.copyToClipboardAfterCapture) = prior }
        prefs.reviewBeforeOutput = false
        prefs.autoSaveAfterCapture = false
        prefs.copyToClipboardAfterCapture = true
        let image = createTestImage(width: 42, height: 24)

        delegate.handleCapturedImage(image, scaleFactor: 2.0, showUI: false)

        XCTAssertEqual(OutputManager.lastCapturedImage?.width, 42)
        XCTAssertEqual(OutputManager.lastCapturedImage?.height, 24)
        XCTAssertEqual(OutputManager.lastCapturedScaleFactor, 2.0)
        XCTAssertNotNil(board.data(forType: .png))
    }

    func testHandleCapturedImageAutoSavesWhenEnabled() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let delegate = AppDelegate(capturePasteboard: board)
        let image = createTestImage(width: 10, height: 10)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

        let prefs = PreferencesManager.shared
        let originalSaveDirectory = prefs.saveDirectory
        let originalAutoSave = prefs.autoSaveAfterCapture
        let originalCopy = prefs.copyToClipboardAfterCapture
        let originalFormat = prefs.imageFormat
        let originalReview = prefs.reviewBeforeOutput
        defer {
            prefs.reviewBeforeOutput = originalReview
            prefs.saveDirectory = originalSaveDirectory
            prefs.autoSaveAfterCapture = originalAutoSave
            prefs.copyToClipboardAfterCapture = originalCopy
            prefs.imageFormat = originalFormat
            try? FileManager.default.removeItem(at: tempDir)
        }

        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        prefs.reviewBeforeOutput = false
        prefs.saveDirectory = tempDir
        prefs.autoSaveAfterCapture = true
        prefs.copyToClipboardAfterCapture = false
        prefs.imageFormat = "png"

        delegate.handleCapturedImage(image, scaleFactor: 1.0, showUI: false)

        let contents = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertFalse(contents.isEmpty)
        XCTAssertNil(board.data(forType: .png))
    }

    func testEditorScaleKeepsOversizedCaptureAndToolbarsVisible() {
        let image = createTestImage(width: 3000, height: 2000)
        let available = NSSize(width: 1200, height: 800)

        let scale = AnnotationWindow.fittedScaleFactor(
            for: image,
            captureScaleFactor: 2,
            availableSize: available
        )
        let editorSize = AnnotationWindow.contentSize(for: image, scaleFactor: scale)

        XCTAssertGreaterThan(scale, 2)
        XCTAssertLessThanOrEqual(editorSize.width, available.width + 0.001)
        XCTAssertLessThanOrEqual(editorSize.height, available.height + 0.001)
    }

    func testEditorScaleDoesNotEnlargeCaptureThatAlreadyFits() {
        let image = createTestImage(width: 800, height: 600)

        let scale = AnnotationWindow.fittedScaleFactor(
            for: image,
            captureScaleFactor: 2,
            availableSize: NSSize(width: 1200, height: 900)
        )

        XCTAssertEqual(scale, 2)
    }

    func testSmallEditorContainsEveryToolbarControl() {
        let window = AnnotationWindow(image: createTestImage(width: 12, height: 8),
                                      captureScaleFactor: 2, displayScaleFactor: 2, origin: .zero)
        window.contentView?.layoutSubtreeIfNeeded()
        func check(_ view: NSView, in toolbar: NSView) {
            if view is NSControl {
                XCTAssertTrue(toolbar.bounds.contains(view.convert(view.bounds, to: toolbar)), "\(view)")
            } else {
                for child in view.subviews { check(child, in: toolbar) }
            }
        }
        check(window.editingToolbar, in: window.editingToolbar)
        check(window.actionToolbar, in: window.actionToolbar)
        XCTAssertEqual(window.editingToolbar.frame.maxX, window.contentView?.bounds.maxX)
        XCTAssertGreaterThanOrEqual(window.editingToolbar.frame.minY, window.actionToolbar.frame.maxY)
    }

    func testSmallCaptureKeepsAllEditorControlsVisible() {
        let image = createTestImage(width: 100, height: 80)

        let size = AnnotationWindow.contentSize(for: image, scaleFactor: 2)

        XCTAssertGreaterThanOrEqual(size.width, ActionToolbar.minimumWidth)
        XCTAssertGreaterThanOrEqual(
            size.height,
            EditingToolbar.minimumHeight + ActionToolbar.height
        )
    }

    func testAnnotationFontPointsConvertToRetinaPixels() {
        XCTAssertEqual(AnnotationView.imageFontSize(pointSize: 16, captureScaleFactor: 2), 32)
        XCTAssertEqual(AnnotationView.imageFontSize(pointSize: 16, captureScaleFactor: 1), 16)
    }

    func testPinnedScreenshotSizePreservesAspectAndFitsAvailableArea() {
        let image = createTestImage(width: 2400, height: 1600)

        let size = PinnedScreenshotWindow.preferredContentSize(
            for: image,
            scaleFactor: 2,
            availableSize: NSSize(width: 1000, height: 700)
        )

        XCTAssertLessThanOrEqual(size.width, 700)
        XCTAssertLessThanOrEqual(size.height, 490)
        XCTAssertEqual(
            size.width / (size.height - 36),
            1.5,
            accuracy: 0.01
        )
    }

    // MARK: - Helpers

    private func createTestImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(NSColor.blue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}

@MainActor
final class CaptureEngineTests: XCTestCase {

    func testRepeatAreaClampKeepsRegionInsideChangedDisplay() {
        let rect = NSRect(x: 900, y: 700, width: 400, height: 300)
        let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)

        let clamped = CaptureEngine.clampedCaptureRect(rect, to: screen)

        XCTAssertEqual(clamped, NSRect(x: 600, y: 500, width: 400, height: 300))
    }

    func testRepeatAreaClampShrinksRegionLargerThanDisplay() {
        let rect = NSRect(x: -100, y: -100, width: 1600, height: 1200)
        let screen = NSRect(x: 20, y: 30, width: 1000, height: 800)

        let clamped = CaptureEngine.clampedCaptureRect(rect, to: screen)

        XCTAssertEqual(clamped, screen)
    }

    func testFullScreenCaptureRejectsOverlapAndResetsAfterSuccess() async {
        let image = createTestImage(width: 12, height: 8)
        let started = expectation(description: "capture started")
        let captured = expectation(description: "capture completed")
        var invocationCount = 0
        var pending: CheckedContinuation<CGImage, Never>?
        let engine = CaptureEngine(fullScreenCapture: { _ in
            invocationCount += 1
            started.fulfill()
            return await withCheckedContinuation { pending = $0 }
        })
        engine.onImageCaptured = { _, _, _ in captured.fulfill() }

        engine.captureFullScreen(NSScreen.main!)
        await fulfillment(of: [started])
        XCTAssertTrue(engine.isActive)

        engine.captureFullScreen(NSScreen.main!)
        XCTAssertEqual(invocationCount, 1)

        pending?.resume(returning: image)
        await fulfillment(of: [captured])
        XCTAssertFalse(engine.isActive)
    }

    func testFullScreenCaptureResetsAfterFailure() async {
        let failed = expectation(description: "capture failed")
        let engine = CaptureEngine(fullScreenCapture: { _ in
            throw ScreenCapture.CaptureError.captureFailed
        })
        engine.onError = { _ in failed.fulfill() }

        engine.captureFullScreen(NSScreen.main!)
        await fulfillment(of: [failed])

        XCTAssertFalse(engine.isActive)
    }

    private func createTestImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }
}

final class QRCodeRecognizerTests: XCTestCase {
    func testPreferredPayloadSkipsWhitespaceOnlyCandidates() {
        XCTAssertEqual(
            QRCodeRecognizer.preferredPayload(from: ["  ", "\nhttps://example.com/path  ", "later"]),
            "https://example.com/path"
        )
    }

    func testPreferredPayloadReturnsNilForEmptyCandidates() {
        XCTAssertNil(QRCodeRecognizer.preferredPayload(from: ["", " \n "]))
    }
}

final class CaptureAndRecognitionGeometryTests: XCTestCase {
    func testScreenCaptureConvertsGlobalRectToDisplayLocalTopLeftCoordinates() {
        let screen = NSRect(x: -1440, y: 100, width: 1440, height: 900)
        let selection = NSRect(x: -1340, y: 250, width: 500, height: 300)

        let source = ScreenCapture.sourceRect(for: selection, in: screen)

        XCTAssertEqual(source, CGRect(x: 100, y: 450, width: 500, height: 300))
    }

    func testScreenCaptureRoundsRetinaPixelDimensions() {
        let size = ScreenCapture.pixelSize(
            for: NSRect(x: 0, y: 0, width: 100.25, height: 50.75),
            scaleFactor: 2
        )

        XCTAssertEqual(size.width, 201)
        XCTAssertEqual(size.height, 102)
    }

    func testTextRecognitionCleansAndJoinsLines() {
        XCTAssertEqual(
            TextRecognizer.preferredText(from: [" first ", "", "\nsecond\n"]),
            "first\nsecond"
        )
        XCTAssertNil(TextRecognizer.preferredText(from: ["", " \n "]))
    }

    func testScreenCaptureErrorsHaveActionableDescriptions() {
        XCTAssertNotNil(ScreenCapture.CaptureError.noDisplayFound.errorDescription)
        XCTAssertNotNil(ScreenCapture.CaptureError.captureFailed.errorDescription)
    }
}
