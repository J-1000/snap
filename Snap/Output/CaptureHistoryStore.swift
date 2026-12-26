import AppKit
import Combine
import ImageIO

struct CaptureHistoryEntry: Codable, Equatable, Identifiable {
    let id: UUID
    let createdAt: Date
    let filename: String
    let pixelWidth: Int
    let pixelHeight: Int
    let scaleFactor: CGFloat
}

/// Opt-in, local-only recent capture storage. The store writes PNG files and a
/// small JSON index under Application Support, and enforces a bounded count.
@MainActor
final class CaptureHistoryStore {
    static let shared = CaptureHistoryStore()

    private let directory: URL
    private let maximumEntryCount: Int
    let isEnabled: () -> Bool
    private let reportFailure: (String) -> Void
    private var needsRecovery = false
    private let fileManager: FileManager
    private let indexFilename = "index.json"
    private let changes = PassthroughSubject<Void, Never>()

    private(set) var entries: [CaptureHistoryEntry] = []
    var canClear: Bool { needsRecovery || !entries.isEmpty }

    init(
        directory: URL = CaptureHistoryStore.defaultDirectory,
        maximumEntryCount: Int = 20,
        fileManager: FileManager = .default,
        reportFailure: @escaping (String) -> Void = { message in
            Task { @MainActor in OutputManager.showFailure(message) }
        },
        isEnabled: @escaping () -> Bool = { PreferencesManager.shared.captureHistoryEnabled }
    ) {
        self.directory = directory
        self.maximumEntryCount = max(maximumEntryCount, 1)
        self.fileManager = fileManager
        self.reportFailure = reportFailure
        self.isEnabled = isEnabled
        if isEnabled() {
            loadIndex()
        } else {
            // Disabled means no retained screenshot data, including anything
            // left behind if the preference was changed outside the UI.
            clear()
        }
    }

    func observeChanges(_ observer: @escaping @MainActor () -> Void) -> AnyCancellable {
        changes.sink { observer() }
    }

    func historyPreferenceChanged() {
        if isEnabled() {
            changes.send()
        } else {
            clear()
        }
    }

    @discardableResult
    func record(_ image: CGImage, scaleFactor: CGFloat) -> CaptureHistoryEntry? {
        guard isEnabled() else {
            clear()
            return nil
        }
        // A failed operation can also change the entries or enable Clear for a retry.
        defer { changes.send() }
        if needsRecovery {
            loadIndex()
            guard !needsRecovery else { return nil }
        }
        guard let data = OutputManager.pngData(from: image) else { return nil }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let id = UUID()
            let filename = "\(id.uuidString).png"
            // Do not grow beyond the limit if removal of an old capture fails.
            try trim(to: maximumEntryCount - 1)
            try data.write(to: directory.appendingPathComponent(filename), options: .atomic)
            let entry = CaptureHistoryEntry(
                id: id,
                createdAt: Date(),
                filename: filename,
                pixelWidth: image.width,
                pixelHeight: image.height,
                scaleFactor: max(scaleFactor, 1)
            )
            entries.insert(entry, at: 0)
            try persistIndex()
            return entry
        } catch {
            historyFailed(error)
            return nil
        }
    }

    func image(for entry: CaptureHistoryEntry, maximumPixelSize: Int? = nil) -> CGImage? {
        let url = directory.appendingPathComponent(entry.filename)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        if let maximumPixelSize {
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            ] as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    func remove(_ entry: CaptureHistoryEntry) {
        defer { changes.send() }
        do {
            try removeIfPresent(directory.appendingPathComponent(entry.filename))
            entries.removeAll { $0.id == entry.id }
            try persistIndex()
        } catch { historyFailed(error) }
    }

    @discardableResult
    func clear() -> Bool {
        defer { changes.send() }
        do {
            try removeIfPresent(directory)
            entries.removeAll()
            needsRecovery = false
            return true
        } catch {
            historyFailed(error)
            return false
        }
    }

    private func historyFailed(_ error: Error) {
        needsRecovery = true
        reportFailure("Could not update capture history. Files may still be on disk. \(error.localizedDescription)")
    }

    private func removeIfPresent(_ url: URL) throws {
        do {
            try fileManager.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            // Already removed, including on retry after an interrupted operation.
        }
    }

    private func loadIndex() {
        let indexURL = directory.appendingPathComponent(indexFilename)
        needsRecovery = false
        do {
            let files: [URL]
            do {
                files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            } catch CocoaError.fileReadNoSuchFile {
                entries = []
                return
            }
            var decoded: [CaptureHistoryEntry] = []
            if files.contains(where: { $0.lastPathComponent == indexFilename }) {
                let data = try Data(contentsOf: indexURL)
                decoded = (try? JSONDecoder().decode([CaptureHistoryEntry].self, from: data)) ?? []
            }
            let filenames = Set(files.map(\.lastPathComponent))
            var seen = Set<UUID>()
            entries = decoded.filter {
                $0.filename == "\($0.id.uuidString).png" && filenames.contains($0.filename)
                    && seen.insert($0.id).inserted
            }
            let indexed = Set(entries.map(\.filename))
            // A crash between writing the PNG and replacing index.json can leave
            // an unlisted capture. Only prune filenames owned by this store.
            for file in files where file.pathExtension == "png"
                && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil
                && !indexed.contains(file.lastPathComponent) {
                try fileManager.removeItem(at: file)
            }
            try trim(to: maximumEntryCount)
            try persistIndex()
        } catch { historyFailed(error) }
    }

    private func trim(to limit: Int) throws {
        while entries.count > limit, let oldest = entries.last {
            try removeIfPresent(directory.appendingPathComponent(oldest.filename))
            entries.removeLast()
        }
    }

    private func persistIndex() throws {
        let url = directory.appendingPathComponent(indexFilename)
        if entries.isEmpty {
            try removeIfPresent(url)
        } else {
            let data = try JSONEncoder().encode(entries)
            try data.write(to: url, options: .atomic)
        }
    }

    private static var defaultDirectory: URL {
        // Opening Preferences can initialize and clear the shared store.
        if ProcessInfo.processInfo.isRunningSnapTests {
            return FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Snap", isDirectory: true)
            .appendingPathComponent("Capture History", isDirectory: true)
    }
}
