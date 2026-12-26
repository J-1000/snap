import AppKit

final class AnnotationManager {
    private struct EditState {
        var annotations: [Annotation] = []
        var cropRect: NSRect?
    }

    private var state = EditState() {
        didSet { compositeCache = nil }
    }
    var annotations: [Annotation] { state.annotations }
    var cropRect: NSRect? { state.cropRect }
    private var undoStack: [EditState] = []
    private var redoStack: [EditState] = []
    private var compositeCache: CGImage?
    private var transactionSnapshot: EditState?

    /// Shared Core Image context — expensive to construct, so reuse one across
    /// blur renders and live previews instead of allocating per frame.
    static let ciContext = CIContext()

    var onChanged: (() -> Void)?

    func add(_ annotation: Annotation) {
        recordUndoForMutation()
        state.annotations.append(annotation)
        onChanged?()
    }

    func setCrop(_ rect: NSRect?) {
        guard rect != cropRect else { return }
        recordUndoForMutation()
        state.cropRect = rect
        onChanged?()
    }

    /// Remove the most recently added annotation (delete/backspace in the editor).
    func removeLast() {
        guard !annotations.isEmpty else { return }
        recordUndoForMutation()
        state.annotations.removeLast()
        onChanged?()
    }

    func annotation(withID id: UUID) -> Annotation? {
        annotations.first { $0.id == id }
    }

    func annotation(at point: NSPoint, tolerance: CGFloat = 6) -> Annotation? {
        annotations.reversed().first { annotation in
            let radius = tolerance + annotation.lineWidth / 2
            switch annotation.type {
            case .line, .arrow:
                guard let start = annotation.startPoint, let end = annotation.endPoint else { return false }
                if Self.isNear(point, segmentFrom: start, to: end, radius: radius) { return true }
                return annotation.type == .arrow &&
                    Self.arrowhead(from: start, to: end, lineWidth: annotation.lineWidth).contains(point)
            case .freehand:
                guard annotation.rect.insetBy(dx: -radius, dy: -radius).contains(point),
                      let points = annotation.points else { return false }
                return zip(points, points.dropFirst()).contains { start, end in
                    Self.isNear(point, segmentFrom: start, to: end, radius: radius)
                }
            default:
                return annotation.rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
            }
        }
    }

    private static func isNear(_ point: CGPoint, segmentFrom start: CGPoint, to end: CGPoint, radius: CGFloat) -> Bool {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let lengthSquared = dx * dx + dy * dy
        let px = point.x - start.x
        let py = point.y - start.y
        guard lengthSquared > 0 else { return hypot(px, py) <= radius }
        let t = min(1, max(0, (px * dx + py * dy) / lengthSquared))
        return hypot(px - t * dx, py - t * dy) <= radius
    }

    func beginTransaction() {
        guard transactionSnapshot == nil else { return }
        transactionSnapshot = state
    }

    func commitTransaction() {
        guard let snapshot = transactionSnapshot else { return }
        transactionSnapshot = nil
        undoStack.append(snapshot)
        redoStack.removeAll()
        onChanged?()
    }

    func cancelTransaction() {
        guard let snapshot = transactionSnapshot else { return }
        transactionSnapshot = nil
        state = snapshot
        onChanged?()
    }

    @discardableResult
    func replace(_ annotation: Annotation) -> Bool {
        guard let index = annotations.firstIndex(where: { $0.id == annotation.id }) else { return false }
        recordUndoForMutation()
        state.annotations[index] = annotation
        onChanged?()
        return true
    }

    @discardableResult
    func remove(id: UUID) -> Bool {
        guard let index = annotations.firstIndex(where: { $0.id == id }) else { return false }
        recordUndoForMutation()
        state.annotations.remove(at: index)
        onChanged?()
        return true
    }

    @discardableResult
    func recolor(id: UUID, color: NSColor) -> Bool {
        guard var annotation = annotation(withID: id) else { return false }
        annotation.color = color
        return replace(annotation)
    }

    @discardableResult
    func duplicate(id: UUID, offset: CGFloat = 12) -> UUID? {
        guard let annotation = annotation(withID: id) else { return nil }
        let copy = annotation.duplicated(offset: offset)
        recordUndoForMutation()
        state.annotations.append(copy)
        onChanged?()
        return copy.id
    }

    @discardableResult
    func bringForward(id: UUID) -> Bool {
        guard let index = annotations.firstIndex(where: { $0.id == id }),
              index < annotations.count - 1 else { return false }
        recordUndoForMutation()
        state.annotations.swapAt(index, index + 1)
        onChanged?()
        return true
    }

    @discardableResult
    func sendBackward(id: UUID) -> Bool {
        guard let index = annotations.firstIndex(where: { $0.id == id }), index > 0 else { return false }
        recordUndoForMutation()
        state.annotations.swapAt(index, index - 1)
        onChanged?()
        return true
    }

    private func recordUndoForMutation() {
        guard transactionSnapshot == nil else { return }
        undoStack.append(state)
        redoStack.removeAll()
    }

    func undo() {
        transactionSnapshot = nil
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(state)
        state = previous
        onChanged?()
    }

    func redo() {
        transactionSnapshot = nil
        guard let next = redoStack.popLast() else { return }
        undoStack.append(state)
        state = next
        onChanged?()
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    @discardableResult
    func render(in context: CGContext, size: NSSize, sourceImage: CGImage? = nil) -> Bool {
        var complete = true
        for annotation in annotations {
            if !renderAnnotation(annotation, in: context, size: size, sourceImage: sourceImage) {
                complete = false
            }
        }
        return complete
    }

    /// Render a single annotation — used for the in-progress drag preview so it
    /// goes through the same code path as committed annotations.
    func render(_ annotation: Annotation, in context: CGContext, size: NSSize, sourceImage: CGImage? = nil) {
        renderAnnotation(annotation, in: context, size: size, sourceImage: sourceImage)
    }

    @discardableResult
    private func renderAnnotation(_ annotation: Annotation, in context: CGContext, size: NSSize, sourceImage: CGImage? = nil) -> Bool {
        switch annotation.type {
        case .rectangle:
            context.setStrokeColor(annotation.color.cgColor)
            context.setLineWidth(annotation.lineWidth)
            context.stroke(annotation.rect)
        case .ellipse:
            context.setStrokeColor(annotation.color.cgColor)
            context.setLineWidth(annotation.lineWidth)
            context.strokeEllipse(in: annotation.rect)
        case .line:
            guard let start = annotation.startPoint, let end = annotation.endPoint else { return false }
            context.setStrokeColor(annotation.color.cgColor)
            context.setLineWidth(annotation.lineWidth)
            context.beginPath()
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()
        case .arrow:
            guard let start = annotation.startPoint, let end = annotation.endPoint else { return false }
            context.setStrokeColor(annotation.color.cgColor)
            context.setFillColor(annotation.color.cgColor)
            context.setLineWidth(annotation.lineWidth)
            context.beginPath()
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()
            context.addPath(Self.arrowhead(from: start, to: end, lineWidth: annotation.lineWidth))
            context.fillPath()
        case .freehand:
            guard let points = annotation.points, points.count >= 2 else { return false }
            context.setStrokeColor(annotation.color.cgColor)
            context.setLineWidth(annotation.lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.beginPath()
            context.move(to: points[0])
            for i in 1..<points.count {
                context.addLine(to: points[i])
            }
            context.strokePath()
        case .text:
            guard let text = annotation.text, let fontSize = annotation.fontSize else { return false }
            let font = NSFont.systemFont(ofSize: fontSize)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: annotation.color,
            ]
            let attrString = NSAttributedString(string: text, attributes: attrs)
            let nsContext = NSGraphicsContext(cgContext: context, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            attrString.draw(at: annotation.rect.origin)
            NSGraphicsContext.restoreGraphicsState()
        case .blur:
            return renderBlur(annotation, in: context, sourceImage: sourceImage)
        case .redact:
            // Redactions must remain fully opaque in every output format. Do
            // not derive this color from the annotation palette or source.
            context.setFillColor(NSColor.black.cgColor)
            context.fill(annotation.rect.integral)
        case .stepBadge:
            guard let text = annotation.text else { return false }
            context.setFillColor(annotation.color.cgColor)
            context.fillEllipse(in: annotation.rect)
            let fontSize = annotation.fontSize ?? annotation.rect.height * 0.55
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: fontSize),
                .foregroundColor: NSColor.white,
            ]
            let attrString = NSAttributedString(string: text, attributes: attrs)
            let textSize = attrString.size()
            let origin = NSPoint(
                x: annotation.rect.midX - textSize.width / 2,
                y: annotation.rect.midY - textSize.height / 2
            )
            let nsContext = NSGraphicsContext(cgContext: context, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            attrString.draw(at: origin)
            NSGraphicsContext.restoreGraphicsState()
        }
        return true
    }

    private static func arrowhead(from start: CGPoint, to end: CGPoint, lineWidth: CGFloat) -> CGPath {
        let size = max(10, lineWidth * 5)
        let angle = atan2(end.y - start.y, end.x - start.x)
        let spreadAngle: CGFloat = .pi / 6  // 30 degrees

        let left = CGPoint(
            x: end.x - size * cos(angle - spreadAngle),
            y: end.y - size * sin(angle - spreadAngle)
        )
        let right = CGPoint(
            x: end.x - size * cos(angle + spreadAngle),
            y: end.y - size * sin(angle + spreadAngle)
        )

        let path = CGMutablePath()
        path.move(to: end)
        path.addLine(to: left)
        path.addLine(to: right)
        path.closeSubpath()
        return path
    }

    private func renderBlur(_ annotation: Annotation, in context: CGContext, sourceImage: CGImage?) -> Bool {
        guard let sourceImage else { return false }
        let bounds = CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height)
        let rect = annotation.rect.integral.intersection(bounds)
        guard !rect.isEmpty else { return true }
        // Start opaque even when filtering cannot produce a preview.
        context.setFillColor(NSColor.black.cgColor)
        context.fill(rect)
        guard let crop = sourceImage.cropping(to: rect) else { return false }

        var input = CIImage(cgImage: crop)
        let redactions = annotations.filter { $0.type == .redact }
            .map { $0.rect.integral.intersection(rect) }.filter { !$0.isEmpty }
        for mask in redactions {
            // Core Image uses bottom-left coordinates within the cropped patch.
            let local = CGRect(x: mask.minX - rect.minX, y: rect.maxY - mask.maxY,
                               width: mask.width, height: mask.height)
            input = CIImage(color: .black).cropped(to: local).composited(over: input)
        }
        let filtered = input.clampedToExtent().applyingFilter("CIPixellate", parameters: [
            kCIInputScaleKey: max(max(rect.width, rect.height) / 10, 2)
        ])
        guard let patch = Self.ciContext.createCGImage(filtered, from: input.extent) else { return false }

        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(patch, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
        for mask in redactions { context.fill(mask) }
        return true
    }

    /// Composites annotations onto a CGImage, returning a new image.
    func composite(onto image: CGImage) -> CGImage? {
        // Nothing to draw — return the original instead of doing a full-size
        // off-screen copy. Cache the result so repeated output actions (e.g.
        // Copy then Save) don't re-composite.
        guard !annotations.isEmpty else { return image }
        if let cached = compositeCache { return cached }

        let width = image.width
        let height = image.height
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: fullRect)

        // Annotations are stored in view coordinates (origin top-left).
        // CGContext for the image has origin bottom-left. Flip it.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)

        guard render(in: context, size: NSSize(width: width, height: height), sourceImage: image) else { return nil }

        let result = context.makeImage()
        compositeCache = result
        return result
    }

    /// Applies a top-left-origin crop after annotations are flattened. The
    /// original capture and annotation model remain unchanged.
    func composite(onto image: CGImage, croppedTo cropRect: NSRect?) -> CGImage? {
        guard let flattened = composite(onto: image) else { return nil }
        guard let cropRect else { return flattened }
        let imageBounds = NSRect(x: 0, y: 0, width: image.width, height: image.height)
        let rect = cropRect.standardized.integral.intersection(imageBounds)
        guard !rect.isNull, !rect.isEmpty else { return nil }
        return flattened.cropping(to: rect)
    }
}
