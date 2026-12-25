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
}

/// Strictly in-memory ring buffer for recent non-QR screenshots.
/// Never persists to disk and explicitly rejects WeCom login QR captures.
public final class CaptureHistoryStore {
    public let maxCount: Int
    public private(set) var entries: [CaptureHistoryEntry] = []

    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }

    public init(maxCount: Int = 20) {
        self.maxCount = max(1, maxCount)
    }

    @discardableResult
    public func record(_ entry: CaptureHistoryEntry, isWeComQR: Bool) -> Bool {
        guard !isWeComQR else {
            return false
        }
        entries.insert(entry, at: 0)
        if entries.count > maxCount {
            entries = Array(entries.prefix(maxCount))
        }
        return true
    }

    public func entry(at index: Int) -> CaptureHistoryEntry? {
        guard index >= 0 && index < entries.count else { return nil }
        return entries[index]
    }

    public func clear() {
        entries.removeAll()
    }
}
