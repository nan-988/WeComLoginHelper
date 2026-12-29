import AppKit
import CoreGraphics
import Foundation
import WeComLoginCore

@MainActor
final class PinWindowManager {
    static let shared = PinWindowManager()

    private var panels: [PinnedImagePanel] = []
    private(set) var areAllHidden = false
    var onStateChanged: (() -> Void)?

    var count: Int { panels.count }
    var clickThroughCount: Int { panels.filter { $0.isClickThrough }.count }

    func pin(
        image: CGImage,
        screenRect: CGRect,
        sourceText: String? = nil,
        doubleClickActionProvider: @escaping () -> PinDoubleClickAction,
        onCopy: @escaping (CGImage) -> Void,
        onCopyText: ((String) -> Void)? = nil,
        onOCR: @escaping (CGImage) -> Void,
        onSave: @escaping (CGImage) -> Void,
        onQuickSave: @escaping (CGImage) -> Void
    ) {
        if areAllHidden {
            areAllHidden = false
            for p in panels {
                p.orderFrontRegardless()
            }
        }

        let panel = PinnedImagePanel(
            image: image,
            screenRect: screenRect,
            sourceText: sourceText,
            doubleClickActionProvider: doubleClickActionProvider,
            onCopy: onCopy,
            onCopyText: onCopyText,
            onOCR: onOCR,
            onSave: onSave,
            onQuickSave: onQuickSave,
            onClickThroughChanged: { [weak self] in
                self?.onStateChanged?()
            },
            onToggleHideAll: { [weak self] in
                self?.toggleHideAll()
            },
            onClosePanel: { [weak self] closedPanel in
                self?.removePanel(closedPanel)
            },
            onCloseAll: { [weak self] in
                self?.closeAll()
            }
        )
        panels.append(panel)
        panel.orderFrontRegardless()
        onStateChanged?()
    }

    func toggleHideAll() {
        guard !panels.isEmpty else { return }
        areAllHidden.toggle()
        for panel in panels {
            if areAllHidden {
                panel.orderOut(nil)
            } else {
                panel.orderFrontRegardless()
            }
        }
        onStateChanged?()
    }

    @discardableResult
    func toggleAllClickThrough() -> Bool {
        let next = PinInteractionLogic.nextClickThroughAllState(
            totalPins: panels.count,
            clickThroughCount: clickThroughCount
        )
        guard !panels.isEmpty else { return false }
        var changed = false
        for panel in panels where panel.isClickThrough != next {
            panel.setClickThrough(next)
            changed = true
        }
        if changed {
            onStateChanged?()
        }
        return next
    }

    func disableAllClickThrough() {
        var changed = false
        for panel in panels where panel.isClickThrough {
            panel.setClickThrough(false)
            changed = true
        }
        if changed {
            onStateChanged?()
        }
    }

    func closeAll() {
        let current = panels
        panels.removeAll()
        areAllHidden = false
        for panel in current {
            panel.orderOut(nil)
            panel.close()
        }
        onStateChanged?()
    }

    private func removePanel(_ panel: PinnedImagePanel) {
        panels.removeAll { $0 === panel }
        if panels.isEmpty {
            areAllHidden = false
        }
        panel.orderOut(nil)
        panel.close()
        onStateChanged?()
    }
}

final class PinnedImagePanel: NSPanel {
    static let shadowInset: CGFloat = 14

    private let cgImage: CGImage
    private let originalSize: NSSize
    private let sourceText: String?
    private let doubleClickActionProvider: () -> PinDoubleClickAction
    private var currentScale: CGFloat = 1.0
    private var rotationSteps: Int = 0 // 0, 1, 2, 3 (90° CW increments)
    private var flipHorizontal = false
    private var flipVertical = false
    private var isThumbnail = false
    private var savedNormalFrame: NSRect = .zero
    private(set) var isClickThrough = false

    private let onCopy: (CGImage) -> Void
    private let onCopyText: ((String) -> Void)?
    private let onOCR: (CGImage) -> Void
    private let onSave: (CGImage) -> Void
    private let onQuickSave: (CGImage) -> Void
    private let onClickThroughChanged: () -> Void
    private let onToggleHideAll: () -> Void
    private let onClosePanel: (PinnedImagePanel) -> Void
    private let onCloseAll: () -> Void

    private var contentViewRef: PinnedImageContentView!

    init(
        image: CGImage,
        screenRect: CGRect,
        sourceText: String?,
        doubleClickActionProvider: @escaping () -> PinDoubleClickAction,
        onCopy: @escaping (CGImage) -> Void,
        onCopyText: ((String) -> Void)?,
        onOCR: @escaping (CGImage) -> Void,
        onSave: @escaping (CGImage) -> Void,
        onQuickSave: @escaping (CGImage) -> Void,
        onClickThroughChanged: @escaping () -> Void,
        onToggleHideAll: @escaping () -> Void,
        onClosePanel: @escaping (PinnedImagePanel) -> Void,
        onCloseAll: @escaping () -> Void
    ) {
        self.cgImage = image
        let cardW = max(48, screenRect.width)
        let cardH = max(48, screenRect.height)
        self.originalSize = NSSize(width: cardW, height: cardH)
        self.sourceText = sourceText
        self.doubleClickActionProvider = doubleClickActionProvider
        self.onCopy = onCopy
        self.onCopyText = onCopyText
        self.onOCR = onOCR
        self.onSave = onSave
        self.onQuickSave = onQuickSave
        self.onClickThroughChanged = onClickThroughChanged
        self.onToggleHideAll = onToggleHideAll
        self.onClosePanel = onClosePanel
        self.onCloseAll = onCloseAll

        let inset = Self.shadowInset
        let initialRect = NSRect(
            x: screenRect.origin.x - inset,
            y: screenRect.origin.y - inset,
            width: cardW + inset * 2,
            height: cardH + inset * 2
        )

        super.init(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false

        let view = PinnedImageContentView(
            frame: NSRect(origin: .zero, size: initialRect.size),
            shadowInset: inset,
            image: image,
            sourceText: sourceText,
            onDoubleClick: { [weak self] in
                guard let self else { return }
                switch self.doubleClickActionProvider() {
                case .close:
                    self.onClosePanel(self)
                case .toggleThumbnail:
                    self.toggleThumbnail()
                }
            },
            onCopy: { [weak self] in
                guard let self else { return }
                self.onCopy(self.cgImage)
            },
            onCopyText: (sourceText != nil && onCopyText != nil) ? { [weak self] in
                guard let self, let text = self.sourceText else { return }
                self.onCopyText?(text)
            } : nil,
            onOCR: { [weak self] in
                guard let self else { return }
                self.onOCR(self.cgImage)
            },
            onSave: { [weak self] in
                guard let self else { return }
                self.onSave(self.cgImage)
            },
            onQuickSave: { [weak self] in
                guard let self else { return }
                self.onQuickSave(self.cgImage)
            },
            onRotate: { [weak self] delta in
                self?.rotate(steps: delta)
            },
            onFlipH: { [weak self] in
                self?.toggleFlipHorizontal()
            },
            onFlipV: { [weak self] in
                self?.toggleFlipVertical()
            },
            onToggleThumbnail: { [weak self] in
                self?.toggleThumbnail()
            },
            onToggleClickThrough: { [weak self] in
                guard let self else { return }
                self.setClickThrough(!self.isClickThrough)
            },
            onResetAll: { [weak self] in
                self?.resetAll()
            },
            onSetAlpha: { [weak self] alpha in
                self?.applyAlpha(alpha, showHUD: true)
            },
            onToggleHideAll: { [weak self] in
                self?.onToggleHideAll()
            },
            onClose: { [weak self] in
                guard let self else { return }
                self.onClosePanel(self)
            },
            onCloseAll: { [weak self] in
                self?.onCloseAll()
            }
        )
        contentViewRef = view
        contentView = view
    }

    override var canBecomeKey: Bool { !isClickThrough }

    override func becomeKey() {
        super.becomeKey()
        contentViewRef.setFocused(true)
    }

    override func resignKey() {
        super.resignKey()
        contentViewRef.setFocused(false)
    }

    func setClickThrough(_ enabled: Bool) {
        guard isClickThrough != enabled else { return }
        isClickThrough = enabled
        ignoresMouseEvents = enabled
        contentViewRef.setClickThrough(enabled)
        contentViewRef.showBadge(enabled ? "已开启鼠标穿透（可在助手菜单中恢复）" : "已恢复鼠标交互")
        onClickThroughChanged()
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.01 else { return }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if mods.contains(.command) || mods.contains(.control) {
            let step: CGFloat = delta > 0 ? 0.05 : -0.05
            applyAlpha(alphaValue + step, showHUD: true)
            return
        }

        if isThumbnail {
            return
        }

        let factor: CGFloat = delta > 0 ? 1.06 : 0.94
        let nextScale = min(4.0, max(0.25, currentScale * factor))
        applyScale(nextScale)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onClosePanel(self)
            return
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if mods == .command && chars == "w" {
            onClosePanel(self)
            return
        }
        if mods == .command && chars == "c" {
            onCopy(cgImage)
            return
        }
        if mods == [.command, .shift] && chars == "s" {
            onQuickSave(cgImage)
            return
        }
        if mods == .command && chars == "s" {
            onSave(cgImage)
            return
        }
        if mods.isEmpty {
            switch chars {
            case "0": resetAll(); return
            case "1": rotate(steps: -1); return // CCW 90°
            case "2": rotate(steps: 1); return  // CW 90°
            case "3": toggleFlipHorizontal(); return
            case "4": toggleFlipVertical(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    private func applyAlpha(_ value: CGFloat, showHUD: Bool) {
        let clamped = min(1.0, max(0.10, (value * 100).rounded() / 100))
        alphaValue = clamped
        if showHUD {
            contentViewRef.showBadge("透明度 \(Int(round(clamped * 100)))%")
        }
    }

    private func rotate(steps: Int) {
        guard !isThumbnail else { return }
        rotationSteps = (rotationSteps + steps % 4 + 4) % 4
        contentViewRef.setTransform(rotationSteps: rotationSteps, flipH: flipHorizontal, flipV: flipVertical, isThumbnail: false)
        applyCurrentFrameKeepingCenter()
    }

    private func toggleFlipHorizontal() {
        flipHorizontal.toggle()
        contentViewRef.setTransform(rotationSteps: rotationSteps, flipH: flipHorizontal, flipV: flipVertical, isThumbnail: isThumbnail)
    }

    private func toggleFlipVertical() {
        flipVertical.toggle()
        contentViewRef.setTransform(rotationSteps: rotationSteps, flipH: flipHorizontal, flipV: flipVertical, isThumbnail: isThumbnail)
    }

    private func toggleThumbnail() {
        isThumbnail.toggle()
        let inset = Self.shadowInset
        if isThumbnail {
            savedNormalFrame = frame
            let thumbCardSize: CGFloat = 96
            let totalSize = thumbCardSize + inset * 2
            let newFrame = NSRect(
                x: round(frame.midX - totalSize / 2),
                y: round(frame.midY - totalSize / 2),
                width: totalSize,
                height: totalSize
            )
            contentViewRef.setTransform(rotationSteps: rotationSteps, flipH: flipHorizontal, flipV: flipVertical, isThumbnail: true)
            setFrame(newFrame, display: true, animate: true)
        } else {
            let minTotal = 48 + inset * 2
            let restore = savedNormalFrame.width >= minTotal ? savedNormalFrame : frame
            let newFrame = NSRect(
                x: round(frame.midX - restore.width / 2),
                y: round(frame.midY - restore.height / 2),
                width: restore.width,
                height: restore.height
            )
            contentViewRef.setTransform(rotationSteps: rotationSteps, flipH: flipHorizontal, flipV: flipVertical, isThumbnail: false)
            setFrame(newFrame, display: true, animate: true)
        }
    }

    private func resetAll() {
        isThumbnail = false
        currentScale = 1.0
        rotationSteps = 0
        flipHorizontal = false
        flipVertical = false
        alphaValue = 1.0
        contentViewRef.setTransform(rotationSteps: 0, flipH: false, flipV: false, isThumbnail: false)
        applyCurrentFrameKeepingCenter()
        contentViewRef.showBadge("已重置")
    }

    private func applyScale(_ scale: CGFloat) {
        currentScale = scale
        applyCurrentFrameKeepingCenter()
        contentViewRef.showBadge("\(Int(round(scale * 100)))%")
    }

    private func applyCurrentFrameKeepingCenter() {
        let inset = Self.shadowInset
        let swapped = (rotationSteps % 2 != 0)
        let baseW = swapped ? originalSize.height : originalSize.width
        let baseH = swapped ? originalSize.width : originalSize.height
        let cardW = max(48, round(baseW * currentScale))
        let cardH = max(48, round(baseH * currentScale))
        let newW = cardW + inset * 2
        let newH = cardH + inset * 2
        let oldFrame = frame
        let newFrame = NSRect(
            x: round(oldFrame.midX - newW / 2.0),
            y: round(oldFrame.midY - newH / 2.0),
            width: newW,
            height: newH
        )
        setFrame(newFrame, display: true)
    }
}

private final class PinnedImageContentView: NSView {
    private let shadowInset: CGFloat
    private let shadowContainer: NSView
    private let cardView: PinnedCardImageView

    init(
        frame: NSRect,
        shadowInset: CGFloat,
        image: CGImage,
        sourceText: String?,
        onDoubleClick: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onCopyText: (() -> Void)?,
        onOCR: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onQuickSave: @escaping () -> Void,
        onRotate: @escaping (Int) -> Void,
        onFlipH: @escaping () -> Void,
        onFlipV: @escaping () -> Void,
        onToggleThumbnail: @escaping () -> Void,
        onToggleClickThrough: @escaping () -> Void,
        onResetAll: @escaping () -> Void,
        onSetAlpha: @escaping (CGFloat) -> Void,
        onToggleHideAll: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onCloseAll: @escaping () -> Void
    ) {
        self.shadowInset = shadowInset
        let innerFrame = NSRect(origin: .zero, size: frame.size).insetBy(dx: shadowInset, dy: shadowInset)
        self.shadowContainer = NSView(frame: innerFrame)
        self.cardView = PinnedCardImageView(
            frame: NSRect(origin: .zero, size: innerFrame.size),
            image: image,
            sourceText: sourceText,
            onDoubleClick: onDoubleClick,
            onCopy: onCopy,
            onCopyText: onCopyText,
            onOCR: onOCR,
            onSave: onSave,
            onQuickSave: onQuickSave,
            onRotate: onRotate,
            onFlipH: onFlipH,
            onFlipV: onFlipV,
            onToggleThumbnail: onToggleThumbnail,
            onToggleClickThrough: onToggleClickThrough,
            onResetAll: onResetAll,
            onSetAlpha: onSetAlpha,
            onToggleHideAll: onToggleHideAll,
            onClose: onClose,
            onCloseAll: onCloseAll
        )
        super.init(frame: frame)

        wantsLayer = true
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor.clear.cgColor

        shadowContainer.wantsLayer = true
        shadowContainer.layer?.masksToBounds = false
        shadowContainer.layer?.shadowColor = NSColor.black.cgColor
        shadowContainer.layer?.shadowOffset = CGSize(width: 0, height: -4)
        shadowContainer.autoresizingMask = [.width, .height]

        cardView.autoresizingMask = [.width, .height]
        cardView.onVisualStateChanged = { [weak self] isHighlighted, cornerRadius in
            self?.applyShadow(isHighlighted: isHighlighted, cornerRadius: cornerRadius)
        }

        shadowContainer.addSubview(cardView)
        addSubview(shadowContainer)
        applyShadow(isHighlighted: false, cornerRadius: 6)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let innerFrame = bounds.insetBy(dx: shadowInset, dy: shadowInset)
        shadowContainer.frame = innerFrame
        cardView.frame = shadowContainer.bounds
        shadowContainer.layer?.shadowPath = CGPath(
            roundedRect: shadowContainer.bounds,
            cornerWidth: cardView.currentCornerRadius,
            cornerHeight: cardView.currentCornerRadius,
            transform: nil
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard shadowContainer.frame.contains(local) else {
            return nil
        }
        return super.hitTest(point)
    }

    func setTransform(rotationSteps: Int, flipH: Bool, flipV: Bool, isThumbnail: Bool) {
        cardView.setTransform(rotationSteps: rotationSteps, flipH: flipH, flipV: flipV, isThumbnail: isThumbnail)
        applyShadow(isHighlighted: cardView.isHighlighted, cornerRadius: cardView.currentCornerRadius)
    }

    func setFocused(_ focused: Bool) {
        cardView.setFocused(focused)
    }

    func setClickThrough(_ enabled: Bool) {
        cardView.setClickThrough(enabled)
    }

    func showBadge(_ text: String) {
        cardView.showBadge(text)
    }

    private func applyShadow(isHighlighted: Bool, cornerRadius: CGFloat) {
        guard let layer = shadowContainer.layer else { return }
        layer.shadowOpacity = isHighlighted ? 0.46 : 0.34
        layer.shadowRadius = isHighlighted ? 13 : 11
        layer.shadowPath = CGPath(
            roundedRect: shadowContainer.bounds,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
    }
}

private final class PinnedCardImageView: NSView {
    private let cgImage: CGImage
    private let sourceText: String?
    private var rotationSteps: Int = 0
    private var flipH = false
    private var flipV = false
    private var isThumbnail = false
    private var isHovered = false
    private var isFocused = false
    private var isClickThrough = false

    var currentCornerRadius: CGFloat { isThumbnail ? 12 : 6 }
    var isHighlighted: Bool { isHovered || isFocused }
    var onVisualStateChanged: ((Bool, CGFloat) -> Void)?

    private let onDoubleClick: () -> Void
    private let onCopy: () -> Void
    private let onCopyText: (() -> Void)?
    private let onOCR: () -> Void
    private let onSave: () -> Void
    private let onQuickSave: () -> Void
    private let onRotate: (Int) -> Void
    private let onFlipH: () -> Void
    private let onFlipV: () -> Void
    private let onToggleThumbnail: () -> Void
    private let onToggleClickThrough: () -> Void
    private let onResetAll: () -> Void
    private let onSetAlpha: (CGFloat) -> Void
    private let onToggleHideAll: () -> Void
    private let onClose: () -> Void
    private let onCloseAll: () -> Void

    private var hoverBar: NSVisualEffectView!
    private var badgeLabel: NSTextField!
    private var badgeHideWork: DispatchWorkItem?
    private var trackingArea: NSTrackingArea?

    init(
        frame: NSRect,
        image: CGImage,
        sourceText: String?,
        onDoubleClick: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onCopyText: (() -> Void)?,
        onOCR: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onQuickSave: @escaping () -> Void,
        onRotate: @escaping (Int) -> Void,
        onFlipH: @escaping () -> Void,
        onFlipV: @escaping () -> Void,
        onToggleThumbnail: @escaping () -> Void,
        onToggleClickThrough: @escaping () -> Void,
        onResetAll: @escaping () -> Void,
        onSetAlpha: @escaping (CGFloat) -> Void,
        onToggleHideAll: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onCloseAll: @escaping () -> Void
    ) {
        self.cgImage = image
        self.sourceText = sourceText
        self.onDoubleClick = onDoubleClick
        self.onCopy = onCopy
        self.onCopyText = onCopyText
        self.onOCR = onOCR
        self.onSave = onSave
        self.onQuickSave = onQuickSave
        self.onRotate = onRotate
        self.onFlipH = onFlipH
        self.onFlipV = onFlipV
        self.onToggleThumbnail = onToggleThumbnail
        self.onToggleClickThrough = onToggleClickThrough
        self.onResetAll = onResetAll
        self.onSetAlpha = onSetAlpha
        self.onToggleHideAll = onToggleHideAll
        self.onClose = onClose
        self.onCloseAll = onCloseAll
        super.init(frame: frame)

        wantsLayer = true
        layer?.cornerRadius = currentCornerRadius
        layer?.masksToBounds = true

        setupHoverBar()
        setupBadge()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setTransform(rotationSteps: Int, flipH: Bool, flipV: Bool, isThumbnail: Bool) {
        self.rotationSteps = rotationSteps
        self.flipH = flipH
        self.flipV = flipV
        self.isThumbnail = isThumbnail
        layer?.cornerRadius = currentCornerRadius
        hoverBar.isHidden = isThumbnail
        onVisualStateChanged?(isHighlighted, currentCornerRadius)
        needsDisplay = true
    }

    func setFocused(_ focused: Bool) {
        guard isFocused != focused else { return }
        isFocused = focused
        onVisualStateChanged?(isHighlighted, currentCornerRadius)
        needsDisplay = true
    }

    func setClickThrough(_ enabled: Bool) {
        guard isClickThrough != enabled else { return }
        isClickThrough = enabled
        needsDisplay = true
    }

    func showBadge(_ text: String) {
        badgeHideWork?.cancel()
        badgeLabel.stringValue = "  \(text)  "
        badgeLabel.sizeToFit()
        let w = badgeLabel.frame.width + 6
        let h = badgeLabel.frame.height + 6
        badgeLabel.frame = NSRect(
            x: round((bounds.width - w) * 0.5),
            y: round((bounds.height - h) * 0.5),
            width: w,
            height: h
        )
        badgeLabel.isHidden = false
        badgeLabel.alphaValue = 1

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                self.badgeLabel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                if self?.badgeLabel.alphaValue == 0 {
                    self?.badgeLabel.isHidden = true
                }
            })
        }
        badgeHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !hoverBar.isHidden && hoverBar.frame.contains(pt) {
            super.mouseDown(with: event)
            return
        }
        if event.clickCount == 2 {
            if event.modifierFlags.contains(.shift) {
                onToggleThumbnail()
            } else {
                onDoubleClick()
            }
            return
        }
        super.mouseDown(with: event)
    }

    private func setupHoverBar() {
        hoverBar = NSVisualEffectView()
        hoverBar.material = .hudWindow
        hoverBar.blendingMode = .withinWindow
        hoverBar.state = .active
        hoverBar.wantsLayer = true
        hoverBar.layer?.cornerRadius = 8
        hoverBar.translatesAutoresizingMaskIntoConstraints = false
        hoverBar.alphaValue = 0
        hoverBar.isHidden = true

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false

        stack.addArrangedSubview(makeMiniButton("doc.on.doc", tip: "复制图片 (⌘C)", action: #selector(handleCopy)))
        if onCopyText != nil {
            stack.addArrangedSubview(makeMiniButton("text.quote", tip: "复制原文本", action: #selector(handleCopyText)))
        }
        stack.addArrangedSubview(makeMiniButton("text.viewfinder", tip: "识别文字 (OCR)", action: #selector(handleOCR)))
        stack.addArrangedSubview(makeMiniButton("square.and.arrow.down", tip: "保存图片 (⌘S)", action: #selector(handleSave)))
        stack.addArrangedSubview(makeMiniButton("rectangle.compress.vertical", tip: "缩略图模式", action: #selector(handleToggleThumbnail)))
        stack.addArrangedSubview(makeMiniButton("xmark", tip: "关闭贴图 (Esc)", action: #selector(handleClose)))

        hoverBar.addSubview(stack)
        addSubview(hoverBar)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: hoverBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: hoverBar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: hoverBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: hoverBar.trailingAnchor),
            hoverBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            hoverBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ])
    }

    private func setupBadge() {
        badgeLabel = NSTextField(labelWithString: "")
        badgeLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        badgeLabel.textColor = .white
        badgeLabel.backgroundColor = NSColor(white: 0.08, alpha: 0.85)
        badgeLabel.drawsBackground = true
        badgeLabel.wantsLayer = true
        badgeLabel.layer?.cornerRadius = 6
        badgeLabel.layer?.masksToBounds = true
        badgeLabel.isHidden = true
        addSubview(badgeLabel)
    }

    private func makeMiniButton(_ symbol: String, tip: String, action: Selector) -> NSButton {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        let btn = NSButton(image: img ?? NSImage(), target: self, action: action)
        btn.bezelStyle = .recessed
        btn.isBordered = false
        btn.contentTintColor = .labelColor
        btn.toolTip = tip
        return btn
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        onVisualStateChanged?(isHighlighted, currentCornerRadius)
        needsDisplay = true
        guard !isThumbnail else { return }
        hoverBar.isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            hoverBar.animator().alphaValue = 1
        }
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onVisualStateChanged?(isHighlighted, currentCornerRadius)
        needsDisplay = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            hoverBar.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            if self?.hoverBar.alphaValue == 0 {
                self?.hoverBar.isHidden = true
            }
        })
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.interpolationQuality = .high

        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        if flipH || flipV {
            ctx.scaleBy(x: flipH ? -1 : 1, y: flipV ? -1 : 1)
        }
        if rotationSteps != 0 {
            // Negative angle produces clockwise rotation in AppKit Y-up coords.
            ctx.rotate(by: CGFloat(-rotationSteps) * .pi / 2.0)
        }

        let drawBounds: CGRect
        if isThumbnail {
            let imgW = CGFloat(cgImage.width)
            let imgH = CGFloat(cgImage.height)
            let swapped = (rotationSteps % 2 != 0)
            let srcAspect = swapped ? (imgH / max(1, imgW)) : (imgW / max(1, imgH))
            let dstSide = bounds.width
            if srcAspect >= 1 {
                let h = dstSide
                let w = dstSide * srcAspect
                drawBounds = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
            } else {
                let w = dstSide
                let h = dstSide / max(0.01, srcAspect)
                drawBounds = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
            }
        } else {
            let swapped = (rotationSteps % 2 != 0)
            let w = swapped ? bounds.height : bounds.width
            let h = swapped ? bounds.width : bounds.height
            drawBounds = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        }

        ctx.draw(cgImage, in: drawBounds)
        ctx.restoreGState()

        // Dual-contrast rounded border so floating pins read clearly on both white & dark pages.
        let r = currentCornerRadius
        if isClickThrough {
            let outer = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: r, yRadius: r)
            NSColor.systemOrange.withAlphaComponent(0.75).setStroke()
            outer.lineWidth = 1.5
            outer.stroke()
        } else if isHighlighted {
            let outer = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.0, dy: 1.0), xRadius: r, yRadius: r)
            NSColor.systemBlue.withAlphaComponent(0.90).setStroke()
            outer.lineWidth = 2.0
            outer.stroke()

            let inner = NSBezierPath(roundedRect: bounds.insetBy(dx: 2.25, dy: 2.25), xRadius: max(0, r - 1.5), yRadius: max(0, r - 1.5))
            NSColor.white.withAlphaComponent(0.35).setStroke()
            inner.lineWidth = 0.5
            inner.stroke()
        } else {
            let outer = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: r, yRadius: r)
            NSColor.black.withAlphaComponent(0.26).setStroke()
            outer.lineWidth = 1.0
            outer.stroke()

            let inner = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.375, dy: 1.375), xRadius: max(0, r - 1.0), yRadius: max(0, r - 1.0))
            NSColor.white.withAlphaComponent(0.36).setStroke()
            inner.lineWidth = 0.75
            inner.stroke()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(makeMenuItem("复制图片 (⌘C)", action: #selector(handleCopy)))
        if onCopyText != nil {
            menu.addItem(makeMenuItem("复制原文本", action: #selector(handleCopyText)))
        }
        menu.addItem(makeMenuItem("识别文字 OCR", action: #selector(handleOCR)))
        menu.addItem(makeMenuItem("保存图片… (⌘S)", action: #selector(handleSave)))
        menu.addItem(makeMenuItem("快速保存 (⌘⇧S)", action: #selector(handleQuickSave)))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("向左旋转 90° (1)", action: #selector(handleRotateCCW)))
        menu.addItem(makeMenuItem("向右旋转 90° (2)", action: #selector(handleRotateCW)))
        menu.addItem(makeMenuItem("水平翻转 (3)", action: #selector(handleFlipH)))
        menu.addItem(makeMenuItem("垂直翻转 (4)", action: #selector(handleFlipV)))
        menu.addItem(makeMenuItem(isThumbnail ? "还原正常大小" : "缩略图模式", action: #selector(handleToggleThumbnail)))
        menu.addItem(makeMenuItem("重置全部 (0)", action: #selector(handleResetAll)))
        menu.addItem(.separator())
        let alphaMenu = NSMenu()
        for pct in [100, 80, 60, 40, 20] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(handleSelectAlpha(_:)), keyEquivalent: "")
            item.target = self
            item.tag = pct
            alphaMenu.addItem(item)
        }
        let alphaRoot = NSMenuItem(title: "透明度（或 ⌘+滚轮）", action: nil, keyEquivalent: "")
        alphaRoot.submenu = alphaMenu
        menu.addItem(alphaRoot)
        menu.addItem(makeMenuItem("开启鼠标穿透（可在助手菜单中恢复）", action: #selector(handleToggleClickThrough)))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("隐藏 / 显示全部贴图", action: #selector(handleToggleHideAll)))
        menu.addItem(makeMenuItem("关闭贴图 (Esc)", action: #selector(handleClose)))
        menu.addItem(makeMenuItem("关闭全部贴图", action: #selector(handleCloseAll)))
        return menu
    }

    private func makeMenuItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func handleCopy() { onCopy() }
    @objc private func handleCopyText() { onCopyText?() }
    @objc private func handleOCR() { onOCR() }
    @objc private func handleSave() { onSave() }
    @objc private func handleQuickSave() { onQuickSave() }
    @objc private func handleRotateCCW() { onRotate(-1) }
    @objc private func handleRotateCW() { onRotate(1) }
    @objc private func handleFlipH() { onFlipH() }
    @objc private func handleFlipV() { onFlipV() }
    @objc private func handleToggleThumbnail() { onToggleThumbnail() }
    @objc private func handleToggleClickThrough() { onToggleClickThrough() }
    @objc private func handleResetAll() { onResetAll() }
    @objc private func handleSelectAlpha(_ sender: NSMenuItem) { onSetAlpha(CGFloat(sender.tag) / 100.0) }
    @objc private func handleToggleHideAll() { onToggleHideAll() }
    @objc private func handleClose() { onClose() }
    @objc private func handleCloseAll() { onCloseAll() }
}
