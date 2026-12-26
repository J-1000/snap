import AppKit

@MainActor
enum ScrollingCapture {
    typealias RegionCapture = @MainActor (NSRect, NSScreen) async throws -> CGImage
    typealias ScrollAction = @MainActor (NSPoint) -> Void

    private static let maximumFrames = 20
    private static let maximumOutputHeight = 30_000

    static func capture(
        initialImage: CGImage,
        rect: NSRect,
        screen: NSScreen,
        regionCapture: @escaping RegionCapture = { rect, screen in
            try await ScreenCapture.captureRegion(rect, screen: screen)
        },
        scroll: @escaping ScrollAction = postPageScroll,
        shouldStop: () -> Bool = { false }
    ) async throws -> CGImage {
        var frames = [initialImage]
        var advances: [Int] = []
        var totalHeight = initialImage.height
        let scrollPoint = NSPoint(x: rect.midX, y: rect.midY)
        for _ in 1..<maximumFrames {
            if shouldStop() { break }
            scroll(scrollPoint)
            try await Task.sleep(for: .milliseconds(400))
            let next = try await regionCapture(rect, screen)
            let previous = frames[frames.count - 1]
            guard let advance = verticalAdvance(from: previous, to: next),
                  advance > 0,
                  totalHeight + advance <= maximumOutputHeight else {
                break
            }
            frames.append(next)
            advances.append(advance)
            totalHeight += advance
        }

        if frames.count == 1 { return initialImage }
        guard let result = stitch(frames: frames, advances: advances) else {
            throw ScreenCapture.CaptureError.captureFailed
        }
        return result
    }

    static func verticalAdvance(from previous: CGImage, to next: CGImage) -> Int? {
        guard previous.width == next.width, previous.height == next.height else { return nil }
        let sampleWidth = 64
        // Keep every source row. Scaling the height quantizes the estimated
        // movement and can silently add or lose rows at each seam.
        let sampleHeight = previous.height
        let maximumShift = Int(Double(sampleHeight) * 0.85)
        guard maximumShift >= 2 else { return nil }
        guard let previousSample = luminanceSample(previous, width: sampleWidth, height: sampleHeight),
              let nextSample = luminanceSample(next, width: sampleWidth, height: sampleHeight) else {
            return nil
        }

        func error(at shift: Int, samplingAtMost limit: Int) -> Double {
            meanAbsoluteError(
                previousSample, nextSample, width: sampleWidth,
                shift: shift, overlap: sampleHeight - shift, rowLimit: limit
            )
        }
        guard error(at: 0, samplingAtMost: sampleHeight) >= 2 else { return nil }

        // Score every pixel offset using a sparse set of rows, then compare
        // the strongest candidates over their entire overlap. This bounds
        // the work on tall captures while retaining pixel-precise alignment.
        let candidates = (1...maximumShift).map { shift in
            (shift: shift, score: error(at: shift, samplingAtMost: 64))
        }.sorted { $0.score < $1.score }
        var bestShift: Int?
        var bestError = 18.0
        for candidate in candidates.prefix(8) {
            let score = error(at: candidate.shift, samplingAtMost: sampleHeight)
            if score < bestError {
                bestError = score
                bestShift = candidate.shift
                if score == 0 { break }
            }
        }
        return bestShift
    }

    static func stitch(frames: [CGImage], advances: [Int]) -> CGImage? {
        guard let first = frames.first,
              frames.count == advances.count + 1,
              frames.allSatisfy({ $0.width == first.width && $0.height == first.height }) else {
            return nil
        }
        let outputHeight = first.height + advances.reduce(0, +)
        guard outputHeight <= maximumOutputHeight else { return nil }
        let colorSpace = first.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil,
            width: first.width,
            height: outputHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        var remainingAdvance = advances.reduce(0, +)
        context.draw(first, in: CGRect(x: 0, y: remainingAdvance, width: first.width, height: first.height))
        for index in 1..<frames.count {
            remainingAdvance -= advances[index - 1]
            context.draw(
                frames[index],
                in: CGRect(x: 0, y: remainingAdvance, width: first.width, height: first.height)
            )
        }
        return context.makeImage()
    }

    private static func luminanceSample(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let baseAddress = bytes.baseAddress,
                  let context = CGContext(
                    data: baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }

        var luminance = [UInt8](repeating: 0, count: width * height)
        for pixel in 0..<(width * height) {
            let offset = pixel * 4
            let value = (Int(rgba[offset]) * 54 + Int(rgba[offset + 1]) * 183 + Int(rgba[offset + 2]) * 19) >> 8
            luminance[pixel] = UInt8(value)
        }
        return luminance
    }

    private static func meanAbsoluteError(
        _ first: [UInt8],
        _ second: [UInt8],
        width: Int,
        shift: Int,
        overlap: Int,
        rowLimit: Int
    ) -> Double {
        let horizontalInset = width / 10
        let comparedWidth = width - horizontalInset * 2
        var difference = 0
        let rowCount = min(overlap, rowLimit)
        for index in 0..<rowCount {
            let row = index * overlap / rowCount
            let firstOffset = (shift + row) * width
            let secondOffset = row * width
            for column in horizontalInset..<(width - horizontalInset) {
                difference += abs(Int(first[firstOffset + column]) - Int(second[secondOffset + column]))
            }
        }
        return Double(difference) / Double(max(rowCount * comparedWidth, 1))
    }

    static func postPageScroll(at appKitPoint: NSPoint) {
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let quartzPoint = CGPoint(x: appKitPoint.x, y: primaryTop - appKitPoint.y)
        let amount: Int32 = -8
        let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 1,
            wheel1: amount,
            wheel2: 0,
            wheel3: 0
        )
        // Target the selected region while leaving the pointer free to click Stop.
        event?.location = quartzPoint
        event?.post(tap: .cghidEventTap)
    }
}
