import AppKit

final class AnnotationWindow: NSWindow {
    let captureScaleFactor: CGFloat
    let capturedImage: CGImage
    let annotationView: AnnotationView
    let actionToolbar: ActionToolbar
    let editingToolbar: EditingToolbar
    let canvasScrollView: NSScrollView

    private let initialMagnification: CGFloat

    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onSaveAs: (() -> Void)?
    var onReverseSearch: (() -> Void)?
    var onPrint: (() -> Void)?
    var onShare: (() -> Void)?
    var onClose: (() -> Void)?

    /// Total window size in points for a capture, including the toolbar margins.
    static func contentSize(for image: CGImage, scaleFactor: CGFloat) -> NSSize {
        let s = max(scaleFactor, 1)
        return NSSize(
            width: max(
                CGFloat(image.width) / s + EditingToolbar.width,
                ActionToolbar.minimumWidth
            ),
            height: max(
                CGFloat(image.height) / s,
                EditingToolbar.minimumHeight
            ) + ActionToolbar.height
        )
    }

    /// Pixels-per-point scale that keeps the complete editor, including both
    /// toolbars, inside the available screen area. It never enlarges a capture
    /// beyond its native capture scale; oversized captures are zoomed out.
    static func fittedScaleFactor(
        for image: CGImage,
        captureScaleFactor: CGFloat,
        availableSize: NSSize
    ) -> CGFloat {
        let canvasWidth = max(availableSize.width - EditingToolbar.width, 1)
        let canvasHeight = max(availableSize.height - ActionToolbar.height, 1)
        return max(
            max(captureScaleFactor, 1),
            CGFloat(image.width) / canvasWidth,
            CGFloat(image.height) / canvasHeight
        )
    }

    init(
        image: CGImage,
        captureScaleFactor: CGFloat,
        displayScaleFactor: CGFloat,
        origin: NSPoint
    ) {
        self.capturedImage = image
        self.captureScaleFactor = captureScaleFactor
        self.annotationView = AnnotationView(image: image, captureScaleFactor: captureScaleFactor)
        self.actionToolbar = ActionToolbar()
        self.editingToolbar = EditingToolbar()
        self.canvasScrollView = NSScrollView()

        // The captured image is in physical pixels; lay the editor out in points
        // (pixels / scale) and let the Retina backing store render it crisply.
        let s = max(displayScaleFactor, 1)
        self.initialMagnification = 1 / s
        let imageWidth = CGFloat(image.width) / s
        let imageHeight = CGFloat(image.height) / s
        let editorHeight = max(imageHeight, EditingToolbar.minimumHeight)
        let windowWidth = max(imageWidth + EditingToolbar.width, ActionToolbar.minimumWidth)
        let windowHeight = editorHeight + ActionToolbar.height
        let contentRect = NSRect(origin: origin, size: NSSize(width: windowWidth, height: windowHeight))

        super.init(
            contentRect: contentRect,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )

        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true

        let container = NSView(frame: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight))

        // Action toolbar spans full width at bottom
        actionToolbar.frame = NSRect(x: 0, y: 0, width: windowWidth, height: ActionToolbar.height)
        actionToolbar.autoresizingMask = [.width]
        container.addSubview(actionToolbar)

        // Image canvas on the left, sized in points but with a pixel-resolution
        // coordinate system so drawing maps 1 image pixel to 1 device pixel and
        // mouse points convert straight to image-pixel coordinates.
        annotationView.frame = NSRect(x: 0, y: 0, width: image.width, height: image.height)
        canvasScrollView.frame = NSRect(
            x: 0,
            y: ActionToolbar.height,
            width: windowWidth - EditingToolbar.width,
            height: editorHeight
        )
        canvasScrollView.autoresizingMask = [.width, .height]
        canvasScrollView.documentView = annotationView
        canvasScrollView.drawsBackground = true
        canvasScrollView.backgroundColor = .black
        canvasScrollView.hasHorizontalScroller = true
        canvasScrollView.hasVerticalScroller = true
        canvasScrollView.autohidesScrollers = true
        canvasScrollView.allowsMagnification = true
        canvasScrollView.minMagnification = min(0.05, initialMagnification)
        canvasScrollView.maxMagnification = 8
        canvasScrollView.magnification = initialMagnification
        container.addSubview(canvasScrollView)

        // Editing toolbar on the right
        editingToolbar.frame = NSRect(
            x: windowWidth - EditingToolbar.width,
            y: ActionToolbar.height,
            width: EditingToolbar.width,
            height: editorHeight
        )
        editingToolbar.autoresizingMask = [.minXMargin, .height]
        container.addSubview(editingToolbar)

        contentView = container

        actionToolbar.onCopy = { [weak self] in self?.onCopy?() }
        actionToolbar.onSave = { [weak self] in self?.onSave?() }
        actionToolbar.onSaveAs = { [weak self] in self?.onSaveAs?() }
        actionToolbar.onReverseSearch = { [weak self] in self?.onReverseSearch?() }
        actionToolbar.onPrint = { [weak self] in self?.onPrint?() }
        actionToolbar.onShare = { [weak self] in self?.onShare?() }
        actionToolbar.onCrop = { [weak self] in
            guard let self else { return }
            if !self.annotationView.isCropping {
                self.editingToolbar.selectedTool = nil
            }
            self.annotationView.isCropping.toggle()
        }
        actionToolbar.onClearCrop = { [weak self] in self?.annotationView.clearCrop() }
        actionToolbar.onZoomOut = { [weak self] in self?.zoom(by: 0.8) }
        actionToolbar.onZoomToFit = { [weak self] in self?.zoomToFit() }
        actionToolbar.onZoomIn = { [weak self] in self?.zoom(by: 1.25) }
        actionToolbar.onClose = { [weak self] in self?.onClose?() }

        editingToolbar.onToolChanged = { [weak self] tool in
            self?.annotationView.currentTool = tool
            PreferencesManager.shared.lastTool = tool?.rawValue
        }
        editingToolbar.onColorChanged = { [weak self] color in
            self?.annotationView.currentColor = color
            self?.annotationView.recolorSelectedAnnotation(color)
            PreferencesManager.shared.lastAnnotationColorHex = color.hexString
        }
        editingToolbar.onLineWidthChanged = { [weak self] lineWidth in
            self?.annotationView.currentLineWidth = lineWidth
            PreferencesManager.shared.lastLineWidth = Double(lineWidth)
        }
        editingToolbar.onFontSizeChanged = { [weak self] fontSize in
            self?.annotationView.currentFontSize = fontSize
            PreferencesManager.shared.lastFontSize = Double(fontSize)
        }
        editingToolbar.onUndo = { [weak self] in
            self?.annotationView.annotationManager.undo()
        }
        editingToolbar.onRedo = { [weak self] in
            self?.annotationView.annotationManager.redo()
        }
        annotationView.onHistoryChanged = { [weak self] canUndo, canRedo in
            self?.editingToolbar.setHistoryAvailability(
                canUndo: canUndo,
                canRedo: canRedo
            )
        }
        annotationView.onSelectionChanged = { [weak self] annotation in
            guard let annotation else { return }
            self?.editingToolbar.selectedColor = annotation.color
        }
        annotationView.onCropChanged = { [weak self] cropRect, isActive in
            self?.actionToolbar.setCropState(active: isActive, hasCrop: cropRect != nil)
        }

        seedAnnotationStyle()
    }

    func outputImage() -> CGImage? {
        guard !annotationView.hasActiveDrag else { return nil }
        annotationView.commitActiveText()
        return annotationView.annotationManager.composite(
            onto: capturedImage,
            croppedTo: annotationView.cropRect
        )
    }

    private func zoom(by factor: CGFloat) {
        let target = min(
            max(canvasScrollView.magnification * factor, canvasScrollView.minMagnification),
            canvasScrollView.maxMagnification
        )
        let visible = canvasScrollView.documentVisibleRect
        canvasScrollView.setMagnification(
            target,
            centeredAt: NSPoint(x: visible.midX, y: visible.midY)
        )
    }

    private func zoomToFit() {
        canvasScrollView.setMagnification(
            initialMagnification,
            centeredAt: NSPoint(x: annotationView.bounds.midX, y: annotationView.bounds.midY)
        )
    }

    /// Restore the last-used color, stroke width, font size, and tool so the
    /// editor remembers your settings between captures.
    private func seedAnnotationStyle() {
        let prefs = PreferencesManager.shared
        let color = NSColor(hexString: prefs.lastAnnotationColorHex) ?? .systemRed
        annotationView.currentColor = color
        annotationView.currentLineWidth = CGFloat(prefs.lastLineWidth)
        annotationView.currentFontSize = CGFloat(prefs.lastFontSize)
        editingToolbar.selectedColor = color
        editingToolbar.selectedLineWidth = CGFloat(prefs.lastLineWidth)
        editingToolbar.selectedFontSize = CGFloat(prefs.lastFontSize)
        if let raw = prefs.lastTool, let tool = AnnotationType(rawValue: raw) {
            editingToolbar.selectedTool = tool
            annotationView.currentTool = tool
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // This menu-bar app has no Edit menu. Let the active field editor handle
        // text commands before the screenshot toolbar sees its Copy shortcut.
        if let editor = firstResponder as? NSTextView, editor.isFieldEditor,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": editor.selectAll(self)
            case "c": editor.copy(self)
            case "x": editor.cut(self)
            case "v": editor.paste(self)
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

extension NSColor {
    /// `#RRGGBBAA` representation, normalized through sRGB so catalog/dynamic
    /// colors archive without crashing on component access.
    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        let r = Int(round(c.redComponent * 255))
        let g = Int(round(c.greenComponent * 255))
        let b = Int(round(c.blueComponent * 255))
        let a = Int(round(c.alphaComponent * 255))
        return String(format: "#%02X%02X%02X%02X", r, g, b, a)
    }

    convenience init?(hexString: String) {
        var hex = hexString
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard let value = UInt32(hex, radix: 16) else { return nil }
        let r, g, b, a: CGFloat
        switch hex.count {
        case 6:
            r = CGFloat((value >> 16) & 0xFF) / 255
            g = CGFloat((value >> 8) & 0xFF) / 255
            b = CGFloat(value & 0xFF) / 255
            a = 1
        case 8:
            r = CGFloat((value >> 24) & 0xFF) / 255
            g = CGFloat((value >> 16) & 0xFF) / 255
            b = CGFloat((value >> 8) & 0xFF) / 255
            a = CGFloat(value & 0xFF) / 255
        default:
            return nil
        }
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }
}
