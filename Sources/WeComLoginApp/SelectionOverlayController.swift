import AppKit
import CoreGraphics
import Foundation
import WeComLoginCore

enum OverlayAction {
    case weComLogin(url: String)
    case trustHostAndLogin(url: String, host: String)
    case pin(image: CGImage, screenRect: CGRect)
    case copyImage(image: CGImage)
    case ocr(image: CGImage)
    case save(image: CGImage)
    case cancel
}

@MainActor
final class SelectionOverlayController {
    private var panels: [OverlayPanel] = []
    private var views: [SelectionOverlayView] = []
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var didFinish = false
    private let allowedHosts: Set<String>
    private let autoLoginOnQR: Bool
    private let onComplete: (OverlayAction) -> Void

    init(
        displays: [CapturedDisplay],
        allowedHosts: Set<String>,
        autoLoginOnQR: Bool,
        onComplete: @escaping (OverlayAction) -> Void
    ) {
        self.allowedHosts = allowedHosts
        self.autoLoginOnQR = autoLoginOnQR
        self.onComplete = onComplete

        for display in displays {
            let panel = OverlayPanel(screenFrame: display.screen.frame)
            let view = SelectionOverlayView(
                frame: NSRect(origin: .zero, size: display.screen.frame.size),
                display: display,
                allowedHosts: allowedHosts,
                autoLoginOnQR: autoLoginOnQR,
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
        let keyPanel = panels.first { $0.frame.contains(point) } ?? panels.first
        for panel in panels where panel !== keyPanel {
            panel.orderFrontRegardless()
        }
        keyPanel?.makeKeyAndOrderFront(nil)
        NSCursor.crosshair.push()
        // AppKit may reset the cursor to the arrow as this panel takes focus.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak keyPanel] in
            guard let keyPanel, keyPanel.isKeyWindow else { return }
            (keyPanel.contentView as? SelectionOverlayView)?.updatePointerCursor()
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyEvent(event) ? nil : event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            DispatchQueue.main.async {
                _ = self?.handleKeyEvent(event)
            }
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

        for view in views {
            view.invalidatePendingClassification()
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
        didSet {
            for point in [oldValue, pointer].compactMap({ $0 }) {
                setNeedsDisplay(NSRect(x: point.x - 200, y: point.y - 60, width: 400, height: 120))
            }
        }
    }
    var selectionRect: NSRect = .zero {
        didSet { needsDisplay = true }
    }
    var backingScaleFactor: CGFloat = 2.0

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func drawHint(at p: NSPoint) {
        let text = "拖动框选  ·  Esc 取消" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white
        ]
        let size = text.size(withAttributes: attrs)
        let w = ceil(size.width) + 24, h = ceil(size.height) + 14
        let x = p.x + 22 + w <= bounds.maxX - 4 ? p.x + 22 : p.x - 22 - w
        let y = p.y - 18 - h >= 4 ? p.y - 18 - h : p.y + 18
        let badge = NSRect(x: max(4, x.rounded()), y: y.rounded(), width: w, height: h)
        NSColor(white: 0.08, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 8, yRadius: 8).fill()
        text.draw(at: NSPoint(x: badge.minX + 12, y: badge.minY + 7), withAttributes: attrs)
    }

    override func draw(_ dirtyRect: NSRect) {
        if let pointer { drawHint(at: pointer) }
        guard selectionRect.width > 0 && selectionRect.height > 0 else { return }

        let border = NSBezierPath(rect: selectionRect.insetBy(dx: 0.5, dy: 0.5))
        NSColor.white.withAlphaComponent(0.9).setStroke()
        border.lineWidth = 3
        border.stroke()
        NSColor.systemBlue.setStroke()
        border.lineWidth = 1.5
        border.stroke()

        let pixelW = Int(round(selectionRect.width * backingScaleFactor))
        let pixelH = Int(round(selectionRect.height * backingScaleFactor))
        let sizeText = "\(pixelW) × \(pixelH)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let textSize = sizeText.size(withAttributes: attrs)
        let padX: CGFloat = 6
        let padY: CGFloat = 3
        let badgeW = textSize.width + padX * 2
        let badgeH = textSize.height + padY * 2
        var badgeY = selectionRect.maxY + 6
        if badgeY + badgeH > bounds.maxY - 4 {
            badgeY = max(4, selectionRect.maxY - badgeH - 6)
        }
        let badgeX = min(max(4, selectionRect.minX), bounds.maxX - badgeW - 4)
        let badgeRect = NSRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)

        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: badgeRect, xRadius: 4, yRadius: 4).fill()
        sizeText.draw(at: NSPoint(x: badgeRect.minX + padX, y: badgeRect.minY + padY), withAttributes: attrs)
    }
}

private final class SelectionOverlayView: NSView {
    private let display: CapturedDisplay
    private let chromeView: SelectionChromeView
    private let allowedHosts: Set<String>
    private let autoLoginOnQR: Bool
    private let onSelectionStarted: (SelectionOverlayView) -> Void
    private let onAction: (OverlayAction) -> Void

    private var selectionRect: NSRect = .zero {
        didSet { chromeView.selectionRect = selectionRect }
    }
    private var dragStartPoint: NSPoint?
    private var movingStartPoint: NSPoint?
    private var movingInitialRect: NSRect = .zero

    private var currentCroppedImage: CGImage?
    private var currentRoute: SelectionActionRoute = .normalImage
    private var classificationToken = UUID()

    private var toolbarContainer: NSVisualEffectView?
    private var hintBadge: NSTextField?
    private var trustBanner: NSVisualEffectView?

    init(
        frame: NSRect,
        display: CapturedDisplay,
        allowedHosts: Set<String>,
        autoLoginOnQR: Bool,
        onSelectionStarted: @escaping (SelectionOverlayView) -> Void,
        onAction: @escaping (OverlayAction) -> Void
    ) {
        self.display = display
        self.chromeView = SelectionChromeView(frame: NSRect(origin: .zero, size: frame.size))
        self.chromeView.backingScaleFactor = display.screen.backingScaleFactor
        self.chromeView.autoresizingMask = [.width, .height]
        self.allowedHosts = allowedHosts
        self.autoLoginOnQR = autoLoginOnQR
        self.onSelectionStarted = onSelectionStarted
        self.onAction = onAction
        super.init(frame: frame)

        wantsLayer = true
        layer?.contents = display.image
        layer?.contentsGravity = .resize
        addSubview(chromeView)
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
            owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func showPointer(at point: NSPoint) {
        guard dragStartPoint == nil, movingStartPoint == nil, selectionRect.isEmpty else { return }
        chromeView.pointer = bounds.contains(point) ? point : nil
    }

    func updatePointerCursor() {
        if toolbarContainer == nil { NSCursor.crosshair.set() }
    }

    override func mouseEntered(with event: NSEvent) {
        updatePointerCursor()
        showPointer(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        if NSCursor.current != .crosshair { updatePointerCursor() }
        showPointer(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        chromeView.pointer = nil
    }

    func clearSelection() {
        classificationToken = UUID()
        chromeView.pointer = nil
        selectionRect = .zero
        currentCroppedImage = nil
        currentRoute = .normalImage
        hideToolbar()
    }

    func invalidatePendingClassification() {
        classificationToken = UUID()
    }

    override func mouseDown(with event: NSEvent) {
        chromeView.pointer = nil
        onSelectionStarted(self)
        hideToolbar()
        NSCursor.crosshair.set()

        let pt = convert(event.locationInWindow, from: nil)
        if selectionRect.width >= 16, selectionRect.height >= 16, selectionRect.contains(pt) {
            movingStartPoint = pt
            movingInitialRect = selectionRect
            dragStartPoint = nil
        } else {
            dragStartPoint = pt
            movingStartPoint = nil
            selectionRect = NSRect(origin: pt, size: .zero)
            currentCroppedImage = nil
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))
        if let start = dragStartPoint {
            let minX = min(start.x, pt.x)
            let minY = min(start.y, pt.y)
            let w = abs(pt.x - start.x)
            let h = abs(pt.y - start.y)
            selectionRect = NSRect(x: minX, y: minY, width: w, height: h)
        } else if let moveStart = movingStartPoint {
            let dx = pt.x - moveStart.x
            let dy = pt.y - moveStart.y
            let newX = min(max(0, movingInitialRect.origin.x + dx), bounds.width - movingInitialRect.width)
            let newY = min(max(0, movingInitialRect.origin.y + dy), bounds.height - movingInitialRect.height)
            selectionRect = NSRect(origin: NSPoint(x: newX, y: newY), size: movingInitialRect.size)
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragStartPoint = nil
        movingStartPoint = nil

        guard selectionRect.width >= 16, selectionRect.height >= 16 else {
            clearSelection()
            showPointer(at: convert(event.locationInWindow, from: nil))
            return
        }

        guard let cropped = SelectionRouter.cropImage(
            display.image,
            selectionInView: selectionRect,
            viewSize: bounds.size
        ) else {
            clearSelection()
            return
        }

        currentCroppedImage = cropped
        let token = UUID()
        classificationToken = token
        let allowed = allowedHosts

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let route = SelectionRouter.classify(cgImage: cropped, allowedHosts: allowed)
            DispatchQueue.main.async {
                guard let self, self.classificationToken == token else { return }
                self.currentRoute = route

                if case .weComLogin(let url, _) = route, self.autoLoginOnQR {
                    self.onAction(.weComLogin(url: url))
                    return
                }
                self.showToolbar(for: route)
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onAction(.cancel)
    }

    override func keyDown(with event: NSEvent) {
        if !handleShortcutKey(event: event) {
            super.keyDown(with: event)
        }
    }

    func handleShortcutKey(event: NSEvent) -> Bool {
        if event.keyCode == 53 { // Esc
            onAction(.cancel)
            return true
        }

        guard let cropped = currentCroppedImage else {
            return false
        }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if event.keyCode == 36 || (mods == .command && chars == "c") { // Return or Cmd+C
            onAction(.copyImage(image: cropped))
            return true
        }
        if mods.isEmpty && chars == "p" {
            onAction(.pin(image: cropped, screenRect: selectionInScreenCoords()))
            return true
        }
        if mods.isEmpty && chars == "o" {
            onAction(.ocr(image: cropped))
            return true
        }
        if mods == .command && chars == "s" {
            onAction(.save(image: cropped))
            return true
        }
        return false
    }

    private func clampToBounds(_ pt: NSPoint) -> NSPoint {
        NSPoint(
            x: min(max(bounds.minX, pt.x), bounds.maxX),
            y: min(max(bounds.minY, pt.y), bounds.maxY)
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

    private func hideToolbar() {
        toolbarContainer?.removeFromSuperview()
        toolbarContainer = nil
        hintBadge?.removeFromSuperview()
        hintBadge = nil
        trustBanner?.removeFromSuperview()
        trustBanner = nil
    }

    private func showToolbar(for route: SelectionActionRoute) {
        hideToolbar()

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.borderWidth = 0.5
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false

        if case .weComLogin = route {
            stack.addArrangedSubview(makeToolbarButton("⚡ 企微登录", action: #selector(onTapWeComLogin)))
        }
        stack.addArrangedSubview(makeToolbarButton("📌 钉在桌面", action: #selector(onTapPin)))
        stack.addArrangedSubview(makeToolbarButton("📋 复制", action: #selector(onTapCopy)))
        stack.addArrangedSubview(makeToolbarButton("🔤 识字", action: #selector(onTapOCR)))
        stack.addArrangedSubview(makeToolbarButton("💾 保存", action: #selector(onTapSave)))
        stack.addArrangedSubview(makeToolbarButton("✕", action: #selector(onTapCancel)))

        effect.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: effect.topAnchor),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor)
        ])

        effect.layoutSubtreeIfNeeded()
        let barSize = effect.fittingSize
        let barX = min(max(8, selectionRect.maxX - barSize.width), bounds.maxX - barSize.width - 8)
        var barY = selectionRect.minY - barSize.height - 10
        if barY < 8 {
            barY = min(bounds.maxY - barSize.height - 8, selectionRect.maxY + 10)
        }
        effect.frame = NSRect(origin: NSPoint(x: barX, y: barY), size: barSize)
        addSubview(effect)
        toolbarContainer = effect
        NSCursor.arrow.set()

        switch route {
        case .unlistedQR(_, let host, _):
            showTrustHostBanner(host: host, barX: barX, barY: barY, barHeight: barSize.height)
        case .multipleQRCodes(let count):
            let label = NSTextField(labelWithString: "  检测到 \(count) 个二维码，仅支持单码登录  ")
            label.font = .systemFont(ofSize: 11, weight: .medium)
            label.textColor = .white
            label.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.9)
            label.drawsBackground = true
            label.wantsLayer = true
            label.layer?.cornerRadius = 6
            label.layer?.masksToBounds = true
            label.sizeToFit()
            let hSize = NSSize(width: label.frame.width + 6, height: label.frame.height + 6)
            var hY = barY - hSize.height - 6
            if hY < 8 {
                hY = barY + barSize.height + 6
            }
            let hX = min(max(8, barX), bounds.maxX - hSize.width - 8)
            label.frame = NSRect(origin: NSPoint(x: hX, y: hY), size: hSize)
            addSubview(label)
            hintBadge = label
        default:
            break
        }
    }

    private func showTrustHostBanner(host: String, barX: CGFloat, barY: CGFloat, barHeight: CGFloat) {
        let banner = NSVisualEffectView()
        banner.material = .hudWindow
        banner.blendingMode = .withinWindow
        banner.state = .active
        banner.wantsLayer = true
        banner.layer?.cornerRadius = 10
        banner.layer?.borderWidth = 0.5
        banner.layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.45).cgColor

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        dot.layer?.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8)
        ])

        let label = NSTextField(labelWithString: "新登录域名：\(host)（不自动加入确认页）")
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor

        let trustBtn = NSButton(title: "加入扫码白名单并登录", target: self, action: #selector(onTapTrustHostAndLogin))
        trustBtn.bezelStyle = .rounded
        trustBtn.bezelColor = .controlAccentColor
        trustBtn.font = .systemFont(ofSize: 12, weight: .semibold)

        stack.addArrangedSubview(dot)
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(trustBtn)

        banner.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: banner.topAnchor),
            stack.bottomAnchor.constraint(equalTo: banner.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: banner.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: banner.trailingAnchor)
        ])

        banner.layoutSubtreeIfNeeded()
        let bSize = banner.fittingSize
        var bY = barY - bSize.height - 6
        if bY < 8 {
            bY = barY + barHeight + 6
        }
        let bX = min(max(8, barX), bounds.maxX - bSize.width - 8)
        banner.frame = NSRect(origin: NSPoint(x: bX, y: bY), size: bSize)
        addSubview(banner)
        trustBanner = banner
    }

    private func makeToolbarButton(_ title: String, action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.bezelStyle = .rounded
        btn.font = .systemFont(ofSize: 12, weight: .medium)
        return btn
    }

    @objc private func onTapWeComLogin() {
        if case .weComLogin(let url, _) = currentRoute {
            onAction(.weComLogin(url: url))
        }
    }

    @objc private func onTapTrustHostAndLogin() {
        if case .unlistedQR(let url, let host, _) = currentRoute,
           let candidateHost = URLValidator.candidateLoginHost(for: url),
           candidateHost == host.lowercased(),
           !URLValidator.hostMatches(candidateHost, allowedPatterns: allowedHosts) {
            onAction(.trustHostAndLogin(url: url, host: candidateHost))
        }
    }

    @objc private func onTapPin() {
        guard let cropped = currentCroppedImage else { return }
        onAction(.pin(image: cropped, screenRect: selectionInScreenCoords()))
    }

    @objc private func onTapCopy() {
        guard let cropped = currentCroppedImage else { return }
        onAction(.copyImage(image: cropped))
    }

    @objc private func onTapOCR() {
        guard let cropped = currentCroppedImage else { return }
        onAction(.ocr(image: cropped))
    }

    @objc private func onTapSave() {
        guard let cropped = currentCroppedImage else { return }
        onAction(.save(image: cropped))
    }

    @objc private func onTapCancel() {
        onAction(.cancel)
    }
}
