import AppKit
import CoreGraphics
import Foundation

@MainActor
final class PinWindowManager {
    static let shared = PinWindowManager()

    private var panels: [PinnedImagePanel] = []
    var onCountChanged: (() -> Void)?

    var count: Int { panels.count }

    func pin(
        image: CGImage,
        screenRect: CGRect,
        onCopy: @escaping (CGImage) -> Void,
        onOCR: @escaping (CGImage) -> Void,
        onSave: @escaping (CGImage) -> Void
    ) {
        let panel = PinnedImagePanel(
            image: image,
            screenRect: screenRect,
            onCopy: onCopy,
            onOCR: onOCR,
            onSave: onSave,
            onClosePanel: { [weak self] closedPanel in
                self?.removePanel(closedPanel)
            },
            onCloseAll: { [weak self] in
                self?.closeAll()
            }
        )
        panels.append(panel)
        panel.orderFrontRegardless()
        onCountChanged?()
    }

    func closeAll() {
        let current = panels
        panels.removeAll()
        for panel in current {
            panel.orderOut(nil)
            panel.close()
        }
        onCountChanged?()
    }

    private func removePanel(_ panel: PinnedImagePanel) {
        panels.removeAll { $0 === panel }
        panel.orderOut(nil)
        panel.close()
        onCountChanged?()
    }
}

final class PinnedImagePanel: NSPanel {
    private let cgImage: CGImage
    private let originalSize: NSSize
    private var currentScale: CGFloat = 1.0
    private let onCopy: (CGImage) -> Void
    private let onOCR: (CGImage) -> Void
    private let onSave: (CGImage) -> Void
    private let onClosePanel: (PinnedImagePanel) -> Void
    private let onCloseAll: () -> Void

    init(
        image: CGImage,
        screenRect: CGRect,
        onCopy: @escaping (CGImage) -> Void,
        onOCR: @escaping (CGImage) -> Void,
        onSave: @escaping (CGImage) -> Void,
        onClosePanel: @escaping (PinnedImagePanel) -> Void,
        onCloseAll: @escaping () -> Void
    ) {
        self.cgImage = image
        self.originalSize = NSSize(width: max(40, screenRect.width), height: max(40, screenRect.height))
        self.onCopy = onCopy
        self.onOCR = onOCR
        self.onSave = onSave
        self.onClosePanel = onClosePanel
        self.onCloseAll = onCloseAll

        let initialRect = NSRect(
            x: screenRect.origin.x,
            y: screenRect.origin.y,
            width: max(40, screenRect.width),
            height: max(40, screenRect.height)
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
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false

        let view = PinnedImageContentView(
            frame: NSRect(origin: .zero, size: initialRect.size),
            image: image,
            onCopy: { [weak self] in
                guard let self else { return }
                self.onCopy(self.cgImage)
            },
            onOCR: { [weak self] in
                guard let self else { return }
                self.onOCR(self.cgImage)
            },
            onSave: { [weak self] in
                guard let self else { return }
                self.onSave(self.cgImage)
            },
            onClose: { [weak self] in
                guard let self else { return }
                self.onClosePanel(self)
            },
            onResetSize: { [weak self] in
                self?.resetZoom()
            },
            onSetAlpha: { [weak self] alpha in
                self?.alphaValue = alpha
            },
            onCloseAll: { [weak self] in
                self?.onCloseAll()
            }
        )
        contentView = view
    }

    override var canBecomeKey: Bool { true }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.01 else { return }
        let factor = delta > 0 ? 1.06 : 0.94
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
        if mods == .command && chars == "s" {
            onSave(cgImage)
            return
        }
        if mods.isEmpty && chars == "0" {
            resetZoom()
            return
        }
        super.keyDown(with: event)
    }

    private func resetZoom() {
        applyScale(1.0)
    }

    private func applyScale(_ scale: CGFloat) {
        currentScale = scale
        let oldFrame = frame
        let newW = max(40, round(originalSize.width * scale))
        let newH = max(40, round(originalSize.height * scale))
        let centerX = oldFrame.midX
        let centerY = oldFrame.midY
        let newFrame = NSRect(
            x: round(centerX - newW / 2.0),
            y: round(centerY - newH / 2.0),
            width: newW,
            height: newH
        )
        setFrame(newFrame, display: true)
    }
}

private final class PinnedImageContentView: NSView {
    private let cgImage: CGImage
    private let nsImage: NSImage
    private let onCopy: () -> Void
    private let onOCR: () -> Void
    private let onSave: () -> Void
    private let onClose: () -> Void
    private let onResetSize: () -> Void
    private let onSetAlpha: (CGFloat) -> Void
    private let onCloseAll: () -> Void

    private var hoverBar: NSVisualEffectView!
    private var trackingArea: NSTrackingArea?

    init(
        frame: NSRect,
        image: CGImage,
        onCopy: @escaping () -> Void,
        onOCR: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onResetSize: @escaping () -> Void,
        onSetAlpha: @escaping (CGFloat) -> Void,
        onCloseAll: @escaping () -> Void
    ) {
        self.cgImage = image
        self.nsImage = NSImage(cgImage: image, size: frame.size)
        self.onCopy = onCopy
        self.onOCR = onOCR
        self.onSave = onSave
        self.onClose = onClose
        self.onResetSize = onResetSize
        self.onSetAlpha = onSetAlpha
        self.onCloseAll = onCloseAll
        super.init(frame: frame)

        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor

        setupHoverBar()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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

        stack.addArrangedSubview(makeMiniButton("📋", tip: "复制图片 (⌘C)", action: #selector(handleCopy)))
        stack.addArrangedSubview(makeMiniButton("🔤", tip: "识别文字 (OCR)", action: #selector(handleOCR)))
        stack.addArrangedSubview(makeMiniButton("💾", tip: "保存图片 (⌘S)", action: #selector(handleSave)))
        stack.addArrangedSubview(makeMiniButton("✕", tip: "关闭贴图 (Esc)", action: #selector(handleClose)))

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

    private func makeMiniButton(_ title: String, tip: String, action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.bezelStyle = .recessed
        btn.isBordered = false
        btn.font = .systemFont(ofSize: 12)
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
        hoverBar.isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            hoverBar.animator().alphaValue = 1
        }
    }

    override func mouseExited(with event: NSEvent) {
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
        super.draw(dirtyRect)
        nsImage.draw(in: bounds, from: .zero, operation: .copy, fraction: 1.0)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(makeMenuItem("复制图片 (⌘C)", action: #selector(handleCopy)))
        menu.addItem(makeMenuItem("识别文字 OCR", action: #selector(handleOCR)))
        menu.addItem(makeMenuItem("保存图片… (⌘S)", action: #selector(handleSave)))
        menu.addItem(makeMenuItem("重置大小 (0)", action: #selector(handleResetSize)))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("透明度 100%", action: #selector(handleAlpha100)))
        menu.addItem(makeMenuItem("透明度 75%", action: #selector(handleAlpha75)))
        menu.addItem(makeMenuItem("透明度 50%", action: #selector(handleAlpha50)))
        menu.addItem(.separator())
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
    @objc private func handleOCR() { onOCR() }
    @objc private func handleSave() { onSave() }
    @objc private func handleClose() { onClose() }
    @objc private func handleResetSize() { onResetSize() }
    @objc private func handleAlpha100() { onSetAlpha(1.0) }
    @objc private func handleAlpha75() { onSetAlpha(0.75) }
    @objc private func handleAlpha50() { onSetAlpha(0.50) }
    @objc private func handleCloseAll() { onCloseAll() }
}
