import XCTest
@testable import Snap

@MainActor
final class ScrollingCaptureTests: XCTestCase {
    func testEngineKeepsScrollingCaptureActiveThroughItsLastFrame() async throws {
        let image = makeSolidImage(width: 12, height: 8, color: .blue)
        let secondFrame = expectation(description: "waiting for another frame")
        let finished = expectation(description: "delivered once")
        var reads = 0
        var pending: CheckedContinuation<CGImage, Never>?
        let engine = CaptureEngine(regionCapture: { _, _ in
            reads += 1
            if reads == 1 { return image }
            secondFrame.fulfill()
            return await withCheckedContinuation { pending = $0 }
        }, fullScreenCapture: { _ in
            XCTFail("Competing capture was accepted")
            return image
        }, scroll: { _ in })
        let screen = try XCTUnwrap(NSScreen.main)
        let originalArea = PreferencesManager.shared.lastAreaCapture
        defer { PreferencesManager.shared.lastAreaCapture = originalArea }
        engine.onImageCaptured = { result, _, _ in
            XCTAssertEqual(result.height, image.height)
            finished.fulfill()
        }
        engine.startAreaSelection(scrolling: true)
        engine.handleSelectionComplete(rect: CGRect(x: 0, y: 0, width: 12, height: 8), screen: screen)
        await fulfillment(of: [secondFrame], timeout: 5)
        XCTAssertTrue(engine.isActive)
        engine.captureFullScreen(screen)
        engine.startAreaSelection()
        pending?.resume(returning: image)
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertFalse(engine.isActive)
        XCTAssertEqual(reads, 2)
    }

    func testStopReturnsTheFramesCollectedWithoutScrollingAgain() async throws {
        let document = makeDocumentImage(width: 120, height: 360)
        let first = try XCTUnwrap(document.cropping(to: CGRect(x: 0, y: 0, width: 120, height: 200)))
        let next = try XCTUnwrap(document.cropping(to: CGRect(x: 0, y: 80, width: 120, height: 200)))
        let screen = try XCTUnwrap(NSScreen.main)
        let finished = expectation(description: "stopped")
        var scrolls = 0
        var states: [Bool] = []
        var reads = 0
        let readingFrame = expectation(description: "capturing scrolled content")
        var pending: CheckedContinuation<CGImage, Never>?
        let engine = CaptureEngine(regionCapture: { _, _ in
            reads += 1
            if reads == 1 { return first }
            readingFrame.fulfill()
            return await withCheckedContinuation { pending = $0 }
        }, scroll: { _ in scrolls += 1 })
        let originalArea = PreferencesManager.shared.lastAreaCapture
        defer { PreferencesManager.shared.lastAreaCapture = originalArea }
        engine.onScrollingChanged = { states.append($0) }
        engine.onImageCaptured = { result, _, _ in
            XCTAssertEqual(result.height, 280)
            finished.fulfill()
        }
        engine.startAreaSelection(scrolling: true)
        engine.handleSelectionComplete(rect: CGRect(x: 0, y: 0, width: 120, height: 200), screen: screen)
        await fulfillment(of: [readingFrame], timeout: 5)
        engine.stopScrolling()
        pending?.resume(returning: next)
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(states, [true, false])
        XCTAssertEqual(scrolls, 1)
    }

    func testVerticalAdvanceFindsKnownOverlap() {
        let document = makeDocumentImage(width: 120, height: 360)
        let first = document.cropping(to: CGRect(x: 0, y: 0, width: 120, height: 200))!
        let second = document.cropping(to: CGRect(x: 0, y: 80, width: 120, height: 200))!

        let advance = ScrollingCapture.verticalAdvance(from: first, to: second)

        XCTAssertEqual(advance ?? 0, 80, accuracy: 5)
    }

    func testTallFramesPreserveEveryRowAcrossNonMultipleOfFourAdvances() throws {
        let offsets = [0, 321, 643, 966]
        let document = makeDocumentImage(width: 120, height: 2048 + 966)
        let frames = try offsets.map { offset in
            try XCTUnwrap(document.cropping(to: CGRect(x: 0, y: offset, width: 120, height: 2048)))
        }
        let advances = try zip(frames, frames.dropFirst()).map { previous, next in
            try XCTUnwrap(ScrollingCapture.verticalAdvance(from: previous, to: next))
        }
        XCTAssertEqual(advances, [321, 322, 323])

        let stitched = try XCTUnwrap(ScrollingCapture.stitch(frames: frames, advances: advances))
        XCTAssertEqual(stitched.height, document.height)
        let expected = NSBitmapImageRep(cgImage: document)
        let actual = NSBitmapImageRep(cgImage: stitched)
        for seam in offsets.dropFirst() {
            for row in (seam - 4)...(seam + 4) {
                XCTAssertEqual(actual.colorAt(x: 52, y: row), expected.colorAt(x: 52, y: row), "Row \(row)")
            }
        }
    }

    func testTwoPixelChangingFramesHaveNoMeasurableOverlap() {
        let first = makeSolidImage(width: 80, height: 2, color: .black)
        let second = makeSolidImage(width: 80, height: 2, color: .white)
        XCTAssertNil(ScrollingCapture.verticalAdvance(from: first, to: second))
    }

    func testVerticalAdvanceStopsOnIdenticalFrame() {
        let image = makeDocumentImage(width: 100, height: 160)
        XCTAssertNil(ScrollingCapture.verticalAdvance(from: image, to: image))
    }

    func testStitchProducesCombinedDocumentHeight() {
        let first = makeSolidImage(width: 80, height: 100, color: .red)
        let second = makeSolidImage(width: 80, height: 100, color: .blue)

        let result = ScrollingCapture.stitch(frames: [first, second], advances: [60])

        XCTAssertEqual(result?.width, 80)
        XCTAssertEqual(result?.height, 160)
    }

    private func makeDocumentImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        for row in stride(from: 0, to: height, by: 4) {
            for column in stride(from: 0, to: width, by: 4) {
                let seed = (row * 17 + column * 31 + row * column) % 255
                let red = CGFloat(seed) / 255
                let green = CGFloat((seed * 7 + row) % 255) / 255
                let blue = CGFloat((seed * 13 + column) % 255) / 255
                context.setFillColor(NSColor(calibratedRed: red, green: green, blue: blue, alpha: 1).cgColor)
                context.fill(CGRect(x: column, y: row, width: 4, height: 4))
            }
        }
        return context.makeImage()!
    }

    private func makeSolidImage(width: Int, height: Int, color: NSColor) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}
