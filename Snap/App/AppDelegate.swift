import AppKit

extension ProcessInfo {
    var isRunningSnapTests: Bool {
        environment["XCTestConfigurationFilePath"] != nil ||
            arguments.contains { $0.hasPrefix("--ui-testing-") }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBarController: StatusBarController?
    private let hotKeyManager = HotKeyManager()
    let captureEngine = CaptureEngine()
    private var annotationWindows: [ObjectIdentifier: AnnotationWindow] = [:]
    private var captureHUD: CaptureHUD?
    private var pinnedScreenshotWindows: [UUID: PinnedScreenshotWindow] = [:]
    private var isShowingPermissionAlert = false
    enum RecognitionMode { case text, qrCode }
    private var pendingRecognition: RecognitionMode?
    private var activeRecognitionID: UUID?
    private var delayedCaptureWorkItem: DispatchWorkItem?
    private var isPresentingWindowPicker = false
    private var uiTestingPreferencesWindow: PreferencesWindow?

    private var historyStore: CaptureHistoryStore?
    private let capturePasteboard: NSPasteboard

    init(historyStore: CaptureHistoryStore? = nil, capturePasteboard: NSPasteboard = .general) {
        self.historyStore = historyStore
        self.capturePasteboard = capturePasteboard
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if launchUITestingSurfaceIfRequested() {
            return
        }
        // App-hosted unit tests launch Snap before loading the test bundle.
        // Keep that host inert: tests must not install a global event tap,
        // prompt for Screen Recording permission, or create menu-bar UI.
        guard !ProcessInfo.processInfo.isRunningSnapTests else { return }

        historyStore = .shared
        statusBarController = StatusBarController()
        captureEngine.onScrollingChanged = { [weak self] active in
            self?.statusBarController?.setScrolling(active)
        }

        captureEngine.onImageCaptured = { [weak self] image, scaleFactor, selectionRect in
            self?.handleCapturedImage(image, scaleFactor: scaleFactor, selectionRect: selectionRect)
        }

        captureEngine.onError = { [weak self] error in
            NSLog("Snap capture error: \(error.localizedDescription)")
            self?.pendingRecognition = nil
            if !ScreenCapture.hasScreenRecordingPermission() {
                self?.presentScreenRecordingPermissionAlert()
            } else {
                OutputManager.showFailure("Capture failed: \(error.localizedDescription)")
            }
        }

        captureEngine.onCancel = { [weak self] in
            self?.pendingRecognition = nil
        }

        hotKeyManager.onAreaCapture = { [weak self] in
            self?.startAreaCapture()
        }
        hotKeyManager.onFullScreenCapture = { [weak self] in
            self?.startFullScreenCapture()
        }
        if !hotKeyManager.start() {
            HotKeyManager.requestAccessibilityPermission()
        }

        // Prime Screen Recording permission on first launch so the system adds
        // Snap to the Privacy list before the first capture.
        if !ScreenCapture.hasScreenRecordingPermission() {
            ScreenCapture.requestScreenRecordingPermission()
        }
    }

    /// UI tests launch real production views without installing global event
    /// taps or prompting for Screen Recording / Accessibility permission.
    private func launchUITestingSurfaceIfRequested() -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard let mode = arguments.first(where: { $0.hasPrefix("--ui-testing-") }) else {
            return false
        }
        switch mode {
        case "--ui-testing-preferences":
            let controller = PreferencesWindow()
            uiTestingPreferencesWindow = controller
            controller.showWindow(nil)
        case "--ui-testing-editor":
            let image = Self.uiTestingImage()
            showAnnotationWindow(image: image, scaleFactor: 1)
        case "--ui-testing-capture":
            handleCapturedImage(Self.uiTestingImage())
        case "--ui-testing-hud":
            showCaptureHUD(image: Self.uiTestingImage(), scaleFactor: 1, selectionRect: nil)
        case "--ui-testing-overlay":
            captureEngine.startAreaSelection()
        default:
            return false
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    private static func uiTestingImage() -> CGImage {
        let context = CGContext(
            data: nil,
            width: 640,
            height: 400,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(NSColor.windowBackgroundColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
        context.setFillColor(NSColor.controlAccentColor.cgColor)
        context.fill(CGRect(x: 80, y: 80, width: 220, height: 140))
        return context.makeImage()!
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard !ProcessInfo.processInfo.isRunningSnapTests,
              !hotKeyManager.isRunning,
              HotKeyManager.hasAccessibilityPermission else {
            return
        }
        hotKeyManager.start()
    }

    private func presentScreenRecordingPermissionAlert() {
        guard !isShowingPermissionAlert else { return }
        isShowingPermissionAlert = true
        let alert = NSAlert()
        alert.messageText = "Screen Recording Permission Needed"
        alert.informativeText = "Snap needs Screen Recording permission to capture your screen.\n\nEnable it in System Settings ▸ Privacy & Security ▸ Screen Recording, then try again."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        isShowingPermissionAlert = false
        if response == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func startAreaCapture() {
        guard !captureEngine.isActive, !isPresentingWindowPicker else { return }
        cancelDelayedCapture()
        captureEngine.startAreaSelection()
    }

    func startFullScreenCapture() {
        guard !isPresentingWindowPicker, let screen = NSScreen.screens.first else { return }
        cancelDelayedCapture()
        captureEngine.captureFullScreen(screen)
    }

    func startDelayedFullScreenCapture() {
        guard delayedCaptureWorkItem == nil, !captureEngine.isActive else { return }
        OutputManager.showNotification(title: "Snap", text: "Capturing full screen in 5 seconds…")
        let item = DispatchWorkItem { [weak self] in
            self?.delayedCaptureWorkItem = nil
            self?.startFullScreenCapture()
        }
        delayedCaptureWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: item)
    }

    func startTextCapture() {
        startRecognition(.text)
    }

    func startQRCodeCapture() {
        startRecognition(.qrCode)
    }

    private func startRecognition(_ mode: RecognitionMode) {
        guard !captureEngine.isActive, !isPresentingWindowPicker else { return }
        cancelDelayedCapture()
        activeRecognitionID = nil
        pendingRecognition = mode
        captureEngine.startAreaSelection()
    }

    func startScrollingCapture() {
        guard !captureEngine.isActive, !isPresentingWindowPicker else { return }
        cancelDelayedCapture()
        captureEngine.startAreaSelection(scrolling: true)
    }

    func startWindowCapture() {
        guard !captureEngine.isActive, !isPresentingWindowPicker else { return }
        cancelDelayedCapture()
        isPresentingWindowPicker = true
        Task {
            defer { isPresentingWindowPicker = false }
            do {
                let windows = try await ScreenCapture.availableWindows()
                guard let selection = WindowCapturePicker.chooseWindow(from: windows) else { return }
                captureEngine.captureWindow(selection.window, options: selection.options)
            } catch {
                if !ScreenCapture.hasScreenRecordingPermission() {
                    presentScreenRecordingPermissionAlert()
                } else {
                    OutputManager.showFailure("Could not list windows: \(error.localizedDescription)")
                }
            }
        }
    }

    func repeatLastAreaCapture() {
        guard !isPresentingWindowPicker else { return }
        cancelDelayedCapture()
        if !captureEngine.repeatLastAreaCapture() {
            OutputManager.showFailure("Capture an area once before using Repeat Last Area")
        }
    }

    private func cancelDelayedCapture() {
        delayedCaptureWorkItem?.cancel()
        delayedCaptureWorkItem = nil
    }

    /// Vision can finish out of order or after a copy in another app.
    func recognitionCompletion(for mode: RecognitionMode) -> @MainActor @Sendable (String?) -> Void {
        let id = UUID()
        activeRecognitionID = id
        let changeCount = capturePasteboard.changeCount
        return { [weak self] result in
            guard let self, self.activeRecognitionID == id else { return }
            self.activeRecognitionID = nil
            let pasteboard = self.capturePasteboard
            guard pasteboard.changeCount == changeCount else { return }
            guard let result, !result.isEmpty else {
                OutputManager.showFailure(mode == .text ? "No text found" : "No QR code found")
                return
            }
            pasteboard.clearContents()
            if pasteboard.setString(result, forType: .string) {
                self.confirm(mode == .text ? "Text copied to clipboard" : "QR code payload copied")
            } else {
                OutputManager.showFailure(mode == .text ? "Could not copy recognized text" : "Could not copy the QR code payload")
            }
        }
    }

    func handleCapturedImage(_ image: CGImage, scaleFactor: CGFloat = 1.0, showUI: Bool = true, selectionRect: NSRect? = nil) {
        activeRecognitionID = nil
        if let mode = pendingRecognition {
            pendingRecognition = nil
            let completion = recognitionCompletion(for: mode)
            switch mode {
            case .text: TextRecognizer.recognize(in: image, completion: completion)
            case .qrCode: QRCodeRecognizer.recognize(in: image, completion: completion)
            }
            return
        }
        if PreferencesManager.shared.reviewBeforeOutput {
            if showUI {
                showAnnotationWindow(image: image, scaleFactor: scaleFactor, selectionRect: selectionRect, requiresApproval: true)
            }
            return
        }
        OutputManager.cacheLastCapture(image, scaleFactor: scaleFactor)
        performAutomaticOutputs(image, scaleFactor: scaleFactor, showUI: showUI)
        if showUI {
            if PreferencesManager.shared.openEditorAfterCapture {
                showAnnotationWindow(image: image, scaleFactor: scaleFactor, selectionRect: selectionRect)
            } else {
                // Otherwise show the post-capture HUD so the shot and the editor
                // are always reachable, even after an automatic copy/save.
                showCaptureHUD(image: image, scaleFactor: scaleFactor, selectionRect: selectionRect)
            }
        }
    }

    private func performAutomaticOutputs(_ image: CGImage, scaleFactor: CGFloat, showUI: Bool) {
        historyStore?.record(image, scaleFactor: scaleFactor)
        let prefs = PreferencesManager.shared
        var automaticConfirmations: [String] = []

        if prefs.copyToClipboardAfterCapture {
            if OutputManager.copyToClipboard(image, scaleFactor: scaleFactor, pasteboard: capturePasteboard) {
                automaticConfirmations.append("Copied to clipboard")
            } else if showUI {
                OutputManager.showFailure("Copy failed")
            }
        }

        if prefs.autoSaveAfterCapture {
            if let url = OutputManager.saveToDefaultLocation(image, scaleFactor: scaleFactor) {
                automaticConfirmations.append("Saved to \(url.lastPathComponent)")
            } else if showUI {
                OutputManager.showFailure("Auto-save failed")
            }
        }
        if showUI, !automaticConfirmations.isEmpty {
            confirm(automaticConfirmations.joined(separator: " • "))
        }
    }

    private func showCaptureHUD(image: CGImage, scaleFactor: CGFloat, selectionRect: NSRect?) {
        let captureScreen = selectionRect.flatMap { rect in
            NSScreen.screens.first { $0.frame.intersects(rect) }
        } ?? NSScreen.screens.first
        let hud = CaptureHUD(image: image, screen: captureScreen)
        hud.onAnnotate = { [weak self] in
            self?.showAnnotationWindow(image: image, scaleFactor: scaleFactor, selectionRect: selectionRect)
        }
        hud.onCopy = { [weak self] in
            if OutputManager.copyToClipboard(image, scaleFactor: scaleFactor) {
                self?.confirm("Copied to clipboard")
            } else {
                OutputManager.showFailure("Copy failed")
            }
        }
        hud.onSave = { [weak self] in
            if let url = OutputManager.saveToDefaultLocation(image, scaleFactor: scaleFactor) {
                self?.confirm("Saved to \(url.lastPathComponent)")
            } else {
                OutputManager.showFailure("Save failed")
            }
        }
        hud.onPin = { [weak self] in
            self?.pinScreenshot(image, scaleFactor: scaleFactor, screen: captureScreen)
        }
        hud.onDismiss = { [weak self] in self?.captureHUD = nil }
        captureHUD = hud
        hud.present()
    }

    /// Keep a window of `size` fully on screen within `area`, pinning to the
    /// min edge when the window is larger than the available space.
    static func clampOrigin(_ origin: NSPoint, size: NSSize, into area: NSRect) -> NSPoint {
        var x = origin.x
        var y = origin.y
        x = size.width <= area.width ? min(max(x, area.minX), area.maxX - size.width) : area.minX
        y = size.height <= area.height ? min(max(y, area.minY), area.maxY - size.height) : area.minY
        return NSPoint(x: x, y: y)
    }

    @discardableResult
    func showAnnotationWindow(image: CGImage, scaleFactor: CGFloat, selectionRect: NSRect? = nil,
                              requiresApproval: Bool = false) -> AnnotationWindow? {
        let targetScreen = selectionRect.flatMap { rect in
            NSScreen.screens.first { $0.frame.intersects(rect) }
        } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen = targetScreen else {
            OutputManager.showFailure("No display is available for the annotation editor")
            return nil
        }
        let editorScaleFactor = AnnotationWindow.fittedScaleFactor(
            for: image,
            captureScaleFactor: scaleFactor,
            availableSize: screen.visibleFrame.size
        )
        let size = AnnotationWindow.contentSize(for: image, scaleFactor: editorScaleFactor)

        let proposed: NSPoint
        if let sel = selectionRect {
            // Align the image canvas (which sits above the action toolbar) with
            // the on-screen selection so the editor opens where you captured.
            proposed = NSPoint(x: sel.minX, y: sel.minY - ActionToolbar.height)
        } else {
            proposed = NSPoint(x: screen.frame.midX - size.width / 2,
                               y: screen.frame.midY - size.height / 2)
        }
        let origin = Self.clampOrigin(proposed, size: size, into: screen.visibleFrame)

        let window = AnnotationWindow(
            image: image,
            captureScaleFactor: scaleFactor,
            displayScaleFactor: editorScaleFactor,
            origin: origin
        )

        if requiresApproval {
            window.actionToolbar.onApprove = { [weak self, weak window] in
                guard let self, let window, window.actionToolbar.onApprove != nil,
                      let output = self.flattenedOutput(from: window) else { return }
                window.actionToolbar.onApprove = nil
                self.configureOutputActions(for: window)
                self.performAutomaticOutputs(output, scaleFactor: window.captureScaleFactor, showUI: true)
            }
        } else {
            configureOutputActions(for: window)
        }
        window.onClose = { [weak self, weak window] in
            guard let window else { return }
            self?.dismissAnnotationWindow(window)
        }

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        annotationWindows[ObjectIdentifier(window)] = window
        return window
    }

    private func configureOutputActions(for window: AnnotationWindow) {
        window.onCopy = { [weak self, weak window] in
            guard let self, let window else { return }
            guard let output = self.flattenedOutput(from: window) else { return }
            if OutputManager.copyToClipboard(output, scaleFactor: window.captureScaleFactor) {
                self.confirm("Copied to clipboard")
                self.dismissAnnotationWindow(window)
            } else {
                OutputManager.showFailure("Copy failed")
            }
        }
        window.onSave = { [weak self, weak window] in
            guard let self, let window else { return }
            guard let output = self.flattenedOutput(from: window) else { return }
            if let url = OutputManager.saveToDefaultLocation(output, scaleFactor: window.captureScaleFactor) {
                self.confirm("Saved to \(url.lastPathComponent)")
                self.dismissAnnotationWindow(window)
            } else {
                OutputManager.showFailure("Save failed")
            }
        }
        window.onSaveAs = { [weak self, weak window] in
            guard let self, let window else { return }
            guard let output = self.flattenedOutput(from: window) else { return }
            OutputManager.saveWithDialog(output, scaleFactor: window.captureScaleFactor)
        }
        window.onReverseSearch = { [weak self, weak window] in
            guard let self, let window else { return }
            guard let output = self.flattenedOutput(from: window) else { return }
            if OutputManager.reverseImageSearch(
                output,
                scaleFactor: window.captureScaleFactor
            ) {
                self.dismissAnnotationWindow(window)
            } else {
                OutputManager.showFailure("Reverse image search failed")
            }
        }
        window.onPrint = { [weak self, weak window] in
            guard let self, let window else { return }
            guard let output = self.flattenedOutput(from: window) else { return }
            _ = OutputManager.printImage(output)
        }
        window.onShare = { [weak self, weak window] in
            guard let self, let window else { return }
            guard let output = self.flattenedOutput(from: window) else { return }
            let nsImage = NSImage(cgImage: output, size: NSSize(width: output.width, height: output.height))
            let picker = NSSharingServicePicker(items: [nsImage])
            let anchor = window.actionToolbar
            picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        }
    }

    /// Composite the editor's annotations onto the capture (or return the
    /// capture unchanged) and refresh the last-capture cache once.
    private func flattenedOutput(from window: AnnotationWindow) -> CGImage? {
        // A modal error would interrupt mouse tracking before the edit can finish.
        guard !window.annotationView.hasActiveDrag else { return nil }
        guard let output = window.outputImage() else {
            OutputManager.showFailure("Could not render the edited screenshot. Your edits are still open.")
            return nil
        }
        OutputManager.cacheLastCapture(output, scaleFactor: window.captureScaleFactor)
        return output
    }

    /// Confirm an output action: a notification when enabled, otherwise a brief
    /// status-item flash so copy/save always acknowledge.
    private func confirm(_ text: String) {
        if PreferencesManager.shared.showNotifications {
            OutputManager.showNotification(title: "Snap", text: text)
        } else {
            statusBarController?.flashSuccess()
        }
    }

    private func dismissAnnotationWindow(_ window: AnnotationWindow) {
        window.close()
        annotationWindows.removeValue(forKey: ObjectIdentifier(window))
    }

    @objc func saveScreenshot() {
        guard let image = OutputManager.lastCapturedImage else { return }
        if let url = OutputManager.saveToDefaultLocation(image, scaleFactor: OutputManager.lastCapturedScaleFactor) {
            confirm("Saved to \(url.lastPathComponent)")
        } else {
            OutputManager.showFailure("Save failed")
        }
    }

    @objc func saveScreenshotAs() {
        guard let image = OutputManager.lastCapturedImage else { return }
        OutputManager.saveWithDialog(image, scaleFactor: OutputManager.lastCapturedScaleFactor)
    }

    @objc func pinLastScreenshot() {
        guard let image = OutputManager.lastCapturedImage else {
            OutputManager.showFailure("Take a screenshot before pinning it")
            return
        }
        pinScreenshot(
            image,
            scaleFactor: OutputManager.lastCapturedScaleFactor,
            screen: NSScreen.main ?? NSScreen.screens.first
        )
    }

    func pinScreenshot(_ image: CGImage, scaleFactor: CGFloat, screen: NSScreen?) {
        let id = UUID()
        let window = PinnedScreenshotWindow(image: image, scaleFactor: scaleFactor, screen: screen)
        window.onCopy = { [weak self, weak window] in
            guard let self, let window else { return }
            if OutputManager.copyToClipboard(window.capturedImage, scaleFactor: window.captureScaleFactor) {
                self.confirm("Pinned screenshot copied")
            } else {
                OutputManager.showFailure("Copy failed")
            }
        }
        window.onSave = { [weak self, weak window] in
            guard let self, let window else { return }
            if let url = OutputManager.saveToDefaultLocation(
                window.capturedImage,
                scaleFactor: window.captureScaleFactor
            ) {
                self.confirm("Saved to \(url.lastPathComponent)")
            } else {
                OutputManager.showFailure("Save failed")
            }
        }
        window.onClose = { [weak self] in self?.pinnedScreenshotWindows[id] = nil }
        pinnedScreenshotWindows[id] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
