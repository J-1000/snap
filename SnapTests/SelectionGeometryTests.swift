import XCTest
@testable import Snap

final class SelectionGeometryTests: XCTestCase {
    private let geo = SelectionGeometry(bounds: NSRect(x: 0, y: 0, width: 1000, height: 800))

    func testNormalizedRectIsDirectionIndependent() {
        let a = geo.normalizedRect(from: NSPoint(x: 10, y: 20), to: NSPoint(x: 110, y: 220))
        let b = geo.normalizedRect(from: NSPoint(x: 110, y: 220), to: NSPoint(x: 10, y: 20))
        XCTAssertEqual(a, b)
        XCTAssertEqual(a, NSRect(x: 10, y: 20, width: 100, height: 200))
    }

    func testConstrainedSquareIsSquareInAllDirections() {
        let origin = NSPoint(x: 100, y: 100)
        let targets = [
            NSPoint(x: 180, y: 140), NSPoint(x: 20, y: 140),
            NSPoint(x: 180, y: 40), NSPoint(x: 20, y: 40),
        ]
        for target in targets {
            let rect = geo.constrainedSquare(from: origin, to: target)
            XCTAssertEqual(rect.width, rect.height, accuracy: 0.0001)
            let expectedSide = max(abs(target.x - origin.x), abs(target.y - origin.y))
            XCTAssertEqual(rect.width, expectedSide, accuracy: 0.0001)
        }
    }

    func testDrawingRectClipsPointerOutsideDisplay() {
        let rect = geo.drawingRect(
            from: NSPoint(x: 100, y: 100),
            to: NSPoint(x: 1200, y: -50),
            constrained: false
        )

        XCTAssertEqual(rect, NSRect(x: 100, y: 0, width: 900, height: 100))
    }

    func testConstrainedDrawingStaysSquareInsideDisplay() {
        let rect = geo.drawingRect(
            from: NSPoint(x: 900, y: 700),
            to: NSPoint(x: 1200, y: 1000),
            constrained: true
        )

        XCTAssertEqual(rect, NSRect(x: 900, y: 700, width: 100, height: 100))
        XCTAssertTrue(geo.bounds.contains(rect))
    }

    func testClampedCapsSizeAndKeepsOnScreen() {
        let huge = geo.clamped(NSRect(x: -50, y: -50, width: 2000, height: 2000))
        XCTAssertEqual(huge, NSRect(x: 0, y: 0, width: 1000, height: 800))

        let off = geo.clamped(NSRect(x: 950, y: 750, width: 100, height: 100))
        XCTAssertEqual(off.maxX, 1000, accuracy: 0.001)
        XCTAssertEqual(off.maxY, 800, accuracy: 0.001)
    }

    func testHandleRectsAreCenteredOnCorners() {
        let sel = NSRect(x: 100, y: 100, width: 200, height: 100)
        let rects = geo.handleRects(for: sel)
        XCTAssertEqual(rects.count, 8)
        XCTAssertEqual(rects[.topLeft]!.midX, sel.minX, accuracy: 0.001)
        XCTAssertEqual(rects[.topLeft]!.midY, sel.maxY, accuracy: 0.001)
        XCTAssertEqual(rects[.bottomRight]!.midX, sel.maxX, accuracy: 0.001)
        XCTAssertEqual(rects[.bottomRight]!.midY, sel.minY, accuracy: 0.001)
    }

    func testResizeHandleHitTesting() {
        let sel = NSRect(x: 100, y: 100, width: 200, height: 100)
        XCTAssertEqual(geo.resizeHandle(at: NSPoint(x: sel.minX, y: sel.maxY), in: sel), .topLeft)
        XCTAssertEqual(geo.resizeHandle(at: NSPoint(x: sel.maxX, y: sel.minY), in: sel), .bottomRight)
        XCTAssertNil(geo.resizeHandle(at: NSPoint(x: sel.midX, y: sel.midY), in: sel))
    }

    func testAnchorIsOppositeCorner() {
        let sel = NSRect(x: 100, y: 100, width: 200, height: 100)
        XCTAssertEqual(geo.anchorPoint(for: .topLeft, in: sel), NSPoint(x: sel.maxX, y: sel.minY))
        XCTAssertEqual(geo.anchorPoint(for: .bottomRight, in: sel), NSPoint(x: sel.minX, y: sel.maxY))
    }

    func testResizeAcrossDisplayEdgesKeepsOppositeAnchorFixed() {
        let selection = NSRect(x: 300, y: 200, width: 400, height: 300)
        let cases: [(ResizeHandle, NSPoint, NSRect)] = [
            (.right, NSPoint(x: 1100, y: 350), NSRect(x: 300, y: 200, width: 700, height: 300)),
            (.left, NSPoint(x: -50, y: 350), NSRect(x: 0, y: 200, width: 700, height: 300)),
            (.top, NSPoint(x: 500, y: 960), NSRect(x: 300, y: 200, width: 400, height: 600)),
            (.bottom, NSPoint(x: 500, y: -70), NSRect(x: 300, y: 0, width: 400, height: 500)),
            (.topRight, NSPoint(x: 1200, y: 960), NSRect(x: 300, y: 200, width: 700, height: 600)),
            (.bottomLeft, NSPoint(x: -50, y: -70), NSRect(x: 0, y: 0, width: 700, height: 500)),
        ]
        for (handle, pointer, expected) in cases {
            let anchor = geo.anchorPoint(for: handle, in: selection)
            XCTAssertEqual(
                geo.resizedRect(handle: handle, original: selection, anchor: anchor, current: pointer),
                expected, "\(handle)"
            )
        }
    }

    func testResizingPastAnchorIsContinuous() {
        // Dragging a corner handle through its anchor must invert smoothly with
        // no jump (regression guard for the "teleport" report that was refuted).
        let sel = NSRect(x: 100, y: 100, width: 200, height: 100)
        let anchor = geo.anchorPoint(for: .topLeft, in: sel) // bottom-right corner
        let before = geo.resizedRect(handle: .topLeft, original: sel, anchor: anchor, current: NSPoint(x: anchor.x + 1, y: anchor.y + 1))
        let at = geo.resizedRect(handle: .topLeft, original: sel, anchor: anchor, current: anchor)
        let after = geo.resizedRect(handle: .topLeft, original: sel, anchor: anchor, current: NSPoint(x: anchor.x - 1, y: anchor.y - 1))
        XCTAssertEqual(before.width, 1, accuracy: 0.001)
        XCTAssertEqual(at.width, 0, accuracy: 0.001)
        XCTAssertEqual(after.width, 1, accuracy: 0.001)
    }
}

final class WindowCaptureOptionsTests: XCTestCase {
    @MainActor
    func testShadowControlOnlyAppearsWhenTheSystemCanApplyIt() {
        for enabled in [true, false] {
            let button = WindowCapturePicker.makeShadowButton(includesShadow: enabled)
            if #available(macOS 14.0, *) {
                XCTAssertEqual(button?.state, enabled ? .on : .off)
            } else {
                XCTAssertNil(button)
            }
        }
    }

    #if arch(arm64)
    func testHDRWindowBackgroundPreservesHighlightsAndFillsTransparentPixels() throws {
        let bitmapInfo = CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder16Little.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 3, height: 1, bitsPerComponent: 16,
            bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo
        ))
        // A highlight above SDR white, a translucent shadow, and an empty pixel.
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: Float16.self)
        let pixels: [Float16] = [2, 0, 0, 1, 0, 0, 0, 0.5, 0, 0, 0, 0]
        for (index, value) in pixels.enumerated() { data[index] = value }
        let image = try XCTUnwrap(context.makeImage())
        XCTAssertTrue(try ScreenCapture.compositeHDRWindow(image, over: .transparent) === image)

        for background in [WindowCaptureBackground.white, .black] {
            let result = try ScreenCapture.compositeHDRWindow(image, over: background)
            let bytes = try XCTUnwrap(result.dataProvider?.data) as Data
            let values = bytes.withUnsafeBytes { Array($0.bindMemory(to: Float16.self).prefix(12)) }
            let fill: Float16 = background == .white ? 1 : 0
            XCTAssertEqual(values, [2, 0, 0, 1, fill / 2, fill / 2, fill / 2, 1, fill, fill, fill, 1])
        }
    }
    #endif
}
