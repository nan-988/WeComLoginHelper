import CoreGraphics
import Foundation

public enum CaptureOverlayMode: Equatable, Sendable {
    case smart
    case captureOnly
    case autoCopy
    case autoPin
}

public enum CaptureImageFormat: String, CaseIterable, Codable {
    case png
    case jpeg

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        }
    }

    public var displayName: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        }
    }
}

public enum PinDoubleClickAction: String, CaseIterable, Codable {
    case close
    case toggleThumbnail

    public var displayName: String {
        switch self {
        case .close: return "关闭贴图"
        case .toggleThumbnail: return "切换缩略图模式"
        }
    }
}

public enum SelectionResizeHandle: CaseIterable, Equatable {
    case topLeft
    case top
    case topRight
    case right
    case bottomRight
    case bottom
    case bottomLeft
    case left
}

public enum SelectionGeometry {
    /// AppKit bottom-left coordinate space.
    public static func handlePoint(_ handle: SelectionResizeHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft:
            return CGPoint(x: rect.minX, y: rect.maxY)
        case .top:
            return CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight:
            return CGPoint(x: rect.maxX, y: rect.maxY)
        case .right:
            return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight:
            return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottom:
            return CGPoint(x: rect.midX, y: rect.minY)
        case .bottomLeft:
            return CGPoint(x: rect.minX, y: rect.minY)
        case .left:
            return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    public static func hitTestHandle(
        at point: CGPoint,
        in rect: CGRect,
        hitRadius: CGFloat = 8
    ) -> SelectionResizeHandle? {
        guard hitRadius >= 0 else { return nil }
        let maxDistanceSquared = hitRadius * hitRadius
        var bestHandle: SelectionResizeHandle?
        var bestDistanceSquared = CGFloat.greatestFiniteMagnitude

        for handle in SelectionResizeHandle.allCases {
            let hp = handlePoint(handle, in: rect)
            let dx = point.x - hp.x
            let dy = point.y - hp.y
            let distanceSquared = dx * dx + dy * dy
            if distanceSquared <= maxDistanceSquared && distanceSquared < bestDistanceSquared {
                bestDistanceSquared = distanceSquared
                bestHandle = handle
            }
        }
        return bestHandle
    }

    public static func resizedRect(
        from initial: CGRect,
        handle: SelectionResizeHandle,
        to point: CGPoint,
        bounds: CGRect,
        minSize: CGFloat = 16
    ) -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }

        let minW = min(max(minSize, 0), bounds.width)
        let minH = min(max(minSize, 0), bounds.height)

        let pointX = min(max(point.x, bounds.minX), bounds.maxX)
        let pointY = min(max(point.y, bounds.minY), bounds.maxY)

        var anchorMinX = min(max(initial.minX, bounds.minX), bounds.maxX)
        var anchorMaxX = min(max(initial.maxX, bounds.minX), bounds.maxX)
        if anchorMaxX < anchorMinX { swap(&anchorMinX, &anchorMaxX) }

        var anchorMinY = min(max(initial.minY, bounds.minY), bounds.maxY)
        var anchorMaxY = min(max(initial.maxY, bounds.minY), bounds.maxY)
        if anchorMaxY < anchorMinY { swap(&anchorMinY, &anchorMaxY) }

        var minX = anchorMinX
        var maxX = anchorMaxX
        var minY = anchorMinY
        var maxY = anchorMaxY

        switch handle {
        case .topLeft, .left, .bottomLeft:
            let upperLimit = anchorMaxX - minW
            minX = max(bounds.minX, min(pointX, upperLimit))
        case .topRight, .right, .bottomRight:
            let lowerLimit = anchorMinX + minW
            maxX = min(bounds.maxX, max(pointX, lowerLimit))
        default:
            break
        }

        switch handle {
        case .topLeft, .top, .topRight:
            let lowerLimit = anchorMinY + minH
            maxY = min(bounds.maxY, max(pointY, lowerLimit))
        case .bottomLeft, .bottom, .bottomRight:
            let upperLimit = anchorMaxY - minH
            minY = max(bounds.minY, min(pointY, upperLimit))
        default:
            break
        }

        return CGRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    public static func nudgedRect(_ rect: CGRect, dx: CGFloat, dy: CGFloat, bounds: CGRect) -> CGRect {
        let maxOriginX = max(bounds.minX, bounds.maxX - rect.width)
        let maxOriginY = max(bounds.minY, bounds.maxY - rect.height)
        let newX = min(max(rect.minX + dx, bounds.minX), maxOriginX)
        let newY = min(max(rect.minY + dy, bounds.minY), maxOriginY)
        return CGRect(origin: CGPoint(x: newX, y: newY), size: rect.size)
    }

    public static func convertCGWindowRectToAppKit(
        _ cgRect: CGRect,
        primaryDisplayHeight: CGFloat
    ) -> CGRect {
        CGRect(
            x: cgRect.origin.x,
            y: primaryDisplayHeight - cgRect.origin.y - cgRect.height,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    public static func windowSnapRect(
        at pointInDisplay: CGPoint,
        candidates: [CGRect],
        displayBounds: CGRect,
        minSize: CGFloat = 12
    ) -> CGRect? {
        guard displayBounds.width > 0, displayBounds.height > 0 else { return nil }
        for candidate in candidates {
            let clamped = candidate.intersection(displayBounds)
            guard !clamped.isNull, !clamped.isEmpty else { continue }
            guard clamped.width >= minSize, clamped.height >= minSize else { continue }
            if clamped.contains(pointInDisplay) {
                return clamped
            }
        }
        return nil
    }

    public static func annotationTool(forDigitKey char: String, mosaicUsesBlur: Bool) -> AnnotationTool? {
        switch char {
        case "1": return .rectangle
        case "2": return .ellipse
        case "3": return .arrow
        case "4": return .pen
        case "5": return .highlighter
        case "6": return mosaicUsesBlur ? .blur : .mosaic
        case "7": return .text
        case "8": return .stepNumber
        default: return nil
        }
    }
}

public enum PinInteractionLogic {
    public static func nextClickThroughAllState(totalPins: Int, clickThroughCount: Int) -> Bool {
        guard totalPins > 0 else { return false }
        return clickThroughCount < totalPins
    }
}
