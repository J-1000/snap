import XCTest
@testable import Snap

@MainActor
final class CaptureHistoryStoreTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SnapHistoryTests-\(UUID().uuidString)", isDirectory: true)

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testDisabledHistoryDoesNotWriteCapture() {
        let store = CaptureHistoryStore(directory: directory, isEnabled: { false })

        XCTAssertNil(store.record(makeImage(width: 12, height: 8), scaleFactor: 2))
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testOpeningDisabledStoreRemovesPreviouslyRetainedHistory() {
        let enabled = CaptureHistoryStore(directory: directory, isEnabled: { true })
        enabled.record(makeImage(width: 12, height: 8), scaleFactor: 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))

        let disabled = CaptureHistoryStore(directory: directory, isEnabled: { false })

        XCTAssertTrue(disabled.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testHistoryPersistsImagesAndEnforcesLimit() {
        let store = CaptureHistoryStore(
            directory: directory,
            maximumEntryCount: 2,
            isEnabled: { true }
        )
        store.record(makeImage(width: 10, height: 8), scaleFactor: 2)
        store.record(makeImage(width: 20, height: 12), scaleFactor: 1)
        store.record(makeImage(width: 30, height: 16), scaleFactor: 1)

        XCTAssertEqual(store.entries.map(\.pixelWidth), [30, 20])
        XCTAssertNotNil(store.image(for: store.entries[0]))

        let reloaded = CaptureHistoryStore(
            directory: directory,
            maximumEntryCount: 2,
            isEnabled: { true }
        )
        XCTAssertEqual(reloaded.entries.map(\.pixelWidth), [30, 20])
    }

    func testOpeningPopulatedHistoryLaysOutEachThumbnail() throws {
        let store = CaptureHistoryStore(directory: directory, isEnabled: { true })
        store.record(makeImage(width: 40, height: 24), scaleFactor: 1)
        store.record(makeImage(width: 80, height: 48), scaleFactor: 2)

        let controller = CaptureHistoryWindowController(store: store)
        defer { controller.close() }
        controller.showWindow(nil)
        let content = try XCTUnwrap(controller.window?.contentView)
        content.layoutSubtreeIfNeeded()

        let previews = descendants(of: content, matching: NSImageView.self)
        XCTAssertEqual(previews.count, 2)
        for preview in previews {
            XCTAssertNotNil(preview.image)
            XCTAssertFalse(preview.frame.isEmpty)
        }
    }

    func testOpenHistoryAndPreferencesTrackExternalChanges() throws {
        var enabled = true
        let store = CaptureHistoryStore(directory: directory, isEnabled: { enabled })
        let history = CaptureHistoryWindowController(store: store)
        let preferences = PreferencesWindow(historyStore: store)
        defer {
            history.close()
            preferences.close()
        }
        history.showWindow(nil)
        preferences.showWindow(nil)
        let content = try XCTUnwrap(history.window?.contentView)
        let settings = try XCTUnwrap(preferences.window?.contentView)
        let clear = try XCTUnwrap(descendants(of: settings, matching: NSButton.self)
            .first { $0.title == "Clear Capture History…" })
        func previews() -> [NSImage] {
            descendants(of: content, matching: NSImageView.self).compactMap(\.image)
        }

        XCTAssertFalse(clear.isEnabled)
        let image = makeImage(width: 640, height: 480)
        let entry = try XCTUnwrap(store.record(image, scaleFactor: 2))
        XCTAssertTrue(clear.isEnabled)
        let preview = try XCTUnwrap(previews().first)
        XCTAssertLessThanOrEqual(try XCTUnwrap(preview.representations.first).pixelsWide, 200)
        XCTAssertEqual(store.image(for: entry)?.width, 640)

        store.remove(entry)
        XCTAssertTrue(previews().isEmpty)
        XCTAssertFalse(clear.isEnabled)
        store.record(image, scaleFactor: 2)
        XCTAssertEqual(previews().count, 1)
        XCTAssertTrue(store.clear())
        XCTAssertTrue(previews().isEmpty)
        XCTAssertFalse(clear.isEnabled)

        store.record(image, scaleFactor: 2)
        enabled = false
        store.historyPreferenceChanged()
        XCTAssertTrue(previews().isEmpty)
        XCTAssertFalse(clear.isEnabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testClosedHistoryDropsRowsUntilReopened() throws {
        let store = CaptureHistoryStore(directory: directory, isEnabled: { true })
        let history = CaptureHistoryWindowController(store: store)
        store.record(makeImage(width: 20, height: 20), scaleFactor: 1)
        history.showWindow(nil)
        let content = try XCTUnwrap(history.window?.contentView)
        XCTAssertEqual(descendants(of: content, matching: NSImageView.self).count, 1)
        history.close()
        store.record(makeImage(width: 40, height: 40), scaleFactor: 1)
        XCTAssertTrue(descendants(of: content, matching: NSImageView.self).isEmpty)
        history.showWindow(nil)
        defer { history.close() }
        XCTAssertEqual(descendants(of: content, matching: NSImageView.self).count, 2)
    }

    private func descendants<T: NSView>(of view: NSView, matching type: T.Type) -> [T] {
        view.subviews.flatMap { child in
            if let match = child as? T { return [match] }
            return descendants(of: child, matching: type)
        }
    }

    func testMissingOrCorruptIndexDoesNotRetainUnlistedPNGs() throws {
        let index = directory.appendingPathComponent("index.json")
        for corrupt in [false, true] {
            let store = CaptureHistoryStore(directory: directory, maximumEntryCount: 2, isEnabled: { true })
            store.record(makeImage(width: 12, height: 8), scaleFactor: 1)
            if corrupt {
                try Data("incomplete".utf8).write(to: index)
            } else {
                try FileManager.default.removeItem(at: index)
            }
            let reopened = CaptureHistoryStore(directory: directory, maximumEntryCount: 2, isEnabled: { true })
            reopened.record(makeImage(width: 16, height: 10), scaleFactor: 1)
            let pngs = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".png") }
            XCTAssertEqual(pngs, reopened.entries.map(\.filename))
        }
    }

    func testRemoveAndClearDeleteStoredEntries() {
        let store = CaptureHistoryStore(directory: directory, isEnabled: { true })
        let first = store.record(makeImage(width: 10, height: 10), scaleFactor: 1)!
        store.record(makeImage(width: 20, height: 20), scaleFactor: 1)

        store.remove(first)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertNil(store.image(for: first))

        store.clear()
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testFailedDeletionCanBeRetriedAndBlocksFurtherRetention() throws {
        final class RefusingDeletion: FileManager, @unchecked Sendable {
            var refuse = false
            override func removeItem(at url: URL) throws {
                if refuse { throw CocoaError(.fileWriteNoPermission) }
                try super.removeItem(at: url)
            }
        }
        let fs = RefusingDeletion()
        var failures = [String]()
        let store = CaptureHistoryStore(directory: directory, maximumEntryCount: 1, fileManager: fs,
                                        reportFailure: { failures.append($0) }, isEnabled: { true })
        let image = makeImage(width: 12, height: 8)
        let entry = try XCTUnwrap(store.record(image, scaleFactor: 1))
        fs.refuse = true
        store.remove(entry)
        XCTAssertEqual(store.entries, [entry])
        XCTAssertFalse(store.clear())
        XCTAssertNil(store.record(image, scaleFactor: 1))
        XCTAssertEqual(failures.count, 3)
        XCTAssertNotNil(store.image(for: entry))
        let reopened = CaptureHistoryStore(directory: directory, fileManager: fs,
                                           reportFailure: { failures.append($0) }, isEnabled: { false })
        XCTAssertTrue(reopened.entries.isEmpty)
        XCTAssertTrue(reopened.canClear)
        fs.refuse = false
        XCTAssertTrue(reopened.clear())
        XCTAssertFalse(reopened.canClear)
        XCTAssertTrue(store.clear())
        XCTAssertTrue(store.entries.isEmpty)
    }

    private func makeImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}
