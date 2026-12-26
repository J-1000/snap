import XCTest
import AppKit
import CoreGraphics
import Carbon.HIToolbox
@testable import Snap

final class HotKeyManagerTests: XCTestCase {
    private let cmdShiftAlt: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate]
    private var areaKey: CGKeyCode { HotKeyManager.HotKey.areaCapture.keyCode }
    private var fullScreenKey: CGKeyCode { HotKeyManager.HotKey.fullScreenCapture.keyCode }

    func testAreaCaptureExactMatch() {
        XCTAssertEqual(HotKeyManager.matchedAction(keyCode: areaKey, flags: cmdShiftAlt), .area)
    }

    func testFullScreenCaptureExactMatch() {
        XCTAssertEqual(HotKeyManager.matchedAction(keyCode: fullScreenKey, flags: cmdShiftAlt), .fullScreen)
    }

    @MainActor
    func testExistingBindingReachesShortcutRecorderAndResumesAfterFocusLeaves() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let recorder = ShortcutRecorder(shortcut: .areaCapture)
        window.contentView = recorder
        var recorded: HotKeyManager.HotKey?
        recorder.onShortcutRecorded = { recorded = $0 }
        XCTAssertTrue(window.makeFirstResponder(recorder))

        let binding = PreferencesManager.shared.fullScreenCaptureShortcut
        func action() -> HotKeyManager.Action? {
            HotKeyManager.captureAction(keyCode: binding.keyCode, flags: binding.modifiers,
                                        firstResponder: window.firstResponder)
        }
        XCTAssertNil(action())
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.command, .option, .shift], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "#", charactersIgnoringModifiers: "#", isARepeat: false,
            keyCode: binding.keyCode))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        XCTAssertEqual(recorded, binding)
        XCTAssertNotNil(HotKeyManager.validationError(for: try XCTUnwrap(recorded), conflictingWith: binding))
        XCTAssertEqual(action(), .fullScreen)
    }

    func testSupersetModifiersAreRejected() {
        let withControl: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
        XCTAssertNil(HotKeyManager.matchedAction(keyCode: areaKey, flags: withControl))
    }

    func testMissingModifierIsRejected() {
        let withoutAlt: CGEventFlags = [.maskCommand, .maskShift]
        XCTAssertNil(HotKeyManager.matchedAction(keyCode: areaKey, flags: withoutAlt))
    }

    func testWrongKeyIsPassedThrough() {
        XCTAssertNil(HotKeyManager.matchedAction(keyCode: 0, flags: cmdShiftAlt))
    }

    func testIrrelevantFlagsAreIgnored() {
        // Caps lock and other non-modifier flags must not affect matching.
        let withCaps: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskAlphaShift]
        XCTAssertEqual(HotKeyManager.matchedAction(keyCode: areaKey, flags: withCaps), .area)
    }

    func testCustomShortcutsAreMatched() {
        let area = HotKeyManager.HotKey(
            keyCode: CGKeyCode(kVK_ANSI_A),
            modifiers: [.maskCommand, .maskControl]
        )
        let full = HotKeyManager.HotKey(
            keyCode: CGKeyCode(kVK_ANSI_F),
            modifiers: [.maskAlternate, .maskControl]
        )

        XCTAssertEqual(
            HotKeyManager.matchedAction(
                keyCode: area.keyCode,
                flags: area.modifiers,
                areaShortcut: area,
                fullScreenShortcut: full
            ),
            .area
        )
        XCTAssertEqual(
            HotKeyManager.matchedAction(
                keyCode: full.keyCode,
                flags: full.modifiers,
                areaShortcut: area,
                fullScreenShortcut: full
            ),
            .fullScreen
        )
    }

    func testDuplicateAndSystemScreenshotShortcutsAreRejected() {
        let duplicate = HotKeyManager.HotKey.areaCapture
        XCTAssertNotNil(
            HotKeyManager.validationError(for: duplicate, conflictingWith: duplicate)
        )

        let systemScreenshot = HotKeyManager.HotKey(
            keyCode: CGKeyCode(kVK_ANSI_4),
            modifiers: [.maskCommand, .maskShift]
        )
        XCTAssertNotNil(
            HotKeyManager.validationError(for: systemScreenshot, conflictingWith: nil)
        )

        let typingShortcut = HotKeyManager.HotKey(
            keyCode: CGKeyCode(kVK_ANSI_A),
            modifiers: [.maskShift]
        )
        XCTAssertNotNil(
            HotKeyManager.validationError(for: typingShortcut, conflictingWith: nil)
        )
    }

    func testShortcutDisplayUsesStandardModifierGlyphs() {
        XCTAssertEqual(HotKeyManager.HotKey.areaCapture.displayString, "⌥⇧⌘4")
    }
}
