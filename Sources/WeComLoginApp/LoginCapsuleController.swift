import AppKit
import SwiftUI
import WeComLoginCore

private final class LoginCapsulePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
}

@MainActor
final class LoginCapsuleController {
    private lazy var panel = LoginCapsulePanel()
    private var generation: UInt64 = 0
    private(set) var scanScreenFrame = CGRect.zero

    func show(_ feedback: LoginFeedback, screenRect: CGRect? = nil) {
        generation += 1
        let token = generation
        if feedback == .loading || !panel.isVisible {
            let point = screenRect.map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
            scanScreenFrame = screen.visibleFrame
            // Keep a fixed transparent margin for the shadow and shake. Only the capsule animates.
            let bounds = LoginCapsuleLayout.frame(in: scanScreenFrame, preferredWidth: 360)
            panel.setFrame(bounds.insetBy(dx: -14, dy: -14), display: false)
        }
        let view = LoginCapsule(feedback: feedback, visibleFrame: scanScreenFrame)
        if let host = panel.contentView as? NSHostingView<LoginCapsule>, feedback != .loading {
            host.rootView = view
        } else {
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            panel.contentView = host
        }
        panel.orderFrontRegardless()

        guard let duration = feedback.duration else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.generation == token else { return }
            (self.panel.contentView as? NSHostingView<LoginCapsule>)?.rootView.fading = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
                guard let self, self.generation == token else { return }
                self.hide()
            }
        }
    }

    func hide() {
        generation += 1
        panel.orderOut(nil)
        panel.contentView = nil
    }
}

private struct LoginCapsule: View {
    let feedback: LoginFeedback
    let visibleFrame: CGRect
    let started = Date()
    var fading = false

    private var label: (text: String, color: Color) {
        switch feedback {
        case .loading:
            return ("正在扫码登录中…", .white)
        case .succeeded(let prompt):
            let name = URLValidator.redactSensitive(prompt).trimmingCharacters(in: .whitespacesAndNewlines)
            let system = name.hasSuffix("登录确认") && name.count > 4 ? String(name.dropLast(4)) : name
            return ("已提交确认 · \(system)", Color(red: 0.59, green: 1, blue: 0.81))
        case .failed(let message):
            return ("未完成认证 · \(message)", Color(red: 1, green: 0.64, blue: 0.48))
        case .manualConfirm:
            return ("确认页已打开 · 请在企微确认", Color(red: 0.63, green: 0.84, blue: 1))
        case .takeover(let message, let confirmed):
            return ("\(confirmed ? "已提交确认" : "未完成认证") · \(message)", .white)
        }
    }

    var body: some View {
        let label = label
        let textWidth = (label.text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold)]).width
        let size = LoginCapsuleLayout.frame(in: visibleFrame, preferredWidth: ceil(textWidth) + 92).size
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { tick in
            let t = max(0, tick.date.timeIntervalSince(started))
            HStack(spacing: 10) {
                LoginCat(feedback: feedback, time: t)
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)
                Text(verbatim: label.text)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(label.color)
                    .lineLimit(1)
            }
            .padding(.leading, 14)
            .padding(.trailing, 22)
            .frame(width: size.width, height: size.height)
            .background(.black.opacity(0.38), in: Capsule())
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.19), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.24), radius: 6, y: 3)
            .animation(.snappy(duration: 0.32), value: size.width)
            .offset(x: shake(at: t))
        }
        .environment(\.colorScheme, .dark)
        .opacity(fading ? 0 : 1)
        .animation(.easeOut(duration: 0.2), value: fading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func shake(at time: Double) -> CGFloat {
        guard case .failed = feedback, time < 0.45 else { return 0 }
        return 4 * sin(time * 42) * (1 - time / 0.45)
    }
}
