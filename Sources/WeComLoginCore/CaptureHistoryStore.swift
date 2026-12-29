import CoreGraphics
import Foundation

public struct CaptureHistoryEntry: Identifiable, @unchecked Sendable {
    public let id: UUID
    public let timestamp: Date
    public let displayID: CGDirectDisplayID
    public let displaySize: CGSize
    public let selectionRect: CGRect
    public let annotations: [AnnotationItem]
    public let baseCroppedImage: CGImage
    public let renderedImage: CGImage
    /// Optional compressed in-memory screen snapshot (never written to disk).
    public let screenSnapshotData: Data?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        displayID: CGDirectDisplayID,
        displaySize: CGSize,
        selectionRect: CGRect,
        annotations: [AnnotationItem],
        baseCroppedImage: CGImage,
        renderedImage: CGImage,
        screenSnapshotData: Data? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.displayID = displayID
        self.displaySize = displaySize
        self.selectionRect = selectionRect
        self.annotations = annotations
        self.baseCroppedImage = baseCroppedImage
        self.renderedImage = renderedImage
        self.screenSnapshotData = screenSnapshotData
    }

    public var estimatedByteSize: Int {
        let baseBytes = baseCroppedImage.bytesPerRow * baseCroppedImage.height
        let renderedBytes = (renderedImage === baseCroppedImage) ? 0 : (renderedImage.bytesPerRow * renderedImage.height)
        let snapshotBytes = screenSnapshotData?.count ?? 0
        return baseBytes + renderedBytes + snapshotBytes
    }

    public func withScreenSnapshotData(_ data: Data?) -> CaptureHistoryEntry {
        CaptureHistoryEntry(
            id: id,
            timestamp: timestamp,
            displayID: displayID,
            displaySize: displaySize,
            selectionRect: selectionRect,
            annotations: annotations,
            baseCroppedImage: baseCroppedImage,
            renderedImage: renderedImage,
            screenSnapshotData: data
        )
    }
}

/// Strictly in-memory ring buffer for recent non-QR screenshots.
/// Never persists to disk and explicitly rejects WeCom login QR captures.
public final class CaptureHistoryStore: @unchecked Sendable {
    public static let defaultMaxMemoryBytes = 128 * 1024 * 1024

    public let maxCount: Int
    public let maxMemoryBytes: Int
    private let lock = NSLock()
    private var _entries: [CaptureHistoryEntry] = []
    private var _totalEstimatedBytes: Int = 0

    public var entries: [CaptureHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        return _entries
    }
    public var totalEstimatedBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return _totalEstimatedBytes
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _entries.count
    }
    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _entries.isEmpty
    }

    public init(maxCount: Int = 20, maxMemoryBytes: Int = defaultMaxMemoryBytes) {
        self.maxCount = max(1, maxCount)
        self.maxMemoryBytes = max(1, maxMemoryBytes)
    }

    @discardableResult
    public func record(_ entry: CaptureHistoryEntry, isWeComQR: Bool) -> Bool {
        guard !isWeComQR else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        _entries.insert(entry, at: 0)
        trimLocked()
        return true
    }

    @discardableResult
    public func updateScreenSnapshot(id: UUID, data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = _entries.firstIndex(where: { $0.id == id }) else {
            return false
        }
        _entries[idx] = _entries[idx].withScreenSnapshotData(data)
        trimLocked()
        return true
    }

    public func entry(at index: Int) -> CaptureHistoryEntry? {
        lock.lock()
        defer { lock.unlock() }
        guard index >= 0 && index < _entries.count else { return nil }
        return _entries[index]
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        _entries.removeAll()
        _totalEstimatedBytes = 0
    }

    private func trimLocked() {
        if _entries.count > maxCount {
            _entries = Array(_entries.prefix(maxCount))
        }
        var total = _entries.reduce(0) { $0 + $1.estimatedByteSize }
        while _entries.count > 1 && total > maxMemoryBytes {
            let removed = _entries.removeLast()
            total -= removed.estimatedByteSize
        }
        _totalEstimatedBytes = total
    }
}
