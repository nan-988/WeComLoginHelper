import CoreGraphics
import CoreImage
import CoreText
import Foundation

public struct AnnotationColor: Equatable, Codable {
    public let r: CGFloat
    public let g: CGFloat
    public let b: CGFloat
    public let a: CGFloat

    public init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public var cgColor: CGColor {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGColor(colorSpace: space, components: [r, g, b, a])
            ?? CGColor(red: r, green: g, blue: b, alpha: a)
    }

    public func withAlpha(_ alpha: CGFloat) -> AnnotationColor {
        AnnotationColor(r: r, g: g, b: b, a: alpha)
    }

    public static let red = AnnotationColor(r: 0.94, g: 0.27, b: 0.27)
    public static let orange = AnnotationColor(r: 0.98, g: 0.55, b: 0.16)
    public static let yellow = AnnotationColor(r: 0.98, g: 0.80, b: 0.15)
    public static let green = AnnotationColor(r: 0.20, g: 0.78, b: 0.35)
    public static let blue = AnnotationColor(r: 0.15, g: 0.52, b: 0.98)
    public static let purple = AnnotationColor(r: 0.62, g: 0.36, b: 0.92)
    public static let black = AnnotationColor(r: 0.10, g: 0.10, b: 0.12)
    public static let white = AnnotationColor(r: 1.0, g: 1.0, b: 1.0)

    public static let palette: [AnnotationColor] = [
        .red, .orange, .yellow, .green, .blue, .purple, .black, .white
    ]
}

public enum AnnotationTool: String, CaseIterable, Equatable, Codable {
    case rectangle
    case ellipse
    case arrow
    case pen
    case highlighter
    case mosaic
    case blur
    case text
    case stepNumber
}

public enum AnnotationStrokePreset: Int, CaseIterable, Equatable, Codable {
    case small = 0
    case medium = 1
    case large = 2

    public var strokeWidth: CGFloat {
        switch self {
        case .small: return 2.0
        case .medium: return 3.5
        case .large: return 6.0
        }
    }

    public var highlighterWidth: CGFloat {
        switch self {
        case .small: return 10.0
        case .medium: return 16.0
        case .large: return 24.0
        }
    }

    public var fontSize: CGFloat {
        switch self {
        case .small: return 15.0
        case .medium: return 20.0
        case .large: return 28.0
        }
    }

    public var mosaicBlock: CGFloat {
        switch self {
        case .small: return 10.0
        case .medium: return 16.0
        case .large: return 24.0
        }
    }

    public var blurRadius: CGFloat {
        switch self {
        case .small: return 8.0
        case .medium: return 14.0
        case .large: return 22.0
        }
    }

    public var stepRadius: CGFloat {
        switch self {
        case .small: return 12.0
        case .medium: return 15.0
        case .large: return 19.0
        }
    }

    public var displayName: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }
}

public enum AnnotationKind: Equatable {
    case rectangle(rect: CGRect)
    case ellipse(rect: CGRect)
    case arrow(start: CGPoint, end: CGPoint)
    case pen(points: [CGPoint])
    case highlighter(points: [CGPoint])
    case mosaic(rect: CGRect, blockSize: CGFloat)
    case blur(rect: CGRect, radius: CGFloat)
    /// `origin` is the top-left corner of the text block in AppKit (bottom-left) coordinates.
    case text(origin: CGPoint, text: String, fontSize: CGFloat)
    case stepNumber(center: CGPoint, number: Int, radius: CGFloat)
}

public struct AnnotationItem: Equatable, Identifiable {
    public let id: UUID
    public var kind: AnnotationKind
    public var color: AnnotationColor
    public var lineWidth: CGFloat

    public init(
        id: UUID = UUID(),
        kind: AnnotationKind,
        color: AnnotationColor,
        lineWidth: CGFloat
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        self.lineWidth = lineWidth
    }

    public func translated(dx: CGFloat, dy: CGFloat) -> AnnotationItem {
        let newKind: AnnotationKind
        switch kind {
        case .rectangle(let r):
            newKind = .rectangle(rect: r.offsetBy(dx: dx, dy: dy))
        case .ellipse(let r):
            newKind = .ellipse(rect: r.offsetBy(dx: dx, dy: dy))
        case .arrow(let s, let e):
            newKind = .arrow(
                start: CGPoint(x: s.x + dx, y: s.y + dy),
                end: CGPoint(x: e.x + dx, y: e.y + dy)
            )
        case .pen(let pts):
            newKind = .pen(points: pts.map { CGPoint(x: $0.x + dx, y: $0.y + dy) })
        case .highlighter(let pts):
            newKind = .highlighter(points: pts.map { CGPoint(x: $0.x + dx, y: $0.y + dy) })
        case .mosaic(let r, let block):
            newKind = .mosaic(rect: r.offsetBy(dx: dx, dy: dy), blockSize: block)
        case .blur(let r, let radius):
            newKind = .blur(rect: r.offsetBy(dx: dx, dy: dy), radius: radius)
        case .text(let origin, let text, let fontSize):
            newKind = .text(
                origin: CGPoint(x: origin.x + dx, y: origin.y + dy),
                text: text,
                fontSize: fontSize
            )
        case .stepNumber(let center, let number, let radius):
            newKind = .stepNumber(
                center: CGPoint(x: center.x + dx, y: center.y + dy),
                number: number,
                radius: radius
            )
        }
        return AnnotationItem(id: id, kind: newKind, color: color, lineWidth: lineWidth)
    }

    public func boundingBox() -> CGRect {
        switch kind {
        case .rectangle(let r), .ellipse(let r):
            return r.standardized.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        case .mosaic(let r, _), .blur(let r, _):
            return r.standardized
        case .arrow(let s, let e):
            let minX = min(s.x, e.x)
            let minY = min(s.y, e.y)
            let maxX = max(s.x, e.x)
            let maxY = max(s.y, e.y)
            let pad = max(8, lineWidth * 2.5)
            return CGRect(x: minX - pad, y: minY - pad, width: (maxX - minX) + pad * 2, height: (maxY - minY) + pad * 2)
        case .pen(let pts), .highlighter(let pts):
            guard let first = pts.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in pts.dropFirst() {
                minX = min(minX, p.x)
                maxX = max(maxX, p.x)
                minY = min(minY, p.y)
                maxY = max(maxY, p.y)
            }
            let pad = lineWidth / 2 + 2
            return CGRect(x: minX - pad, y: minY - pad, width: (maxX - minX) + pad * 2, height: (maxY - minY) + pad * 2)
        case .text(let origin, let text, let fontSize):
            let size = AnnotationRenderer.measureText(text, fontSize: fontSize)
            return CGRect(x: origin.x, y: origin.y - size.height, width: max(20, size.width), height: max(fontSize * 1.25, size.height))
        case .stepNumber(let center, _, let radius):
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        }
    }

    public func hitTest(at point: CGPoint, tolerance: CGFloat = 8) -> Bool {
        let hitPad = tolerance + lineWidth / 2
        switch kind {
        case .rectangle(let r):
            let s = r.standardized
            let outer = s.insetBy(dx: -hitPad, dy: -hitPad)
            guard outer.contains(point) else { return false }
            let inner = s.insetBy(dx: hitPad, dy: hitPad)
            if inner.isNull || inner.isEmpty { return true }
            return !inner.contains(point)

        case .ellipse(let r):
            let s = r.standardized
            guard s.width > 0, s.height > 0 else { return false }
            let rx = s.width / 2
            let ry = s.height / 2
            let cx = s.midX
            let cy = s.midY
            let dx = point.x - cx
            let dy = point.y - cy
            if rx <= hitPad || ry <= hitPad {
                let norm = (dx * dx) / ((rx + hitPad) * (rx + hitPad)) + (dy * dy) / ((ry + hitPad) * (ry + hitPad))
                return norm <= 1.0
            }
            let outerNorm = (dx * dx) / ((rx + hitPad) * (rx + hitPad)) + (dy * dy) / ((ry + hitPad) * (ry + hitPad))
            let innerRx = max(1, rx - hitPad)
            let innerRy = max(1, ry - hitPad)
            let innerNorm = (dx * dx) / (innerRx * innerRx) + (dy * dy) / (innerRy * innerRy)
            return outerNorm <= 1.0 && innerNorm >= 1.0

        case .arrow(let s, let e):
            return Self.distanceFromPoint(point, toSegmentFrom: s, to: e) <= tolerance + max(4, lineWidth * 1.4)

        case .pen(let pts), .highlighter(let pts):
            guard let first = pts.first else { return false }
            if pts.count == 1 {
                return hypot(point.x - first.x, point.y - first.y) <= hitPad
            }
            for i in 0..<(pts.count - 1) {
                if Self.distanceFromPoint(point, toSegmentFrom: pts[i], to: pts[i + 1]) <= hitPad {
                    return true
                }
            }
            return false

        case .mosaic(let r, _), .blur(let r, _):
            return r.standardized.insetBy(dx: -tolerance, dy: -tolerance).contains(point)

        case .text:
            return boundingBox().insetBy(dx: -tolerance, dy: -tolerance).contains(point)

        case .stepNumber(let center, _, let radius):
            return hypot(point.x - center.x, point.y - center.y) <= radius + tolerance
        }
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegmentFrom a: CGPoint, to b: CGPoint) -> CGFloat {
        let vx = b.x - a.x
        let vy = b.y - a.y
        let wx = p.x - a.x
        let wy = p.y - a.y
        let lenSq = vx * vx + vy * vy
        if lenSq <= 0.0001 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0, min(1, (wx * vx + wy * vy) / lenSq))
        let projX = a.x + t * vx
        let projY = a.y + t * vy
        return hypot(p.x - projX, p.y - projY)
    }
}

public struct AnnotationDocument: Equatable {
    public private(set) var items: [AnnotationItem] = []
    public var selectedID: UUID?
    private var undoStack: [[AnnotationItem]] = []
    private var redoStack: [[AnnotationItem]] = []

    public init(items: [AnnotationItem] = []) {
        self.items = items
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public var nextStepNumber: Int {
        var maxNum = 0
        for item in items {
            if case .stepNumber(_, let num, _) = item.kind {
                maxNum = max(maxNum, num)
            }
        }
        return maxNum + 1
    }

    public mutating func append(_ item: AnnotationItem) {
        undoStack.append(items)
        redoStack.removeAll()
        items.append(item)
    }

    public mutating func beginInteractionUndoSnapshot() {
        undoStack.append(items)
        redoStack.removeAll()
    }

    public mutating func translateItem(id: UUID, dx: CGFloat, dy: CGFloat) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx] = items[idx].translated(dx: dx, dy: dy)
    }

    public mutating func replaceItem(_ updated: AnnotationItem) {
        guard let idx = items.firstIndex(where: { $0.id == updated.id }) else { return }
        items[idx] = updated
    }

    public mutating func deleteItem(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        undoStack.append(items)
        redoStack.removeAll()
        items.remove(at: idx)
        if selectedID == id {
            selectedID = nil
        }
    }

    @discardableResult
    public mutating func deleteSelected() -> Bool {
        guard let id = selectedID else { return false }
        let existed = items.contains { $0.id == id }
        deleteItem(id: id)
        return existed
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let prev = undoStack.popLast() else { return false }
        redoStack.append(items)
        items = prev
        if let sel = selectedID, !items.contains(where: { $0.id == sel }) {
            selectedID = nil
        }
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(items)
        items = next
        if let sel = selectedID, !items.contains(where: { $0.id == sel }) {
            selectedID = nil
        }
        return true
    }

    public mutating func clear() {
        guard !items.isEmpty else { return }
        undoStack.append(items)
        redoStack.removeAll()
        items.removeAll()
        selectedID = nil
    }

    public mutating func reset(items: [AnnotationItem]) {
        self.items = items
        self.selectedID = nil
        self.undoStack.removeAll()
        self.redoStack.removeAll()
    }

    public func hitTest(at point: CGPoint, tolerance: CGFloat = 8) -> UUID? {
        for item in items.reversed() {
            if item.hitTest(at: point, tolerance: tolerance) {
                return item.id
            }
        }
        return nil
    }
}

public enum AnnotationRenderer {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    public static func renderComposite(
        baseImage: CGImage,
        selectionInView: CGRect,
        viewSize: CGSize,
        items: [AnnotationItem]
    ) -> CGImage? {
        guard viewSize.width > 0,
              viewSize.height > 0,
              selectionInView.width > 0,
              selectionInView.height > 0,
              baseImage.width > 0,
              baseImage.height > 0 else {
            return nil
        }

        let scaleX = CGFloat(baseImage.width) / viewSize.width
        let scaleY = CGFloat(baseImage.height) / viewSize.height
        let rawRect = CGRect(
            x: selectionInView.minX * scaleX,
            y: (viewSize.height - selectionInView.maxY) * scaleY,
            width: selectionInView.width * scaleX,
            height: selectionInView.height * scaleY
        )
        let imageBounds = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        let cropRect = rawRect.integral.intersection(imageBounds)
        guard !cropRect.isNull, !cropRect.isEmpty,
              let cropped = baseImage.cropping(to: cropRect) else {
            return nil
        }

        if items.isEmpty {
            return SelectionRouter.detachCopy(of: cropped) ?? cropped
        }

        let pixelW = Int(cropRect.width)
        let pixelH = Int(cropRect.height)
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: srgbSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return cropped
        }

        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

        // Map view-space (AppKit bottom-left origin) 1:1 into cropped Retina pixel coordinates.
        let viewOriginX = cropRect.minX / scaleX
        let viewOriginBottomY = viewSize.height - cropRect.maxY / scaleY

        ctx.saveGState()
        ctx.scaleBy(x: scaleX, y: scaleY)
        ctx.translateBy(x: -viewOriginX, y: -viewOriginBottomY)
        for item in items {
            drawItem(item, in: ctx, baseImage: baseImage, viewSize: viewSize)
        }
        ctx.restoreGState()

        return ctx.makeImage() ?? cropped
    }

    public static func drawInOverlay(
        context: CGContext,
        items: [AnnotationItem],
        draftItem: AnnotationItem?,
        selectedID: UUID?,
        baseScreenImage: CGImage,
        viewSize: CGSize,
        clipRect: CGRect,
        sourceRectInView: CGRect? = nil,
        committedCache: AnnotationOverlayCache? = nil,
        backingScale: CGFloat = 2.0
    ) {
        context.saveGState()
        context.clip(to: clipRect)
        if let committedCache {
            committedCache.drawCommitted(
                items: items,
                baseImage: baseScreenImage,
                viewSize: viewSize,
                selectionRect: clipRect,
                scale: backingScale,
                in: context,
                sourceRectInView: sourceRectInView
            )
        } else {
            for item in items {
                drawSingleItem(item, in: context, baseImage: baseScreenImage, viewSize: viewSize, sourceRectInView: sourceRectInView)
            }
        }
        if let draftItem {
            drawSingleItem(draftItem, in: context, baseImage: baseScreenImage, viewSize: viewSize, sourceRectInView: sourceRectInView)
        }
        if let selectedID, let selected = items.first(where: { $0.id == selectedID }) {
            let box = selected.boundingBox().insetBy(dx: -4, dy: -4)
            context.saveGState()
            context.setStrokeColor(AnnotationColor.blue.cgColor)
            context.setLineWidth(1.5)
            context.setLineDash(phase: 0, lengths: [4, 3])
            context.stroke(box)
            context.restoreGState()
        }
        context.restoreGState()
    }

    public static func measureText(_ text: String, fontSize: CGFloat) -> CGSize {
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let lineHeight = ceil(fontSize * 1.32)
        var maxWidth: CGFloat = 0
        for line in lines {
            let attr = NSAttributedString(
                string: String(line.isEmpty ? " " : line),
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            )
            let ctLine = CTLineCreateWithAttributedString(attr)
            let w = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
            maxWidth = max(maxWidth, w)
        }
        return CGSize(width: ceil(maxWidth), height: max(lineHeight, CGFloat(max(1, lines.count)) * lineHeight))
    }

    fileprivate static func drawSingleItem(
        _ item: AnnotationItem,
        in ctx: CGContext,
        baseImage: CGImage,
        viewSize: CGSize,
        sourceRectInView: CGRect? = nil
    ) {
        drawItem(item, in: ctx, baseImage: baseImage, viewSize: viewSize, sourceRectInView: sourceRectInView)
    }

    private static func drawItem(
        _ item: AnnotationItem,
        in ctx: CGContext,
        baseImage: CGImage,
        viewSize: CGSize,
        sourceRectInView: CGRect? = nil
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch item.kind {
        case .rectangle(let rect):
            let s = rect.standardized
            guard s.width > 0.5 || s.height > 0.5 else { return }
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.setLineJoin(.round)
            ctx.stroke(s)

        case .ellipse(let rect):
            let s = rect.standardized
            guard s.width > 0.5 || s.height > 0.5 else { return }
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.strokeEllipse(in: s)

        case .arrow(let start, let end):
            drawTaperedArrow(from: start, to: end, color: item.color, lineWidth: item.lineWidth, in: ctx)

        case .pen(let points):
            drawStrokePath(points: points, color: item.color.cgColor, lineWidth: item.lineWidth, in: ctx)

        case .highlighter(let points):
            drawStrokePath(points: points, color: item.color.withAlpha(0.38).cgColor, lineWidth: item.lineWidth, in: ctx)

        case .mosaic(let rect, let blockSize):
            drawFilteredRegion(rect: rect, in: ctx, baseImage: baseImage, viewSize: viewSize, isMosaic: true, param: blockSize, sourceRectInView: sourceRectInView)

        case .blur(let rect, let radius):
            drawFilteredRegion(rect: rect, in: ctx, baseImage: baseImage, viewSize: viewSize, isMosaic: false, param: radius, sourceRectInView: sourceRectInView)

        case .text(let origin, let text, let fontSize):
            drawText(text, topLeft: origin, fontSize: fontSize, color: item.color, in: ctx)

        case .stepNumber(let center, let number, let radius):
            drawStepBadge(center: center, number: number, radius: radius, color: item.color, in: ctx)
        }
    }

    private static func drawStrokePath(points: [CGPoint], color: CGColor, lineWidth: CGFloat, in ctx: CGContext) {
        guard let first = points.first else { return }
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        if points.count == 1 {
            let r = lineWidth / 2
            ctx.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: r * 2, height: r * 2))
            return
        }

        let path = CGMutablePath()
        path.move(to: first)
        if points.count == 2 {
            path.addLine(to: points[1])
        } else {
            for i in 1..<(points.count - 1) {
                let mid = CGPoint(
                    x: (points[i].x + points[i + 1].x) * 0.5,
                    y: (points[i].y + points[i + 1].y) * 0.5
                )
                path.addQuadCurve(to: mid, control: points[i])
            }
            path.addLine(to: points[points.count - 1])
        }
        ctx.addPath(path)
        ctx.strokePath()
    }

    private static func drawTaperedArrow(
        from start: CGPoint,
        to end: CGPoint,
        color: AnnotationColor,
        lineWidth: CGFloat,
        in ctx: CGContext
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 2 else { return }

        let ux = dx / length
        let uy = dy / length
        let nx = -uy
        let ny = ux

        let headLength = min(length * 0.55, max(12, lineWidth * 4.8))
        let headHalfWidth = headLength * 0.44
        let shaftHalfWidth = max(1.2, lineWidth * 0.65)
        let tailHalfWidth = max(0.8, lineWidth * 0.30)

        let neck = CGPoint(x: end.x - ux * headLength * 0.78, y: end.y - uy * headLength * 0.78)
        let wingBase = CGPoint(x: end.x - ux * headLength, y: end.y - uy * headLength)

        let path = CGMutablePath()
        path.move(to: CGPoint(x: start.x + nx * tailHalfWidth, y: start.y + ny * tailHalfWidth))
        path.addLine(to: CGPoint(x: neck.x + nx * shaftHalfWidth, y: neck.y + ny * shaftHalfWidth))
        path.addLine(to: CGPoint(x: wingBase.x + nx * headHalfWidth, y: wingBase.y + ny * headHalfWidth))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: wingBase.x - nx * headHalfWidth, y: wingBase.y - ny * headHalfWidth))
        path.addLine(to: CGPoint(x: neck.x - nx * shaftHalfWidth, y: neck.y - ny * shaftHalfWidth))
        path.addLine(to: CGPoint(x: start.x - nx * tailHalfWidth, y: start.y - ny * tailHalfWidth))
        path.closeSubpath()

        ctx.setFillColor(color.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
    }

    private static func drawFilteredRegion(
        rect: CGRect,
        in ctx: CGContext,
        baseImage: CGImage,
        viewSize: CGSize,
        isMosaic: Bool,
        param: CGFloat,
        sourceRectInView: CGRect? = nil
    ) {
        let s = rect.standardized
        let mappingRect = sourceRectInView ?? CGRect(origin: .zero, size: viewSize)
        guard s.width >= 2, s.height >= 2,
              mappingRect.width > 0, mappingRect.height > 0,
              baseImage.width > 0, baseImage.height > 0 else {
            return
        }

        let scaleX = CGFloat(baseImage.width) / mappingRect.width
        let scaleY = CGFloat(baseImage.height) / mappingRect.height
        let avgScale = (scaleX + scaleY) * 0.5

        // CoreImage uses bottom-left origin matching AppKit view coordinates.
        let fullExtent = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        let targetPixelRect = CGRect(
            x: (s.minX - mappingRect.minX) * scaleX,
            y: (s.minY - mappingRect.minY) * scaleY,
            width: s.width * scaleX,
            height: s.height * scaleY
        ).integral.intersection(fullExtent)
        guard !targetPixelRect.isNull, !targetPixelRect.isEmpty else { return }

        let padding: CGFloat = isMosaic ? max(4, param * avgScale) : max(8, param * avgScale * 2.5)
        let sourceRect = targetPixelRect.insetBy(dx: -padding, dy: -padding).intersection(fullExtent)

        let ciFull = CIImage(cgImage: baseImage)
        // Clamp before filtering so edges never bleed dark/transparent fringes.
        let clamped = ciFull.cropped(to: sourceRect).clampedToExtent()

        let filtered: CIImage?
        if isMosaic {
            let filter = CIFilter(name: "CIPixellate")
            filter?.setValue(clamped, forKey: kCIInputImageKey)
            filter?.setValue(max(2.0, param * avgScale), forKey: kCIInputScaleKey)
            filter?.setValue(CIVector(x: targetPixelRect.minX, y: targetPixelRect.minY), forKey: kCIInputCenterKey)
            filtered = filter?.outputImage?.cropped(to: targetPixelRect)
        } else {
            let filter = CIFilter(name: "CIGaussianBlur")
            filter?.setValue(clamped, forKey: kCIInputImageKey)
            filter?.setValue(max(1.0, param * avgScale), forKey: kCIInputRadiusKey)
            filtered = filter?.outputImage?.cropped(to: targetPixelRect)
        }

        guard let output = filtered,
              let cgOut = ciContext.createCGImage(output, from: targetPixelRect) else {
            return
        }

        ctx.interpolationQuality = isMosaic ? .none : .high
        let drawRect = CGRect(
            x: targetPixelRect.minX / scaleX + mappingRect.minX,
            y: targetPixelRect.minY / scaleY + mappingRect.minY,
            width: targetPixelRect.width / scaleX,
            height: targetPixelRect.height / scaleY
        )
        ctx.draw(cgOut, in: drawRect)
    }

    private static func drawText(
        _ text: String,
        topLeft: CGPoint,
        fontSize: CGFloat,
        color: AnnotationColor,
        in ctx: CGContext
    ) {
        guard !text.isEmpty else { return }
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let lineHeight = ceil(fontSize * 1.32)
        let descent = CTFontGetDescent(font)

        ctx.setShadow(
            offset: CGSize(width: 0, height: -1),
            blur: 3.0,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.48)
        )

        var currentTopY = topLeft.y
        for line in lines {
            let attr = NSAttributedString(
                string: String(line),
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor
                ]
            )
            let ctLine = CTLineCreateWithAttributedString(attr)
            let baselineY = currentTopY - lineHeight + descent + (lineHeight - fontSize) * 0.25
            ctx.textPosition = CGPoint(x: topLeft.x, y: baselineY)
            CTLineDraw(ctLine, ctx)
            currentTopY -= lineHeight
        }
    }

    private static func drawStepBadge(
        center: CGPoint,
        number: Int,
        radius: CGFloat,
        color: AnnotationColor,
        in ctx: CGContext
    ) {
        let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1),
            blur: 3.0,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35)
        )
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: circleRect)

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: circleRect.insetBy(dx: 0.75, dy: 0.75))

        let label = "\(number)"
        let fontSize = max(11, radius * (number >= 10 ? 0.95 : 1.15))
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontSize, nil)
        let isLightFill = (color.r * 0.299 + color.g * 0.587 + color.b * 0.114) > 0.72
        let textColor = isLightFill
            ? CGColor(red: 0.10, green: 0.10, blue: 0.12, alpha: 1.0)
            : CGColor(red: 1, green: 1, blue: 1, alpha: 1.0)

        let attr = NSAttributedString(
            string: label,
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): textColor
            ]
        )
        let ctLine = CTLineCreateWithAttributedString(attr)
        let bounds = CTLineGetBoundsWithOptions(ctLine, .useGlyphPathBounds)
        let tx = center.x - bounds.midX
        let ty = center.y - bounds.midY
        ctx.textPosition = CGPoint(x: tx, y: ty)
        CTLineDraw(ctLine, ctx)
    }
}

/// Offscreen cache for committed annotations (including expensive mosaic/blur CIFilter regions).
public final class AnnotationOverlayCache {
    private var cachedImage: CGImage?
    private var cachedItems: [AnnotationItem] = []
    private var cachedSelectionRect: CGRect = .zero
    private var cachedViewSize: CGSize = .zero
    private var cachedScale: CGFloat = 0
    private var cachedBaseImageID: ObjectIdentifier?
    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    public init() {}

    public func invalidate() {
        cachedImage = nil
        cachedItems.removeAll()
        cachedSelectionRect = .zero
        cachedViewSize = .zero
        cachedScale = 0
        cachedBaseImageID = nil
    }

    public func drawCommitted(
        items: [AnnotationItem],
        baseImage: CGImage,
        viewSize: CGSize,
        selectionRect: CGRect,
        scale: CGFloat,
        in context: CGContext,
        sourceRectInView: CGRect? = nil
    ) {
        guard !items.isEmpty,
              selectionRect.width >= 1,
              selectionRect.height >= 1,
              viewSize.width > 0,
              viewSize.height > 0,
              scale > 0 else {
            return
        }

        let baseID = ObjectIdentifier(baseImage)
        let effectiveScale = min(max(1.0, scale), 2.0)
        if cachedImage == nil
            || cachedItems != items
            || cachedSelectionRect != selectionRect
            || cachedViewSize != viewSize
            || cachedScale != effectiveScale
            || cachedBaseImageID != baseID {
            rebuild(
                items: items,
                baseImage: baseImage,
                viewSize: viewSize,
                selectionRect: selectionRect,
                scale: effectiveScale,
                sourceRectInView: sourceRectInView
            )
            cachedBaseImageID = baseID
        }

        if let img = cachedImage {
            context.saveGState()
            context.clip(to: selectionRect)
            context.draw(img, in: selectionRect)
            context.restoreGState()
        } else {
            context.saveGState()
            context.clip(to: selectionRect)
            for item in items {
                AnnotationRenderer.drawSingleItem(
                    item,
                    in: context,
                    baseImage: baseImage,
                    viewSize: viewSize,
                    sourceRectInView: sourceRectInView
                )
            }
            context.restoreGState()
        }
    }

    private func rebuild(
        items: [AnnotationItem],
        baseImage: CGImage,
        viewSize: CGSize,
        selectionRect: CGRect,
        scale: CGFloat,
        sourceRectInView: CGRect?
    ) {
        let pixelW = max(1, Int(ceil(selectionRect.width * scale)))
        let pixelH = max(1, Int(ceil(selectionRect.height * scale)))
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: Self.srgbSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            cachedImage = nil
            return
        }
        ctx.scaleBy(x: CGFloat(pixelW) / selectionRect.width, y: CGFloat(pixelH) / selectionRect.height)
        ctx.translateBy(x: -selectionRect.minX, y: -selectionRect.minY)
        for item in items {
            AnnotationRenderer.drawSingleItem(
                item,
                in: ctx,
                baseImage: baseImage,
                viewSize: viewSize,
                sourceRectInView: sourceRectInView
            )
        }
        cachedImage = ctx.makeImage()
        cachedItems = items
        cachedSelectionRect = selectionRect
        cachedViewSize = viewSize
        cachedScale = scale
    }
}
