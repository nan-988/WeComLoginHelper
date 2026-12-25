import AppKit
import Foundation
import WeComLoginCore

@MainActor
final class OverlayToolbarView: NSView {
    struct State {
        var route: SelectionActionRoute
        var activeTool: AnnotationTool?
        var selectedColor: AnnotationColor
        var strokePreset: AnnotationStrokePreset
        var mosaicUsesBlur: Bool
        var canUndo: Bool
        var canRedo: Bool
        var hasSelectedAnnotation: Bool
    }

    var onWeComLogin: (() -> Void)?
    var onTrustHostAndLogin: ((String, String) -> Void)?
    var onSelectTool: ((AnnotationTool?) -> Void)?
    var onSelectColor: ((AnnotationColor) -> Void)?
    var onSelectPreset: ((AnnotationStrokePreset) -> Void)?
    var onToggleMosaicMode: ((Bool) -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onPin: (() -> Void)?
    var onCopy: (() -> Void)?
    var onOCR: (() -> Void)?
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?

    private var state: State
    private let mainBar = NSVisualEffectView()
    private let styleBar = NSVisualEffectView()
    private var trustBanner: NSVisualEffectView?
    private var hintBadge: NSTextField?

    init(state: State) {
        self.state = state
        super.init(frame: .zero)
        wantsLayer = true
        setupBars()
        rebuild()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(state: State) {
        self.state = state
        rebuild()
    }

    func layoutRelative(to selectionRect: NSRect, in bounds: NSRect) {
        mainBar.layoutSubtreeIfNeeded()
        let mainSize = mainBar.fittingSize
        let showStyle = (state.activeTool != nil)
        var styleSize = NSSize.zero
        if showStyle {
            styleBar.layoutSubtreeIfNeeded()
            styleSize = styleBar.fittingSize
        }

        let gap: CGFloat = 6
        let extraHeight: CGFloat = showStyle ? (styleSize.height + gap) : 0

        // Preferred placement: below selectionRect
        var mainY = selectionRect.minY - mainSize.height - 10
        var placeAbove = false
        if mainY - extraHeight < 8 {
            // Try above selectionRect
            let aboveY = selectionRect.maxY + 10
            if aboveY + mainSize.height + extraHeight <= bounds.maxY - 8 {
                mainY = aboveY
                placeAbove = true
            } else {
                // Clamp inside bottom of selection area if selection covers entire screen
                mainY = max(8 + extraHeight, min(bounds.maxY - mainSize.height - 8, selectionRect.minY + 12 + extraHeight))
            }
        }

        let maxWidth = max(mainSize.width, styleSize.width)
        let preferredRight = selectionRect.maxX
        let barX = min(max(8, preferredRight - mainSize.width), bounds.maxX - mainSize.width - 8)
        mainBar.frame = NSRect(origin: NSPoint(x: barX, y: mainY), size: mainSize)

        if showStyle {
            styleBar.isHidden = false
            let styleX = min(max(8, mainBar.frame.maxX - styleSize.width), bounds.maxX - styleSize.width - 8)
            let styleY = placeAbove ? (mainBar.frame.maxY + gap) : (mainBar.frame.minY - styleSize.height - gap)
            styleBar.frame = NSRect(origin: NSPoint(x: styleX, y: styleY), size: styleSize)
        } else {
            styleBar.isHidden = true
            styleBar.frame = .zero
        }

        let anchorBottom = showStyle && !placeAbove ? styleBar.frame.minY : mainBar.frame.minY
        let anchorTop = showStyle && placeAbove ? styleBar.frame.maxY : mainBar.frame.maxY

        if let banner = trustBanner {
            banner.layoutSubtreeIfNeeded()
            let bSize = banner.fittingSize
            var bY = anchorBottom - bSize.height - 6
            if bY < 8 {
                bY = min(bounds.maxY - bSize.height - 8, anchorTop + 6)
            }
            let bX = min(max(8, mainBar.frame.maxX - bSize.width), bounds.maxX - bSize.width - 8)
            banner.frame = NSRect(origin: NSPoint(x: bX, y: bY), size: bSize)
        }

        if let badge = hintBadge {
            badge.sizeToFit()
            let hSize = NSSize(width: badge.frame.width + 10, height: badge.frame.height + 6)
            var hY = anchorBottom - hSize.height - 6
            if hY < 8 {
                hY = min(bounds.maxY - hSize.height - 8, anchorTop + 6)
            }
            let hX = min(max(8, mainBar.frame.maxX - hSize.width), bounds.maxX - hSize.width - 8)
            badge.frame = NSRect(origin: NSPoint(x: hX, y: hY), size: hSize)
        }

        _ = maxWidth
        frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if !mainBar.isHidden && mainBar.frame.contains(local) {
            return mainBar.hitTest(local)
        }
        if !styleBar.isHidden && styleBar.frame.contains(local) {
            return styleBar.hitTest(local)
        }
        if let banner = trustBanner, banner.frame.contains(local) {
            return banner.hitTest(local)
        }
        return nil
    }

    private func setupBars() {
        for bar in [mainBar, styleBar] {
            bar.material = .hudWindow
            bar.blendingMode = .withinWindow
            bar.state = .active
            bar.wantsLayer = true
            bar.layer?.cornerRadius = 10
            bar.layer?.borderWidth = 0.5
            bar.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
            addSubview(bar)
        }
    }

    private func rebuild() {
        mainBar.subviews.forEach { $0.removeFromSuperview() }
        styleBar.subviews.forEach { $0.removeFromSuperview() }
        trustBanner?.removeFromSuperview()
        trustBanner = nil
        hintBadge?.removeFromSuperview()
        hintBadge = nil

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false

        if case .weComLogin = state.route {
            let btn = makeTextActionButton("⚡ 企微登录", highlighted: true, tip: "使用企业微信后台无感登录", action: #selector(handleWeComLogin))
            stack.addArrangedSubview(btn)
            stack.addArrangedSubview(makeDivider())
        }

        let toolDefs: [(AnnotationTool, String, String)] = [
            (.rectangle, "rectangle", "矩形标注"),
            (.ellipse, "circle", "椭圆标注"),
            (.arrow, "arrow.up.right", "箭头标注"),
            (.pen, "pencil", "画笔"),
            (.highlighter, "highlighter", "荧光笔"),
            (.mosaic, "checkerboard.rectangle", "马赛克 / 模糊"),
            (.text, "textformat", "文字标注"),
            (.stepNumber, "1.circle", "序号步骤 ①②③")
        ]

        for (tool, symbol, tip) in toolDefs {
            let isMosaicActive = (tool == .mosaic && (state.activeTool == .mosaic || state.activeTool == .blur))
            let isActive = (state.activeTool == tool) || isMosaicActive
            let btn = makeIconButton(
                symbol: symbol,
                tip: tip,
                isActive: isActive,
                tag: toolIndex(tool),
                action: #selector(handleSelectTool(_:))
            )
            stack.addArrangedSubview(btn)
        }

        stack.addArrangedSubview(makeDivider())

        let undoBtn = makeIconButton(symbol: "arrow.uturn.backward", tip: "撤销 (⌘Z)", isActive: false, tag: 0, action: #selector(handleUndo))
        undoBtn.isEnabled = state.canUndo
        stack.addArrangedSubview(undoBtn)

        let redoBtn = makeIconButton(symbol: "arrow.uturn.forward", tip: "重做 (⌘⇧Z)", isActive: false, tag: 0, action: #selector(handleRedo))
        redoBtn.isEnabled = state.canRedo
        stack.addArrangedSubview(redoBtn)

        stack.addArrangedSubview(makeDivider())

        stack.addArrangedSubview(makeIconButton(symbol: "pin", tip: "钉在桌面 (P)", isActive: false, tag: 0, action: #selector(handlePin)))
        stack.addArrangedSubview(makeIconButton(symbol: "text.viewfinder", tip: "离线识字 OCR (O)", isActive: false, tag: 0, action: #selector(handleOCR)))
        stack.addArrangedSubview(makeIconButton(symbol: "square.and.arrow.down", tip: "保存 (⌘S / ⌘⇧S快存)", isActive: false, tag: 0, action: #selector(handleSave)))
        stack.addArrangedSubview(makeIconButton(symbol: "xmark", tip: "取消 (Esc)", isActive: false, tag: 0, action: #selector(handleCancel)))
        stack.addArrangedSubview(makeTextActionButton("✓ 复制", highlighted: false, tip: "复制并完成 (Enter / ⌘C / 双击)", action: #selector(handleCopy)))

        mainBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: mainBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: mainBar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: mainBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: mainBar.trailingAnchor)
        ])

        if let tool = state.activeTool {
            rebuildStyleBar(for: tool)
        }

        switch state.route {
        case .unlistedQR(let url, let host, _):
            trustBanner = buildTrustBanner(url: url, host: host)
            if let trustBanner { addSubview(trustBanner) }
        case .multipleQRCodes(let count):
            let label = NSTextField(labelWithString: " 检测到 \(count) 个二维码，仅支持单码登录 ")
            label.font = .systemFont(ofSize: 11, weight: .medium)
            label.textColor = .white
            label.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.92)
            label.drawsBackground = true
            label.wantsLayer = true
            label.layer?.cornerRadius = 6
            label.layer?.masksToBounds = true
            addSubview(label)
            hintBadge = label
        default:
            break
        }
    }

    private func rebuildStyleBar(for tool: AnnotationTool) {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false

        if tool == .mosaic || tool == .blur {
            let mosaicBtn = makeTextActionButton("马赛克", highlighted: !state.mosaicUsesBlur, tip: "像素马赛克", action: #selector(handleChooseMosaic))
            let blurBtn = makeTextActionButton("高斯模糊", highlighted: state.mosaicUsesBlur, tip: "高斯模糊", action: #selector(handleChooseBlur))
            stack.addArrangedSubview(mosaicBtn)
            stack.addArrangedSubview(blurBtn)
            stack.addArrangedSubview(makeDivider())
        } else {
            for (idx, color) in AnnotationColor.palette.enumerated() {
                let swatch = ColorSwatchButton(
                    color: NSColor(cgColor: color.cgColor) ?? .systemRed,
                    isSelected: color == state.selectedColor,
                    target: self,
                    action: #selector(handleSelectColor(_:))
                )
                swatch.tag = idx
                stack.addArrangedSubview(swatch)
            }
            stack.addArrangedSubview(makeDivider())
        }

        for preset in AnnotationStrokePreset.allCases {
            let isSelected = (preset == state.strokePreset)
            let btn = NSButton(title: preset.displayName, target: self, action: #selector(handleSelectPreset(_:)))
            btn.tag = preset.rawValue
            btn.bezelStyle = .recessed
            btn.isBordered = true
            btn.font = .systemFont(ofSize: 11, weight: isSelected ? .bold : .regular)
            btn.contentTintColor = isSelected ? .controlAccentColor : .labelColor
            btn.state = isSelected ? .on : .off
            stack.addArrangedSubview(btn)
        }

        if state.hasSelectedAnnotation {
            stack.addArrangedSubview(makeDivider())
            let tip = NSTextField(labelWithString: "可拖动 · Delete 删除")
            tip.font = .systemFont(ofSize: 11)
            tip.textColor = .secondaryLabelColor
            stack.addArrangedSubview(tip)
        }

        styleBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: styleBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: styleBar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: styleBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: styleBar.trailingAnchor)
        ])
    }

    private func buildTrustBanner(url: String, host: String) -> NSVisualEffectView {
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

        let trustBtn = TrustButton(title: "加入扫码白名单并登录") { [weak self] in
            self?.onTrustHostAndLogin?(url, host)
        }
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
        return banner
    }

    private func makeDivider() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.separatorColor.cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 1),
            v.heightAnchor.constraint(equalToConstant: 18)
        ])
        return v
    }

    private func makeIconButton(symbol: String, tip: String, isActive: Bool, tag: Int, action: Selector) -> NSButton {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        let btn = NSButton(image: img ?? NSImage(), target: self, action: action)
        btn.tag = tag
        btn.bezelStyle = .recessed
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 6
        btn.layer?.backgroundColor = isActive ? NSColor.controlAccentColor.withAlphaComponent(0.28).cgColor : NSColor.clear.cgColor
        btn.contentTintColor = isActive ? .controlAccentColor : .labelColor
        btn.toolTip = tip
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 26),
            btn.heightAnchor.constraint(equalToConstant: 26)
        ])
        return btn
    }

    private func makeTextActionButton(_ title: String, highlighted: Bool, tip: String, action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.bezelStyle = .rounded
        btn.font = .systemFont(ofSize: 12, weight: .semibold)
        btn.toolTip = tip
        if highlighted {
            btn.bezelColor = .controlAccentColor
        }
        return btn
    }

    private func toolIndex(_ tool: AnnotationTool) -> Int {
        AnnotationTool.allCases.firstIndex(of: tool) ?? 0
    }

    @objc private func handleWeComLogin() { onWeComLogin?() }
    @objc private func handleSelectTool(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0 && idx < AnnotationTool.allCases.count else { return }
        let tapped = AnnotationTool.allCases[idx]
        if tapped == .mosaic {
            if state.activeTool == .mosaic || state.activeTool == .blur {
                onSelectTool?(nil)
            } else {
                onSelectTool?(state.mosaicUsesBlur ? .blur : .mosaic)
            }
            return
        }
        if state.activeTool == tapped {
            onSelectTool?(nil)
        } else {
            onSelectTool?(tapped)
        }
    }
    @objc private func handleSelectColor(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0 && idx < AnnotationColor.palette.count else { return }
        onSelectColor?(AnnotationColor.palette[idx])
    }
    @objc private func handleSelectPreset(_ sender: NSButton) {
        if let preset = AnnotationStrokePreset(rawValue: sender.tag) {
            onSelectPreset?(preset)
        }
    }
    @objc private func handleChooseMosaic() { onToggleMosaicMode?(false) }
    @objc private func handleChooseBlur() { onToggleMosaicMode?(true) }
    @objc private func handleUndo() { onUndo?() }
    @objc private func handleRedo() { onRedo?() }
    @objc private func handlePin() { onPin?() }
    @objc private func handleCopy() { onCopy?() }
    @objc private func handleOCR() { onOCR?() }
    @objc private func handleSave() { onSave?() }
    @objc private func handleCancel() { onCancel?() }
}

private final class ColorSwatchButton: NSButton {
    private let swatchColor: NSColor
    private let isSwatchSelected: Bool

    init(color: NSColor, isSelected: Bool, target: AnyObject?, action: Selector?) {
        self.swatchColor = color
        self.isSwatchSelected = isSelected
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        self.target = target
        self.action = action
        isBordered = false
        title = ""
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 18),
            heightAnchor.constraint(equalToConstant: 18)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let outer = bounds.insetBy(dx: 1, dy: 1)
        if isSwatchSelected {
            NSColor.white.setStroke()
            let ring = NSBezierPath(ovalIn: outer)
            ring.lineWidth = 2
            ring.stroke()
        }
        let inner = bounds.insetBy(dx: isSwatchSelected ? 3.5 : 2.5, dy: isSwatchSelected ? 3.5 : 2.5)
        let dot = NSBezierPath(ovalIn: inner)
        swatchColor.setFill()
        dot.fill()
        NSColor.black.withAlphaComponent(0.25).setStroke()
        dot.lineWidth = 0.75
        dot.stroke()
    }
}

private final class TrustButton: NSButton {
    private let onTap: () -> Void

    init(title: String, onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(frame: .zero)
        self.title = title
        self.target = self
        self.action = #selector(triggered)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func triggered() {
        onTap()
    }
}
