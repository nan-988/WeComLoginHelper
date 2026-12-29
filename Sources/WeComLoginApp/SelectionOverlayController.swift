import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WeComLoginCore

enum OverlayAction {
    case weComLogin(url: String, screenRect: CGRect)
    case trustHostAndLogin(url: String, host: String, screenRect: CGRect)
    case pin(image: CGImage, screenRect: CGRect, historyEntry: CaptureHistoryEntry?)
    case copyImage(image: CGImage, historyEntry: CaptureHistoryEntry?)
    case copyColor(text: String)
    case ocr(image: CGImage, historyEntry: CaptureHistoryEntry?)
    case save(image: CGImage, historyEntry: CaptureHistoryEntry?)
    case quickSave(image: CGImage, historyEntry: CaptureHistoryEntry?)
    case cancel
}

@MainActor
final class SelectionOverlayController {
    private var panels: [OverlayPanel] = []
    private var views: [SelectionOverlayView] = []
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var flagsMonitor: Any?
    private var didFinish = false
    private let onComplete: (OverlayAction) -> Void
    private let historyStore: CaptureHistoryStore?

    init(
        displays: [CapturedDisplay],
        windowRectsByDisplay: [CGDirectDisplayID: [CGRect]],
        primaryDisplayHeight: CGFloat,
        enableAXElementSnap: Bool,
        historyStore: CaptureHistoryStore?,
        allowedHosts: Set<String>,
        autoLoginOnQR: Bool,
        mode: CaptureOverlayMode = .smart,
        initialSelection: (displayID: CGDirectDisplayID, rect: CGRect)? = nil,
        onComplete: @escaping (OverlayAction) -> Void
    ) {
        self.historyStore = historyStore
        self.onComplete = onComplete

        let axSnapper = enableAXElementSnap ? AXElementSnapper() : nil

        for display in displays {
            let panel = OverlayPanel(screenFrame: display.screen.frame)
            let view = SelectionOverlayView(
                frame: NSRect(origin: .zero, size: display.screen.frame.size),
                display: display,
                windowCandidates: windowRectsByDisplay[display.displayID] ?? [],
                primaryDisplayHeight: primaryDisplayHeight,
                axSnapper: axSnapper,
                historyStore: historyStore,
                allowedHosts: allowedHosts,
                autoLoginOnQR: autoLoginOnQR,
                mode: mode,
                initialSelectionRect: (initialSelection?.displayID == display.displayID) ? initialSelection?.rect : nil,
                onSelectionStarted: { [weak self] activeView in
                    self?.clearOtherSelections(except: activeView)
                },
                onAction: { [weak self] action in
                    self?.finish(with: action)
                }
            )
            panel.contentView = view
            view.showPointer(at: panel.convertPoint(fromScreen: NSEvent.mouseLocation))
            panel.display()
            panels.append(panel)
            views.append(view)
        }

        // Only the panel under the pointer takes keyboard focus. The foreground app stays active.
        let point = NSEvent.mouseLocation
        let keyPanel = panels.first { panel in
            if let initSel = initialSelection,
               let view = panel.contentView as? SelectionOverlayView,
               view.displayID == initSel.displayID {
                return true
            }
            return panel.frame.contains(point)
        } ?? panels.first
        for panel in panels where panel !== keyPanel {
            panel.orderFrontRegardless()
        }
        keyPanel?.makeKeyAndOrderFront(nil)
        for view in views {
            view.applyInitialSelectionIfNeeded()
        }
        NSCursor.crosshair.push()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak keyPanel] in
            guard let keyPanel, keyPanel.isKeyWindow else { return }
            (keyPanel.contentView as? SelectionOverlayView)?.updatePointerCursor()
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if self.views.contains(where: { $0.isEditingText }) {
                if event.keyCode == 53 { // Esc cancels inline text editor
                    self.views.forEach { $0.cancelTextEditing() }
                    return nil
                }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if event.keyCode == 36 && mods.contains(.command) { // ⌘Return commits text
                    self.views.forEach { $0.commitTextEditing() }
                    return nil
                }
                return event
            }
            return self.handleKeyEvent(event) ? nil : event
        }

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            DispatchQueue.main.async {
                guard let self, !self.views.contains(where: { $0.isEditingText }) else { return }
                _ = self.handleKeyEvent(event)
            }
        }

        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self, !self.didFinish else { return event }
            if event.keyCode == 56 || event.keyCode == 60 { // Left/Right Shift toggles HEX/RGB
                if event.modifierFlags.contains(.shift) {
                    self.views.forEach { $0.toggleColorFormatIfHovering() }
                }
            }
            return event
        }
    }

    func dismiss() {
        finish(with: .cancel)
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard !didFinish else { return false }
        if event.keyCode == 53 { // Esc
            finish(with: .cancel)
            return true
        }
        for view in views {
            if view.handleShortcutKey(event: event) {
                return true
            }
        }
        return false
    }

    private func clearOtherSelections(except activeView: SelectionOverlayView) {
        for view in views where view !== activeView {
            view.clearSelection()
        }
    }

    private func finish(with action: OverlayAction) {
        guard !didFinish else { return }
        didFinish = true

        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
        if let monitor = globalKeyMonitor {
            NSEvent.removeMonitor(monitor)
            globalKeyMonitor = nil
        }
        if let monitor = flagsMonitor {
            NSEvent.removeMonitor(monitor)
            flagsMonitor = nil
        }

        for view in views {
            view.cleanup()
        }
        for panel in panels {
            panel.close()
        }
        NSCursor.pop()
        panels.removeAll()
        views.removeAll()

        onComplete(action)
    }
}

private final class OverlayPanel: NSPanel {
    init(screenFrame: NSRect) {
        super.init(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        disableCursorRects()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class SelectionChromeView: NSView {
    var pointer: NSPoint? {
        didSet { needsDisplay = true }
    }
    var hoverSnapRect: NSRect? {
        didSet {
            if oldValue != hoverSnapRect { needsDisplay = true }
        }
    }
    var selectionRect: NSRect = .zero {
        didSet { needsDisplay = true }
    }
    var backingScaleFactor: CGFloat = 2.0
    var showColorAsHex: Bool = true
    var sampledColor: SampledRGBAColor?
    var baseImage: CGImage? {
        didSet {
            if oldValue !== baseImage { annotationCache.invalidate() }
        }
    }
    var croppedFallbackImage: CGImage? {
        didSet {
            if oldValue !== croppedFallbackImage { annotationCache.invalidate() }
        }
    }
    var annotations: [AnnotationItem] = []
    var draftAnnotation: AnnotationItem?
    var selectedAnnotationID: UUID?
    var historyBadgeText: String?
    let annotationCache = AnnotationOverlayCache()

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let hasSelection = selectionRect.width > 0 && selectionRect.height > 0
        let activeHighlightRect: NSRect? = hasSelection ? selectionRect : hoverSnapRect

        // Dim outside active selection / hovered window
        if let rect = activeHighlightRect, rect.width >= 2, rect.height >= 2 {
            ctx.saveGState()
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(rect)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.32).cgColor)
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
        } else {
            ctx.saveGState()
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.18).cgColor)
            ctx.fill(bounds)
            ctx.restoreGState()
        }

        if hasSelection {
            if let fallback = croppedFallbackImage {
                ctx.saveGState()
                ctx.interpolationQuality = .high
                ctx.draw(fallback, in: selectionRect)
                ctx.restoreGState()
            }

            // Render annotations clipped to the selection region (committed annotations cached offscreen)
            let annotationSource = croppedFallbackImage ?? baseImage
            let sourceRectInView: CGRect? = (croppedFallbackImage != nil) ? selectionRect : nil
            if let img = annotationSource, (!annotations.isEmpty || draftAnnotation != nil || selectedAnnotationID != nil) {
                AnnotationRenderer.drawInOverlay(
                    context: ctx,
                    items: annotations,
                    draftItem: draftAnnotation,
                    selectedID: selectedAnnotationID,
                    baseScreenImage: img,
                    viewSize: bounds.size,
                    clipRect: selectionRect,
                    sourceRectInView: sourceRectInView,
                    committedCache: annotationCache,
                    backingScale: backingScaleFactor
                )
            }

            // Crisp selection border
            let border = NSBezierPath(rect: selectionRect.insetBy(dx: 0.5, dy: 0.5))
            NSColor.white.withAlphaComponent(0.95).setStroke()
            border.lineWidth = 2.5
            border.stroke()
            NSColor.systemBlue.setStroke()
            border.lineWidth = 1.5
            border.stroke()

            // 8 resize handle squares (hidden when viewing cropped-only history fallback)
            if croppedFallbackImage == nil, selectionRect.width >= 16 && selectionRect.height >= 16 {
                for handle in SelectionResizeHandle.allCases {
                    let pt = SelectionGeometry.handlePoint(handle, in: selectionRect)
                    let hr = NSRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)
                    NSColor.white.setFill()
                    NSBezierPath(ovalIn: hr).fill()
                    NSColor.systemBlue.setStroke()
                    let stroke = NSBezierPath(ovalIn: hr)
                    stroke.lineWidth = 1.5
                    stroke.stroke()
                }
            }

            drawSizeBadge(for: selectionRect)
        } else if let snap = hoverSnapRect, snap.width >= 12, snap.height >= 12 {
            let border = NSBezierPath(rect: snap.insetBy(dx: 1, dy: 1))
            NSColor.systemBlue.withAlphaComponent(0.92).setStroke()
            border.lineWidth = 3.0
            border.stroke()
            drawSizeBadge(for: snap)
        }

        // History indicator pill at top-center
        if let badge = historyBadgeText {
            drawHistoryPill(badge)
        }

        // Pixel magnifier loupe & color picker when no selection is confirmed yet
        if !hasSelection, let pt = pointer, let img = baseImage {
            drawMagnifier(at: pt, image: img, in: ctx)
        }
    }

    private func drawSizeBadge(for rect: NSRect) {
        let pixelW = Int(round(rect.width * backingScaleFactor))
        let pixelH = Int(round(rect.height * backingScaleFactor))
        let sizeText = "\(pixelW) × \(pixelH)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let textSize = sizeText.size(withAttributes: attrs)
        let padX: CGFloat = 7
        let padY: CGFloat = 3
        let badgeW = textSize.width + padX * 2
        let badgeH = textSize.height + padY * 2
        var badgeY = rect.maxY + 6
        if badgeY + badgeH > bounds.maxY - 4 {
            badgeY = max(4, rect.maxY - badgeH - 6)
        }
        let badgeX = min(max(4, rect.minX), bounds.maxX - badgeW - 4)
        let badgeRect = NSRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)

        NSColor(white: 0.08, alpha: 0.82).setFill()
        NSBezierPath(roundedRect: badgeRect, xRadius: 5, yRadius: 5).fill()
        sizeText.draw(at: NSPoint(x: badgeRect.minX + padX, y: badgeRect.minY + padY), withAttributes: attrs)
    }

    private func drawHistoryPill(_ text: String) {
        let ns = text as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = ns.size(withAttributes: attrs)
        let w = ceil(size.width) + 24
        let h = ceil(size.height) + 12
        let rect = NSRect(x: (bounds.width - w) * 0.5, y: bounds.maxY - h - 18, width: w, height: h)
        NSColor(white: 0.08, alpha: 0.86).setFill()
        NSBezierPath(roundedRect: rect, xRadius: h * 0.5, yRadius: h * 0.5).fill()
        ns.draw(at: NSPoint(x: rect.minX + 12, y: rect.minY + 6), withAttributes: attrs)
    }

    private func drawMagnifier(at p: NSPoint, image: CGImage, in ctx: CGContext) {
        let gridCount = 11
        let cellSize: CGFloat = 10
        let gridSize = CGFloat(gridCount) * cellSize // 110×110
        let footerH: CGFloat = 46
        let totalW = gridSize
        let totalH = gridSize + footerH

        var ox = p.x + 20
        var oy = p.y - totalH - 20
        if ox + totalW > bounds.maxX - 6 { ox = p.x - totalW - 20 }
        if oy < 6 { oy = p.y + 20 }
        ox = max(6, min(ox, bounds.maxX - totalW - 6))
        oy = max(6, min(oy, bounds.maxY - totalH - 6))

        let container = NSRect(x: ox.rounded(), y: oy.rounded(), width: totalW, height: totalH)

        // Outer card
        ctx.saveGState()
        let cardPath = CGPath(roundedRect: container, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.setFillColor(NSColor(white: 0.10, alpha: 0.94).cgColor)
        ctx.addPath(cardPath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.clip()

        // Pixel grid source crop (11×11 pixels centered on cursor)
        let scaleX = CGFloat(image.width) / max(1, bounds.width)
        let scaleY = CGFloat(image.height) / max(1, bounds.height)
        let centerPX = Int(floor(p.x * scaleX))
        let centerPY = Int(floor((bounds.height - p.y) * scaleY))
        let half = gridCount / 2
        let srcRect = CGRect(
            x: max(0, min(centerPX - half, image.width - gridCount)),
            y: max(0, min(centerPY - half, image.height - gridCount)),
            width: min(gridCount, image.width),
            height: min(gridCount, image.height)
        )
        let gridRect = CGRect(x: container.minX, y: container.minY + footerH, width: gridSize, height: gridSize)
        if let patch = image.cropping(to: srcRect) {
            ctx.interpolationQuality = .none
            ctx.draw(patch, in: gridRect)
        }

        // Crosshair lines over center pixel
        let cx = gridRect.minX + CGFloat(half) * cellSize
        let cy = gridRect.minY + CGFloat(half) * cellSize
        ctx.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(1.0)
        ctx.stroke(CGRect(x: cx, y: cy, width: cellSize, height: cellSize))

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.28).cgColor)
        ctx.stroke(CGRect(x: gridRect.minX, y: cy + cellSize * 0.5, width: gridRect.width, height: 0.5))
        ctx.stroke(CGRect(x: cx + cellSize * 0.5, y: gridRect.minY, width: 0.5, height: gridRect.height))

        // Footer info
        let color = sampledColor ?? SampledRGBAColor(r: 0, g: 0, b: 0)
        let colorText = color.formatted(asHex: showColorAsHex)
        let swatchRect = CGRect(x: container.minX + 7, y: container.minY + 25, width: 12, height: 12)
        ctx.setFillColor(NSColor(
            srgbRed: CGFloat(color.r) / 255.0,
            green: CGFloat(color.g) / 255.0,
            blue: CGFloat(color.b) / 255.0,
            alpha: 1.0
        ).cgColor)
        ctx.fill(swatchRect)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(0.75)
        ctx.stroke(swatchRect)

        let monoAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let hintAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor(white: 0.72, alpha: 1.0)
        ]
        (colorText as NSString).draw(at: NSPoint(x: container.minX + 23, y: container.minY + 24), withAttributes: monoAttrs)
        let coordText = "(\(max(0, centerPX)), \(max(0, centerPY))) · C复制 · ⇧切" as NSString
        coordText.draw(at: NSPoint(x: container.minX + 7, y: container.minY + 6), withAttributes: hintAttrs)

        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(cardPath)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

@MainActor
private final class SelectionOverlayView: NSView, NSTextViewDelegate {
    private let display: CapturedDisplay
    private var activeScreenImage: CGImage
    private let liveScreenImage: CGImage
    private let chromeView: SelectionChromeView
    private let windowCandidates: [CGRect]
    private let primaryDisplayHeight: CGFloat
    private let axSnapper: AXElementSnapper?
    private let historyStore: CaptureHistoryStore?
    private let allowedHosts: Set<String>
    private let autoLoginOnQR: Bool
    private let mode: CaptureOverlayMode
    private let initialSelectionRect: CGRect?
    private let onSelectionStarted: (SelectionOverlayView) -> Void
    private let onAction: (OverlayAction) -> Void

    var displayID: CGDirectDisplayID { display.displayID }

    private var selectionRect: NSRect = .zero {
        didSet { chromeView.selectionRect = selectionRect }
    }
    private var hoverPoint: NSPoint?
    private var isDraggingNewSelection = false
    private var dragStartPoint: NSPoint?
    private var movingStartPoint: NSPoint?
    private var movingInitialRect: NSRect = .zero
    private var activeResizeHandle: SelectionResizeHandle?
    private var resizeInitialRect: NSRect = .zero

    private var lastTriggerSource: SelectionTriggerSource = .manualDrag(optionHeld: false)
    private var currentBaseCroppedImage: CGImage?
    private var currentRoute: SelectionActionRoute = .normalImage
    private var classificationToken = UUID()
    private let classificationQueue = DispatchQueue(label: "com.local.WeComLoginHelper.qrClassify", qos: .userInitiated)
    private var isClassifying = false
    private var pendingClassification: (image: CGImage, token: UUID, triggerSource: SelectionTriggerSource, allowedHosts: Set<String>, autoEnabled: Bool)?
    private var arrowClassifyWorkItem: DispatchWorkItem?
    private var isToolbarVisible = false

    // Annotations
    private var annotationDoc = AnnotationDocument()
    private var activeTool: AnnotationTool?
    private var selectedColor: AnnotationColor = .red
    private var strokePreset: AnnotationStrokePreset = .medium
    private var mosaicUsesBlur = false
    private var draftAnnotation: AnnotationItem?
    private var annotationDragStart: CGPoint?
    private var penPoints: [CGPoint] = []
    private var draggingAnnotationID: UUID?
    private var annotationDragLastPoint: CGPoint?

    // Inline text editor
    private var textEditorScroll: NSScrollView?
    private var textEditorView: NSTextView?
    private var textEditorOrigin: CGPoint = .zero
    var isEditingText: Bool { textEditorView != nil }

    // History replay
    private var historyIndex: Int = -1 // -1 = live capture
    private var isHistoryCroppedOnly = false
    private var toolbarView: OverlayToolbarView?

    init(
        frame: NSRect,
        display: CapturedDisplay,
        windowCandidates: [CGRect],
        primaryDisplayHeight: CGFloat,
        axSnapper: AXElementSnapper?,
        historyStore: CaptureHistoryStore?,
        allowedHosts: Set<String>,
        autoLoginOnQR: Bool,
        mode: CaptureOverlayMode = .smart,
        initialSelectionRect: CGRect? = nil,
        onSelectionStarted: @escaping (SelectionOverlayView) -> Void,
        onAction: @escaping (OverlayAction) -> Void
    ) {
        self.display = display
        self.liveScreenImage = display.image
        self.activeScreenImage = display.image
        self.windowCandidates = windowCandidates
        self.primaryDisplayHeight = primaryDisplayHeight
        self.axSnapper = axSnapper
        self.historyStore = historyStore
        self.allowedHosts = allowedHosts
        self.autoLoginOnQR = autoLoginOnQR
        self.mode = mode
        self.initialSelectionRect = initialSelectionRect
        self.onSelectionStarted = onSelectionStarted
        self.onAction = onAction

        self.chromeView = SelectionChromeView(frame: NSRect(origin: .zero, size: frame.size))
        self.chromeView.backingScaleFactor = display.screen.backingScaleFactor
        self.chromeView.baseImage = display.image
        self.chromeView.autoresizingMask = [.width, .height]
        super.init(frame: frame)

        wantsLayer = true
        layer?.contents = activeScreenImage
        layer?.contentsGravity = .resize
        addSubview(chromeView)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        ))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func showPointer(at point: NSPoint) {
        guard initialSelectionRect == nil, !isDraggingNewSelection, movingStartPoint == nil, activeResizeHandle == nil, selectionRect.isEmpty else { return }
        if bounds.contains(point) {
            hoverPoint = point
            chromeView.pointer = point
            chromeView.sampledColor = ColorSampler.samplePixel(in: activeScreenImage, atViewPoint: point, viewSize: bounds.size)
            updateHoverSnap(at: point)
        } else {
            hoverPoint = nil
            chromeView.pointer = nil
            chromeView.hoverSnapRect = nil
        }
    }

    func applyInitialSelectionIfNeeded() {
        guard let rect = initialSelectionRect else { return }
        let clamped = rect.intersection(bounds)
        guard !clamped.isNull, clamped.width >= 16, clamped.height >= 16 else { return }
        chromeView.pointer = nil
        chromeView.hoverSnapRect = nil
        selectionRect = clamped
        finalizeSelectionAndClassify(triggerSource: .editedSelection)
    }

    func updatePointerCursor() {
        if toolbarView == nil || activeTool != nil {
            NSCursor.crosshair.set()
        }
    }

    func toggleColorFormatIfHovering() {
        guard selectionRect.isEmpty, chromeView.pointer != nil else { return }
        chromeView.showColorAsHex.toggle()
        chromeView.needsDisplay = true
    }

    private func updateHoverSnap(at point: NSPoint) {
        if historyIndex >= 0 {
            chromeView.hoverSnapRect = nil
            return
        }
        let winSnap = SelectionGeometry.windowSnapRect(
            at: point,
            candidates: windowCandidates,
            displayBounds: bounds,
            minSize: 12
        )
        chromeView.hoverSnapRect = winSnap

        if let axSnapper {
            let screenPt = NSPoint(x: display.screen.frame.origin.x + point.x, y: display.screen.frame.origin.y + point.y)
            axSnapper.query(screenPoint: screenPt, displayFrame: display.screen.frame, primaryDisplayHeight: primaryDisplayHeight) { [weak self] axRect in
                guard let self, self.selectionRect.isEmpty, !self.isDraggingNewSelection else { return }
                if let axRect {
                    self.chromeView.hoverSnapRect = axRect
                }
            }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        updatePointerCursor()
        showPointer(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if selectionRect.isEmpty {
            if NSCursor.current != .crosshair { NSCursor.crosshair.set() }
            showPointer(at: pt)
            return
        }

        if let handle = SelectionGeometry.hitTestHandle(at: pt, in: selectionRect) {
            cursor(for: handle).set()
        } else if activeTool == .text {
            NSCursor.iBeam.set()
        } else if activeTool != nil && selectionRect.contains(pt) {
            NSCursor.crosshair.set()
        } else if selectionRect.contains(pt) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoverPoint = nil
        chromeView.pointer = nil
        chromeView.hoverSnapRect = nil
    }

    private func invalidatePendingClassification() {
        classificationToken = UUID()
        arrowClassifyWorkItem?.cancel()
        arrowClassifyWorkItem = nil
        pendingClassification = nil
    }

    func clearSelection() {
        cancelTextEditing()
        invalidatePendingClassification()
        chromeView.pointer = nil
        chromeView.hoverSnapRect = nil
        selectionRect = .zero
        currentBaseCroppedImage = nil
        currentRoute = .normalImage
        activeTool = nil
        annotationDoc.reset(items: [])
        draftAnnotation = nil
        chromeView.annotationCache.invalidate()
        syncAnnotationsToChrome()
        hideToolbar()
        isToolbarVisible = false
    }

    func cleanup() {
        cancelTextEditing()
        axSnapper?.cancelPending()
        chromeView.annotationCache.invalidate()
        invalidatePendingClassification()
    }

    // MARK: - Mouse Events

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)

        // Commit inline text if user clicks outside editor
        if isEditingText {
            commitTextEditing()
            return
        }

        chromeView.pointer = nil
        onSelectionStarted(self)

        // Double-click inside existing selection = copy & finish (Snipaste habit)
        if event.clickCount == 2,
           activeTool == nil,
           selectionRect.width >= 16,
           selectionRect.height >= 16,
           selectionRect.contains(pt),
           SelectionGeometry.hitTestHandle(at: pt, in: selectionRect) == nil {
            performOutputAction(.copy)
            return
        }

        // 1. Check 8 resize handles on existing selection
        if !isHistoryCroppedOnly,
           selectionRect.width >= 16,
           selectionRect.height >= 16,
           let handle = SelectionGeometry.hitTestHandle(at: pt, in: selectionRect) {
            invalidatePendingClassification()
            activeResizeHandle = handle
            resizeInitialRect = selectionRect
            lastTriggerSource = .editedSelection
            hideToolbar()
            return
        }

        // 2. Inside existing selection
        if selectionRect.width >= 16, selectionRect.height >= 16, selectionRect.contains(pt) {
            if let tool = activeTool {
                if tool == .text {
                    startTextEditing(at: pt)
                    return
                }
                if tool == .stepNumber {
                    let item = AnnotationItem(
                        kind: .stepNumber(center: pt, number: annotationDoc.nextStepNumber, radius: strokePreset.stepRadius),
                        color: selectedColor,
                        lineWidth: strokePreset.strokeWidth
                    )
                    annotationDoc.append(item)
                    annotationDoc.selectedID = nil
                    syncAnnotationsToChrome()
                    refreshToolbarState()
                    return
                }
                annotationDragStart = pt
                penPoints = [pt]
                annotationDoc.selectedID = nil
                syncAnnotationsToChrome()
                return
            }

            // No annotation tool active: hit-test existing annotation to select & drag-move
            if let hitID = annotationDoc.hitTest(at: pt) {
                annotationDoc.selectedID = hitID
                draggingAnnotationID = hitID
                annotationDragLastPoint = pt
                annotationDoc.beginInteractionUndoSnapshot()
                syncAnnotationsToChrome()
                refreshToolbarState()
                return
            } else if annotationDoc.selectedID != nil {
                annotationDoc.selectedID = nil
                syncAnnotationsToChrome()
                refreshToolbarState()
            }

            if isHistoryCroppedOnly { return }
            invalidatePendingClassification()
            movingStartPoint = pt
            movingInitialRect = selectionRect
            lastTriggerSource = .editedSelection
            hideToolbar()
            NSCursor.closedHand.set()
            return
        }

        // 3. Start a new selection (either clicking smart-snap window or dragging custom rect)
        if isHistoryCroppedOnly { return }
        invalidatePendingClassification()
        hideToolbar()
        isDraggingNewSelection = true
        dragStartPoint = pt
        movingStartPoint = nil
        activeResizeHandle = nil
        activeTool = nil
        annotationDoc.reset(items: [])
        draftAnnotation = nil
        syncAnnotationsToChrome()
        selectionRect = NSRect(origin: pt, size: .zero)
        currentBaseCroppedImage = nil
        currentRoute = .normalImage
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))

        if let handle = activeResizeHandle {
            selectionRect = SelectionGeometry.resizedRect(
                from: resizeInitialRect,
                handle: handle,
                to: pt,
                bounds: bounds,
                minSize: 16
            )
            return
        }

        if let dragID = draggingAnnotationID, let last = annotationDragLastPoint {
            let dx = pt.x - last.x
            let dy = pt.y - last.y
            annotationDragLastPoint = pt
            annotationDoc.translateItem(id: dragID, dx: dx, dy: dy)
            syncAnnotationsToChrome()
            return
        }

        if let start = annotationDragStart, let tool = activeTool {
            let clampedPt = clampToSelection(pt)
            switch tool {
            case .rectangle:
                draftAnnotation = AnnotationItem(
                    kind: .rectangle(rect: rectBetween(start, clampedPt)),
                    color: selectedColor,
                    lineWidth: strokePreset.strokeWidth
                )
            case .ellipse:
                draftAnnotation = AnnotationItem(
                    kind: .ellipse(rect: rectBetween(start, clampedPt)),
                    color: selectedColor,
                    lineWidth: strokePreset.strokeWidth
                )
            case .arrow:
                draftAnnotation = AnnotationItem(
                    kind: .arrow(start: start, end: clampedPt),
                    color: selectedColor,
                    lineWidth: strokePreset.strokeWidth
                )
            case .pen:
                penPoints.append(clampedPt)
                draftAnnotation = AnnotationItem(
                    kind: .pen(points: penPoints),
                    color: selectedColor,
                    lineWidth: strokePreset.strokeWidth
                )
            case .highlighter:
                penPoints.append(clampedPt)
                draftAnnotation = AnnotationItem(
                    kind: .highlighter(points: penPoints),
                    color: selectedColor,
                    lineWidth: strokePreset.highlighterWidth
                )
            case .mosaic:
                draftAnnotation = AnnotationItem(
                    kind: .mosaic(rect: rectBetween(start, clampedPt), blockSize: strokePreset.mosaicBlock),
                    color: selectedColor,
                    lineWidth: 1
                )
            case .blur:
                draftAnnotation = AnnotationItem(
                    kind: .blur(rect: rectBetween(start, clampedPt), radius: strokePreset.blurRadius),
                    color: selectedColor,
                    lineWidth: 1
                )
            case .text, .stepNumber:
                break
            }
            syncAnnotationsToChrome()
            return
        }

        if let start = dragStartPoint {
            let minX = min(start.x, pt.x)
            let minY = min(start.y, pt.y)
            selectionRect = NSRect(x: minX, y: minY, width: abs(pt.x - start.x), height: abs(pt.y - start.y))
        } else if let moveStart = movingStartPoint {
            let dx = pt.x - moveStart.x
            let dy = pt.y - moveStart.y
            selectionRect = SelectionGeometry.nudgedRect(movingInitialRect, dx: dx, dy: dy, bounds: bounds)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))

        if draggingAnnotationID != nil {
            draggingAnnotationID = nil
            annotationDragLastPoint = nil
            refreshToolbarState()
            return
        }

        if annotationDragStart != nil {
            annotationDragStart = nil
            if let draft = draftAnnotation {
                if isMeaningfulAnnotation(draft) {
                    annotationDoc.append(draft)
                }
                draftAnnotation = nil
                penPoints.removeAll()
                syncAnnotationsToChrome()
                refreshToolbarState()
            }
            return
        }

        if activeResizeHandle != nil {
            activeResizeHandle = nil
            finalizeSelectionAndClassify(triggerSource: .editedSelection)
            return
        }

        if movingStartPoint != nil {
            movingStartPoint = nil
            finalizeSelectionAndClassify(triggerSource: .editedSelection)
            return
        }

        if isDraggingNewSelection {
            isDraggingNewSelection = false
            dragStartPoint = nil
            let optionHeld = event.modifierFlags.contains(.option)

            if selectionRect.width >= 16 && selectionRect.height >= 16 {
                finalizeSelectionAndClassify(triggerSource: .manualDrag(optionHeld: optionHeld))
            } else if let snap = chromeView.hoverSnapRect, snap.width >= 16, snap.height >= 16 {
                // Single-click smart-snap selects the hovered window and ALWAYS stays on toolbar.
                selectionRect = snap
                finalizeSelectionAndClassify(triggerSource: .smartSnapClick)
            } else {
                clearSelection()
                showPointer(at: pt)
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if isEditingText {
            cancelTextEditing()
            return
        }
        // Snipaste right-click logic: clear selection first; second right-click cancels.
        if selectionRect.width > 0 || selectionRect.height > 0 {
            if isHistoryCroppedOnly {
                historyIndex = -1
                isHistoryCroppedOnly = false
                activeScreenImage = liveScreenImage
                layer?.contents = liveScreenImage
                layer?.backgroundColor = nil
                chromeView.croppedFallbackImage = nil
                chromeView.baseImage = liveScreenImage
                chromeView.historyBadgeText = nil
            }
            clearSelection()
            showPointer(at: convert(event.locationInWindow, from: nil))
        } else {
            onAction(.cancel)
        }
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        if !handleShortcutKey(event: event) {
            super.keyDown(with: event)
        }
    }

    func handleShortcutKey(event: NSEvent) -> Bool {
        if isEditingText { return false }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if event.keyCode == 53 { // Esc
            onAction(.cancel)
            return true
        }

        // Color picker copy while hovering before selection
        if selectionRect.isEmpty && mods.isEmpty && chars == "c" {
            if let pt = hoverPoint,
               let color = ColorSampler.samplePixel(in: activeScreenImage, atViewPoint: pt, viewSize: bounds.size) {
                onAction(.copyColor(text: color.formatted(asHex: chromeView.showColorAsHex)))
                return true
            }
        }

        // History replay via , / .
        if mods.isEmpty && (chars == "," || chars == ".") {
            if stepHistory(delta: chars == "," ? 1 : -1) {
                return true
            }
        }

        guard selectionRect.width >= 16 && selectionRect.height >= 16 else {
            return false
        }

        // Arrow keys nudge selection (1px or 10px with Shift)
        if !isHistoryCroppedOnly, let (dx, dy) = arrowDelta(for: event.keyCode) {
            let step: CGFloat = mods.contains(.shift) ? 10 : 1
            selectionRect = SelectionGeometry.nudgedRect(selectionRect, dx: dx * step, dy: dy * step, bounds: bounds)
            lastTriggerSource = .editedSelection
            toolbarView?.layoutRelative(to: selectionRect, in: bounds)
            finalizeSelectionAndClassify(triggerSource: .editedSelection, debounceInterval: 0.1)
            return true
        }

        // Undo / Redo annotations
        if mods == .command && chars == "z" {
            if annotationDoc.undo() {
                syncAnnotationsToChrome()
                refreshToolbarState()
            }
            return true
        }
        if (mods == [.command, .shift] && chars == "z") || (mods == .command && chars == "y") {
            if annotationDoc.redo() {
                syncAnnotationsToChrome()
                refreshToolbarState()
            }
            return true
        }

        // Delete selected annotation
        if event.keyCode == 51 || event.keyCode == 117 { // Backspace / Forward Delete
            if annotationDoc.deleteSelected() {
                syncAnnotationsToChrome()
                refreshToolbarState()
                return true
            }
        }

        // Digit shortcuts 1–8 switch annotation tools (Snipaste local shortcuts)
        if mods.isEmpty, let tool = SelectionGeometry.annotationTool(forDigitKey: chars, mosaicUsesBlur: mosaicUsesBlur) {
            commitTextEditing()
            if activeTool == tool {
                activeTool = nil
            } else {
                activeTool = tool
            }
            annotationDoc.selectedID = nil
            syncAnnotationsToChrome()
            refreshToolbarState()
            return true
        }

        // Output shortcuts
        if event.keyCode == 36 || (mods == .command && chars == "c") {
            performOutputAction(.copy)
            return true
        }
        if (mods.isEmpty && (chars == "p" || chars == "t")) || (mods == .command && chars == "t") {
            performOutputAction(.pin)
            return true
        }
        if mods.isEmpty && chars == "o" {
            performOutputAction(.ocr)
            return true
        }
        if mods == [.command, .shift] && chars == "s" {
            performOutputAction(.quickSave)
            return true
        }
        if mods == .command && chars == "s" {
            performOutputAction(.save)
            return true
        }
        return false
    }

    private func arrowDelta(for keyCode: UInt16) -> (CGFloat, CGFloat)? {
        switch keyCode {
        case 123: return (-1, 0) // Left
        case 124: return (1, 0)  // Right
        case 125: return (0, -1) // Down (AppKit Y-up)
        case 126: return (0, 1)  // Up
        default: return nil
        }
    }

    // MARK: - Classification & Output

    private func finalizeSelectionAndClassify(triggerSource: SelectionTriggerSource, debounceInterval: TimeInterval = 0) {
        lastTriggerSource = triggerSource
        if isHistoryCroppedOnly {
            currentBaseCroppedImage = activeScreenImage
            currentRoute = .normalImage
            showToolbar(for: .normalImage)
            return
        }
        guard let cropped = SelectionRouter.cropImage(
            activeScreenImage,
            selectionInView: selectionRect,
            viewSize: bounds.size
        ) else {
            clearSelection()
            return
        }

        currentBaseCroppedImage = cropped
        invalidatePendingClassification()
        let token = classificationToken
        let allowed = allowedHosts
        let autoEnabled = autoLoginOnQR

        // History replay always opens toolbar so user can inspect or re-export.
        if case .historyReplay = triggerSource {
            currentRoute = .normalImage
            showToolbar(for: .normalImage)
            return
        }

        switch mode {
        case .autoCopy:
            currentRoute = .normalImage
            performOutputAction(.copy)
            return
        case .autoPin:
            currentRoute = .normalImage
            performOutputAction(.pin)
            return
        case .captureOnly:
            currentRoute = .normalImage
            showToolbar(for: .normalImage)
            return
        case .smart:
            break
        }

        let enqueue: () -> Void = { [weak self] in
            guard let self,
                  self.classificationToken == token,
                  !self.isDraggingNewSelection,
                  self.activeResizeHandle == nil,
                  self.movingStartPoint == nil,
                  self.selectionRect.width >= 16,
                  self.selectionRect.height >= 16 else {
                return
            }
            self.pendingClassification = (
                image: cropped,
                token: token,
                triggerSource: triggerSource,
                allowedHosts: allowed,
                autoEnabled: autoEnabled
            )
            self.drainClassificationQueue()
        }

        if debounceInterval > 0 {
            let workItem = DispatchWorkItem(block: enqueue)
            arrowClassifyWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
        } else {
            enqueue()
        }
    }

    private func drainClassificationQueue() {
        guard !isClassifying, let job = pendingClassification else { return }
        pendingClassification = nil
        isClassifying = true

        classificationQueue.async { [weak self] in
            let route = SelectionRouter.classify(cgImage: job.image, allowedHosts: job.allowedHosts)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isClassifying = false
                self.drainClassificationQueue()

                guard self.classificationToken == job.token,
                      !self.isDraggingNewSelection,
                      self.activeResizeHandle == nil,
                      self.movingStartPoint == nil,
                      self.selectionRect.width >= 16,
                      self.selectionRect.height >= 16 else {
                    return
                }
                self.currentRoute = route

                if SelectionRouter.shouldAutoLoginOnQR(route: route, autoLoginEnabled: job.autoEnabled, source: job.triggerSource),
                   case .weComLogin(let url, _) = route {
                    self.onAction(.weComLogin(url: url, screenRect: self.selectionInScreenCoords()))
                    return
                }
                self.showToolbar(for: route)
            }
        }
    }

    private enum OutputKind {
        case pin
        case copy
        case ocr
        case save
        case quickSave
    }

    private func performOutputAction(_ kind: OutputKind) {
        if isEditingText {
            commitTextEditing()
        }
        guard let baseCropped = currentBaseCroppedImage ?? (isHistoryCroppedOnly ? activeScreenImage : SelectionRouter.cropImage(
            activeScreenImage,
            selectionInView: selectionRect,
            viewSize: bounds.size
        )) else {
            return
        }

        let composite: CGImage
        if kind == .ocr || annotationDoc.items.isEmpty {
            composite = baseCropped
        } else if isHistoryCroppedOnly {
            composite = AnnotationRenderer.renderComposite(
                baseImage: baseCropped,
                selectionInView: CGRect(origin: .zero, size: selectionRect.size),
                viewSize: selectionRect.size,
                items: annotationDoc.items.map { $0.translated(dx: -selectionRect.minX, dy: -selectionRect.minY) }
            ) ?? baseCropped
        } else {
            composite = AnnotationRenderer.renderComposite(
                baseImage: activeScreenImage,
                selectionInView: selectionRect,
                viewSize: bounds.size,
                items: annotationDoc.items
            ) ?? baseCropped
        }

        let historyEntry = buildHistoryEntryIfAllowed(baseCropped: baseCropped, rendered: composite)

        switch kind {
        case .pin:
            onAction(.pin(image: composite, screenRect: selectionInScreenCoords(), historyEntry: historyEntry))
        case .copy:
            onAction(.copyImage(image: composite, historyEntry: historyEntry))
        case .ocr:
            onAction(.ocr(image: baseCropped, historyEntry: historyEntry))
        case .save:
            onAction(.save(image: composite, historyEntry: historyEntry))
        case .quickSave:
            onAction(.quickSave(image: composite, historyEntry: historyEntry))
        }

        // Encode full-screen JPEG snapshot asynchronously AFTER recording history entry (zero wait on export).
        if let entry = historyEntry, historyIndex == -1, let store = historyStore {
            let imageToEncode = activeScreenImage
            let entryID = entry.id
            DispatchQueue.global(qos: .utility).async {
                guard let jpegData = Self.encodeSnapshotJPEG(imageToEncode) else { return }
                DispatchQueue.main.async {
                    store.updateScreenSnapshot(id: entryID, data: jpegData)
                }
            }
        }
    }

    private func buildHistoryEntryIfAllowed(baseCropped: CGImage, rendered: CGImage) -> CaptureHistoryEntry? {
        // Hard privacy rule: only plain .normalImage captures may enter in-memory history.
        guard currentRoute == .normalImage else { return nil }
        let inheritedSnapshot: Data? = (historyIndex >= 0) ? historyStore?.entry(at: historyIndex)?.screenSnapshotData : nil
        return CaptureHistoryEntry(
            displayID: display.displayID,
            displaySize: bounds.size,
            selectionRect: selectionRect,
            annotations: annotationDoc.items,
            baseCroppedImage: baseCropped,
            renderedImage: rendered,
            screenSnapshotData: inheritedSnapshot
        )
    }

    private nonisolated static func encodeSnapshotJPEG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.72]
        CGImageDestinationAddImage(dest, image, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // MARK: - History Replay (, / .)

    private func stepHistory(delta: Int) -> Bool {
        guard let store = historyStore, !store.isEmpty else { return false }
        let nextIndex = historyIndex + delta
        if nextIndex < -1 { return false }
        if nextIndex >= store.count { return false }

        historyIndex = nextIndex
        chromeView.annotationCache.invalidate()
        if historyIndex == -1 {
            isHistoryCroppedOnly = false
            activeScreenImage = liveScreenImage
            layer?.contents = activeScreenImage
            layer?.backgroundColor = nil
            chromeView.croppedFallbackImage = nil
            chromeView.baseImage = activeScreenImage
            chromeView.historyBadgeText = nil
            clearSelection()
            showPointer(at: convert(NSEvent.mouseLocation, from: nil))
            return true
        }

        guard let entry = store.entry(at: historyIndex) else { return false }
        let clampedRect = entry.selectionRect.intersection(bounds)
        let targetRect = (clampedRect.width >= 16 && clampedRect.height >= 16) ? clampedRect : entry.selectionRect

        if let data = entry.screenSnapshotData,
           let src = CGImageSourceCreateWithData(data as CFData, nil),
           let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            isHistoryCroppedOnly = false
            activeScreenImage = decoded
            layer?.contents = decoded
            layer?.backgroundColor = nil
            chromeView.croppedFallbackImage = nil
            chromeView.baseImage = decoded
            chromeView.pointer = nil
            chromeView.hoverSnapRect = nil
            chromeView.historyBadgeText = "历史 \(historyIndex + 1)/\(store.count)  ·  , / . 切换"
            selectionRect = targetRect
            annotationDoc.reset(items: entry.annotations)
            draftAnnotation = nil
            syncAnnotationsToChrome()
            finalizeSelectionAndClassify(triggerSource: .historyReplay)
        } else {
            // Never fall back to liveScreenImage when a history entry lacks a full-screen snapshot.
            isHistoryCroppedOnly = true
            activeScreenImage = entry.baseCroppedImage
            currentBaseCroppedImage = entry.baseCroppedImage
            layer?.contents = nil
            layer?.backgroundColor = NSColor(white: 0.08, alpha: 1.0).cgColor
            chromeView.croppedFallbackImage = entry.baseCroppedImage
            chromeView.baseImage = entry.baseCroppedImage
            chromeView.pointer = nil
            chromeView.hoverSnapRect = nil
            chromeView.historyBadgeText = "历史 \(historyIndex + 1)/\(store.count)（仅选区） ·  , / . 切换"
            selectionRect = targetRect
            annotationDoc.reset(items: entry.annotations)
            draftAnnotation = nil
            syncAnnotationsToChrome()
            currentRoute = .normalImage
            showToolbar(for: .normalImage)
        }
        return true
    }

    // MARK: - Inline Text Editor

    private func startTextEditing(at point: CGPoint) {
        commitTextEditing()
        textEditorOrigin = point

        let fontSize = strokePreset.fontSize
        let font = NSFont(name: "PingFangSC-Semibold", size: fontSize) ?? .systemFont(ofSize: fontSize, weight: .semibold)
        let color = NSColor(cgColor: selectedColor.cgColor) ?? .systemRed

        let maxW = max(120, selectionRect.maxX - point.x - 4)
        let maxH = max(fontSize * 1.8, point.y - selectionRect.minY - 4)
        let initialW = min(220, maxW)
        let initialH = min(fontSize * 1.8, maxH)

        let scroll = NSScrollView(frame: NSRect(x: point.x, y: point.y - initialH, width: initialW, height: initialH))
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 4
        scroll.layer?.borderWidth = 1.2
        scroll.layer?.borderColor = NSColor.systemBlue.cgColor

        let tv = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.isRichText = false
        tv.drawsBackground = false
        tv.font = font
        tv.textColor = color
        tv.insertionPointColor = color
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
        tv.textContainerInset = NSSize(width: 4, height: 2)
        tv.delegate = self

        scroll.documentView = tv
        addSubview(scroll)
        textEditorScroll = scroll
        textEditorView = tv

        window?.makeFirstResponder(tv)
    }

    func commitTextEditing() {
        guard let tv = textEditorView else { return }
        let text = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        textEditorScroll?.removeFromSuperview()
        textEditorScroll = nil
        textEditorView = nil

        if !text.isEmpty {
            let item = AnnotationItem(
                kind: .text(origin: textEditorOrigin, text: text, fontSize: strokePreset.fontSize),
                color: selectedColor,
                lineWidth: strokePreset.strokeWidth
            )
            annotationDoc.append(item)
            syncAnnotationsToChrome()
            refreshToolbarState()
        }
        window?.makeFirstResponder(self)
    }

    func cancelTextEditing() {
        textEditorScroll?.removeFromSuperview()
        textEditorScroll = nil
        textEditorView = nil
        window?.makeFirstResponder(self)
    }

    func textDidChange(_ notification: Notification) {
        guard let tv = textEditorView, let scroll = textEditorScroll else { return }
        let maxW = max(120, selectionRect.maxX - textEditorOrigin.x - 4)
        let maxH = max(strokePreset.fontSize * 1.8, textEditorOrigin.y - selectionRect.minY - 4)
        let measured = AnnotationRenderer.measureText(tv.string.isEmpty ? " " : tv.string, fontSize: strokePreset.fontSize)
        let targetW = min(maxW, max(160, measured.width + 24))
        let targetH = min(maxH, max(strokePreset.fontSize * 1.8, measured.height + 10))
        scroll.frame = NSRect(x: textEditorOrigin.x, y: textEditorOrigin.y - targetH, width: targetW, height: targetH)
    }

    // MARK: - Toolbar

    private func hideToolbar() {
        toolbarView?.removeFromSuperview()
        toolbarView = nil
        isToolbarVisible = false
    }

    private func showToolbar(for route: SelectionActionRoute) {
        currentRoute = route
        let state = makeToolbarState()
        if let existing = toolbarView {
            existing.update(state: state)
            existing.layoutRelative(to: selectionRect, in: bounds)
            isToolbarVisible = true
            return
        }

        let bar = OverlayToolbarView(state: state)
        bar.onWeComLogin = { [weak self] in
            guard let self, case .weComLogin(let url, _) = self.currentRoute else { return }
            self.onAction(.weComLogin(url: url, screenRect: self.selectionInScreenCoords()))
        }
        bar.onTrustHostAndLogin = { [weak self] url, host in
            guard let self,
                  let candidateHost = URLValidator.candidateLoginHost(for: url),
                  candidateHost == host.lowercased(),
                  !URLValidator.hostMatches(candidateHost, allowedPatterns: self.allowedHosts) else { return }
            self.onAction(.trustHostAndLogin(url: url, host: candidateHost, screenRect: self.selectionInScreenCoords()))
        }
        bar.onSelectTool = { [weak self] tool in
            guard let self else { return }
            self.commitTextEditing()
            self.activeTool = tool
            self.annotationDoc.selectedID = nil
            self.syncAnnotationsToChrome()
            self.refreshToolbarState()
        }
        bar.onSelectColor = { [weak self] color in
            guard let self else { return }
            self.selectedColor = color
            self.textEditorView?.textColor = NSColor(cgColor: color.cgColor) ?? .systemRed
            self.refreshToolbarState()
        }
        bar.onSelectPreset = { [weak self] preset in
            guard let self else { return }
            self.strokePreset = preset
            self.refreshToolbarState()
        }
        bar.onToggleMosaicMode = { [weak self] useBlur in
            guard let self else { return }
            self.mosaicUsesBlur = useBlur
            self.activeTool = useBlur ? .blur : .mosaic
            self.refreshToolbarState()
        }
        bar.onUndo = { [weak self] in
            guard let self else { return }
            if self.annotationDoc.undo() {
                self.syncAnnotationsToChrome()
                self.refreshToolbarState()
            }
        }
        bar.onRedo = { [weak self] in
            guard let self else { return }
            if self.annotationDoc.redo() {
                self.syncAnnotationsToChrome()
                self.refreshToolbarState()
            }
        }
        bar.onPin = { [weak self] in self?.performOutputAction(.pin) }
        bar.onCopy = { [weak self] in self?.performOutputAction(.copy) }
        bar.onOCR = { [weak self] in self?.performOutputAction(.ocr) }
        bar.onSave = { [weak self] in self?.performOutputAction(.save) }
        bar.onCancel = { [weak self] in self?.onAction(.cancel) }

        addSubview(bar)
        bar.layoutRelative(to: selectionRect, in: bounds)
        toolbarView = bar
        isToolbarVisible = true
        NSCursor.arrow.set()
    }

    private func refreshToolbarState() {
        guard let bar = toolbarView else { return }
        bar.update(state: makeToolbarState())
        bar.layoutRelative(to: selectionRect, in: bounds)
    }

    private func makeToolbarState() -> OverlayToolbarView.State {
        OverlayToolbarView.State(
            route: currentRoute,
            activeTool: activeTool,
            selectedColor: selectedColor,
            strokePreset: strokePreset,
            mosaicUsesBlur: mosaicUsesBlur,
            canUndo: annotationDoc.canUndo,
            canRedo: annotationDoc.canRedo,
            hasSelectedAnnotation: annotationDoc.selectedID != nil
        )
    }

    private func syncAnnotationsToChrome() {
        chromeView.annotations = annotationDoc.items
        chromeView.draftAnnotation = draftAnnotation
        chromeView.selectedAnnotationID = annotationDoc.selectedID
        chromeView.needsDisplay = true
    }

    // MARK: - Helpers

    private func isMeaningfulAnnotation(_ item: AnnotationItem) -> Bool {
        switch item.kind {
        case .rectangle(let r), .ellipse(let r), .mosaic(let r, _), .blur(let r, _):
            let s = r.standardized
            return s.width >= 4 && s.height >= 4
        case .arrow(let s, let e):
            return hypot(e.x - s.x, e.y - s.y) >= 6
        case .pen(let pts), .highlighter(let pts):
            return pts.count >= 2
        case .text(_, let text, _):
            return !text.isEmpty
        case .stepNumber:
            return true
        }
    }

    private func rectBetween(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func clampToBounds(_ pt: NSPoint) -> NSPoint {
        NSPoint(
            x: min(max(bounds.minX, pt.x), bounds.maxX),
            y: min(max(bounds.minY, pt.y), bounds.maxY)
        )
    }

    private func clampToSelection(_ pt: NSPoint) -> NSPoint {
        NSPoint(
            x: min(max(selectionRect.minX, pt.x), selectionRect.maxX),
            y: min(max(selectionRect.minY, pt.y), selectionRect.maxY)
        )
    }

    private func selectionInScreenCoords() -> CGRect {
        let origin = display.screen.frame.origin
        return CGRect(
            x: origin.x + selectionRect.origin.x,
            y: origin.y + selectionRect.origin.y,
            width: selectionRect.width,
            height: selectionRect.height
        )
    }

    private func cursor(for handle: SelectionResizeHandle) -> NSCursor {
        switch handle {
        case .top, .bottom: return .resizeUpDown
        case .left, .right: return .resizeLeftRight
        case .topLeft, .bottomRight, .topRight, .bottomLeft: return .crosshair
        }
    }
}
