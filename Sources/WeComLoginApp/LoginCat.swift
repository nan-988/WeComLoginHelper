import SwiftUI
import WeComLoginCore

struct LoginCat: View {
    let feedback: LoginFeedback
    let time: Double

    var body: some View {
        Canvas { context, size in
            context.withCGContext { cg in
                // Leave room for stars and the waving paw beyond the 40 pt portrait.
                cg.translateBy(x: 6, y: 6)
                cg.scaleBy(x: (size.width - 12) / 80, y: (size.height - 12) / 80)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                draw(in: cg)
            }
        }
        .padding(-6)
    }

    private let snow = CGColor(red: 1, green: 0.992, blue: 0.969, alpha: 1)
    private let frost = CGColor(red: 0.84, green: 0.88, blue: 0.92, alpha: 1)
    private let silver = CGColor(red: 0.73, green: 0.76, blue: 0.81, alpha: 1)
    private let stripe = CGColor(red: 0.31, green: 0.34, blue: 0.42, alpha: 1)
    private let ink = CGColor(red: 0.13, green: 0.15, blue: 0.21, alpha: 1)
    private let pink = CGColor(red: 1, green: 0.63, blue: 0.66, alpha: 1)

    private func draw(in cg: CGContext) {
        let loading = feedback == .loading
        let happy: Bool
        let sad: Bool
        let waving: Bool
        let checked: Bool
        switch feedback {
        case .succeeded: (happy, sad, waving, checked) = (true, false, false, true)
        case .failed: (happy, sad, waving, checked) = (false, true, false, false)
        case .manualConfirm: (happy, sad, waving, checked) = (false, false, true, false)
        case .takeover(_, let confirmed): (happy, sad, waving, checked) = (false, false, false, confirmed)
        case .loading: (happy, sad, waving, checked) = (false, false, false, false)
        }
        let breath = loading ? sin(time * 3.7) : 0
        let bounce = happy ? exp(-6 * time) * sin(15 * time) : 0
        cg.translateBy(x: 40, y: 74 - breath - 2 * bounce)
        cg.scaleBy(x: 1 + 0.07 * bounce, y: 1 + 0.012 * breath + 0.065 * bounce)
        cg.translateBy(x: 0, y: -74)
        let twitch = loading ? pow(max(0, sin(time * 2.65)), 6.0) * sin(23 * time) : 0
        let droop = sad ? 1 - exp(-12 * time) : 0
        let blink = abs((time + 1.6).truncatingRemainder(dividingBy: 3.3) - 2.8)
        for side in [-1.0, 1.0] {
            cg.saveGState()
            cg.scaleBy(x: side, y: 1)
            ruff(in: cg, breath: breath)
            ear(in: cg, droop: droop, twitch: twitch * (side > 0 ? 1 : -0.6))
            cg.restoreGState()
        }
        head(in: cg, happy: happy, sad: sad, blink: loading ? min(1, blink / 0.095) : 1, calm: checked && !happy)
        cg.translateBy(x: -40, y: 0)
        cg.saveGState()
        cg.translateBy(x: 8, y: 18)
        cg.scaleBy(x: 0.8, y: 0.8)
        phone(in: cg, loading: loading, checked: checked)
        cg.restoreGState()
        paw(in: cg, x: 24, y: 68, angle: 0.32)
        let wave = waving ? sin(time * 13) : 0
        paw(in: cg, x: waving ? 72 + 3 * wave : 56, y: waving ? 55 : 68, angle: waving ? wave * 0.45 : -0.32)
        if happy && time < 1.15 { sparkles(in: cg) }
    }

    private func ruff(in cg: CGContext, breath: Double) {
        cg.saveGState()
        cg.scaleBy(x: 1 + 0.025 * breath, y: 1)
        cg.start(-0.5, 40)
        cg.quad(25, 32, 38, 55)
        cg.line(32, 54)
        cg.quad(39, 60, 39, 68)
        cg.line(33, 64)
        cg.quad(35, 71, 32, 75)
        cg.line(28, 71)
        cg.quad(24, 78, 17, 80)
        cg.line(18, 76)
        cg.quad(10, 82, -0.5, 80)
        cg.paint(frost)
        cg.start(-0.5, 43)
        cg.line(27, 45)
        cg.quad(33, 49, 34, 59)
        cg.line(28, 55)
        cg.quad(33, 60, 32, 68)
        cg.line(26, 63)
        cg.quad(26, 70, 18, 75)
        cg.line(18, 70)
        cg.quad(11, 76, -0.5, 78)
        cg.paint(snow)
        cg.restoreGState()
    }

    private func ear(in cg: CGContext, droop: Double, twitch: Double) {
        // Rotate the whole ear, including the lynx tips and the long white inner tufts.
        cg.saveGState()
        cg.translateBy(x: 20, y: 26)
        cg.rotate(by: 1.57 * droop + 0.11 * twitch)
        cg.scaleBy(x: 1, y: 1 - 0.19 * droop)
        cg.translateBy(x: -20, y: -26)
        cg.start(12, 33)
        cg.curve(5, 23, 15, 10, 25, 4)
        cg.quad(28, 2, 28, -5)
        cg.quad(30, -1, 29, 4)
        cg.line(33, -2)
        cg.quad(33, 3, 30, 8)
        cg.line(34, 5)
        cg.quad(31, 11, 32, 16)
        cg.quad(34, 25, 29, 36)
        cg.paint(silver, edge: frost, width: 1.2)
        cg.start(22, 7)
        cg.quad(28, 4, 28, -4)
        cg.line(29, 5)
        cg.line(32, 0)
        cg.line(29, 11)
        cg.line(26, 8)
        cg.line(23, 12)
        cg.paint(stripe)
        cg.start(15, 28)
        cg.quad(10, 20, 26, 9)
        cg.quad(31, 18, 27, 31)
        cg.paint(pink, edge: stripe, width: 1.6)
        cg.start(12, 24)
        cg.line(19, 19)
        cg.line(17, 23)
        cg.quad(24, 19, 25, 13)
        cg.quad(27, 18, 23, 23)
        cg.line(29, 19)
        cg.quad(28, 24, 24, 26)
        cg.line(30, 24)
        cg.line(26, 33)
        cg.paint(snow)
        cg.restoreGState()
    }

    private func head(in cg: CGContext, happy: Bool, sad: Bool, blink: Double, calm: Bool) {
        cg.setFillColor(silver)
        cg.fillEllipse(in: CGRect(x: -29, y: 17, width: 58, height: 42))
        for side in [-1.0, 1.0] {
            cg.saveGState()
            cg.scaleBy(x: side, y: 1)
            // The silver cheek locks fan out over the outer white ruff.
            cg.start(-0.5, 18)
            cg.quad(6, 14, 12, 17)
            cg.line(9, 18)
            cg.quad(23, 18, 28, 31)
            cg.line(31, 29)
            cg.line(31, 35)
            cg.quad(36, 38, 38, 43)
            cg.line(33, 42)
            cg.quad(35, 47, 39, 49)
            cg.quad(35, 51, 30, 50)
            cg.line(33, 55)
            cg.quad(24, 54, 18, 51)
            cg.line(14, 57)
            cg.line(-0.5, 58)
            cg.paint(silver)
            cg.start(-0.5, 35)
            cg.quad(10, 24, 22, 29)
            cg.line(17, 30)
            cg.quad(22, 31, 25, 35)
            cg.line(19, 42)
            cg.line(27, 40)
            cg.line(23, 44)
            cg.line(33, 48)
            cg.line(26, 48)
            cg.line(29, 53)
            cg.line(21, 51)
            cg.line(22, 56)
            cg.line(-0.5, 59)
            cg.paint(frost)
            cg.start(24, 25)
            cg.quad(22, 29, 15, 30)
            cg.quad(24, 31, 27, 29)
            cg.paint(stripe)
            cg.start(31, 33)
            cg.quad(28, 39, 20, 39)
            cg.quad(25, 35, 31, 33)
            cg.paint(stripe)
            cg.start(34, 41)
            cg.quad(30, 45, 23, 43)
            cg.line(31, 40)
            cg.paint(stripe)
            cg.setFillColor(pink.copy(alpha: happy ? 0.8 : 0.5)!)
            cg.fillEllipse(in: CGRect(x: 15, y: 43, width: 10, height: 4.5))
            eye(in: cg, happy: happy, sad: sad, blink: blink, calm: calm)
            cg.restoreGState()
        }
        // A tapered M, with two shorter guard stripes on the temples.
        cg.start(-14, 28)
        cg.quad(-10, 24, -10, 17)
        cg.quad(-5, 17, 0, 24)
        cg.quad(5, 17, 10, 17)
        cg.quad(10, 24, 14, 28)
        cg.quad(8, 27, 7, 22)
        cg.quad(3, 25, 0, 31)
        cg.quad(-3, 25, -7, 22)
        cg.quad(-8, 27, -14, 28)
        cg.paint(stripe)
        muzzle(in: cg, sad: sad)
        if sad {
            cg.saveGState()
            cg.translateBy(x: 25, y: 26 + 1.4 * sin(5 * time))
            cg.start(0, -6)
            cg.curve(-2, -3, -8, 5, 0, 6)
            cg.curve(8, 5, 2, -3, 0, -6)
            cg.paint(CGColor(red: 0.33, green: 0.76, blue: 1, alpha: 1), edge: snow, width: 1.2)
            cg.setFillColor(.white)
            cg.fillEllipse(in: CGRect(x: -2, y: 0, width: 2, height: 3))
            cg.restoreGState()
        }
    }

    private func eye(in cg: CGContext, happy: Bool, sad: Bool, blink: Double, calm: Bool) {
        if happy || sad || calm {
            cg.start(7, happy ? 39 : 36)
            cg.quad(13, happy ? 27 : 44, 20, happy ? 39 : 36)
            cg.stroke(ink, width: 3.2)
            if sad {
                cg.start(8, 30)
                cg.quad(12, 34, 18, 31)
                cg.stroke(stripe, width: 2.3)
            }
            return
        }
        cg.saveGState()
        cg.translateBy(x: 13, y: 37)
        cg.scaleBy(x: 1, y: max(0.1, blink))
        cg.start(-7, 1)
        cg.curve(-7, -6, -2, -9, 7, -6)
        cg.curve(8, 3, 3, 8, -3, 6)
        cg.quad(-7, 5, -7, 1)
        cg.paint(CGColor(red: 1, green: 0.73, blue: 0.26, alpha: 1), edge: ink, width: 2)
        cg.setFillColor(ink)
        cg.fillEllipse(in: CGRect(x: -5.5, y: -6.4, width: 9.6, height: 10.8))
        cg.setFillColor(.white)
        cg.fillEllipse(in: CGRect(x: -4.7, y: -5, width: 4.2, height: 4.2))
        cg.fillEllipse(in: CGRect(x: 1, y: 1, width: 2.2, height: 2.2))
        cg.restoreGState()
    }

    private func muzzle(in cg: CGContext, sad: Bool) {
        cg.start(0, 43)
        cg.curve(13, 39, 16, 46, 14, 52)
        cg.quad(13, 58, 0, 57)
        cg.quad(-13, 58, -14, 52)
        cg.curve(-16, 46, -13, 39, 0, 43)
        cg.paint(snow)
        cg.start(-4, 45)
        cg.quad(0, 42, 4, 45)
        cg.quad(0, 52, -4, 45)
        cg.paint(pink, edge: stripe, width: 1.25)
        for side in [-1.0, 1.0] {
            cg.saveGState()
            cg.scaleBy(x: side, y: 1)
            cg.start(0, 49)
            cg.quad(3, sad ? 48 : 55, 7, sad ? 52 : 50)
            cg.stroke(ink, width: 1.9)
            cg.start(12, 48)
            cg.quad(27, 44, 42, 46)
            cg.start(12, 51)
            cg.quad(30, 50, 41, 56)
            cg.stroke(.white, width: 1.45)
            cg.restoreGState()
        }
    }

    private func phone(in cg: CGContext, loading: Bool, checked: Bool) {
        let shell = CGRect(x: 26, y: 49, width: 28, height: 30)
        let screen = shell.insetBy(dx: 3, dy: 3)
        cg.setFillColor(CGColor(red: 0.12, green: 0.17, blue: 0.25, alpha: 1))
        cg.addPath(CGPath(roundedRect: shell, cornerWidth: 6, cornerHeight: 6, transform: nil))
        cg.fillPath()
        cg.saveGState()
        cg.addPath(CGPath(roundedRect: screen, cornerWidth: 3, cornerHeight: 3, transform: nil))
        cg.clip()
        let teal = CGColor(red: 0.02, green: 0.75, blue: 0.52, alpha: 1)
        let blue = CGColor(red: 0.09, green: 0.43, blue: 0.92, alpha: 1)
        let gradient = CGGradient(colorsSpace: nil, colors: [checked ? teal : blue, teal] as CFArray, locations: nil)!
        cg.drawLinearGradient(gradient, start: screen.origin, end: CGPoint(x: 51, y: 76), options: [])
        cg.setStrokeColor(.white)
        if checked {
            cg.setLineWidth(3.4)
            cg.move(to: CGPoint(x: 33.5, y: 64))
            cg.addLine(to: CGPoint(x: 38, y: 68.5))
            cg.addLine(to: CGPoint(x: 46.5, y: 59))
            cg.strokePath()
        } else if loading {
            let y = 64 - 9 * cos(time * 4.5)
            let glow = CGColor(red: 0.43, green: 1, blue: 0.68, alpha: 1)
            cg.setShadow(offset: .zero, blur: 5, color: glow)
            cg.setStrokeColor(glow)
            cg.setLineWidth(3)
            cg.move(to: CGPoint(x: 30, y: y))
            cg.addLine(to: CGPoint(x: 50, y: y))
            cg.strokePath()
        }
        cg.restoreGState()
    }

    private func paw(in cg: CGContext, x: Double, y: Double, angle: Double) {
        cg.saveGState()
        cg.translateBy(x: x, y: y)
        cg.rotate(by: angle)
        cg.start(-8, 0)
        cg.quad(-10, -8, -4, -7)
        cg.quad(0, -13, 4, -7)
        cg.quad(10, -8, 8, 0)
        cg.line(9, 3)
        cg.line(7, 2)
        cg.curve(6, 10, -6, 10, -7, 2)
        cg.line(-9, 3)
        cg.paint(snow, edge: silver, width: 1.4)
        cg.setFillColor(pink)
        cg.fillEllipse(in: CGRect(x: -3.6, y: -1, width: 7.2, height: 5.5))
        for x in [-4, 0, 4] {
            cg.fillEllipse(in: CGRect(x: CGFloat(x) - 1.3, y: x == 0 ? -6 : -5, width: 2.6, height: 3))
        }
        cg.restoreGState()
    }

    private func sparkles(in cg: CGContext) {
        let colors = [CGColor(red: 1, green: 0.84, blue: 0.28, alpha: 1), pink, CGColor(red: 0.4, green: 1, blue: 0.87, alpha: 1)]
        let p = time / 1.15
        for i in 0..<8 {
            let angle = Double(i) * .pi / 4 + 0.17
            let radius = 24 + (1 - pow(1 - p, 3)) * (i.isMultiple(of: 2) ? 23 : 29)
            cg.saveGState()
            cg.translateBy(x: 40 + cos(angle) * radius, y: 40 + sin(angle) * radius * 0.84)
            cg.rotate(by: p * 2 + angle)
            cg.setFillColor(colors[i % 3])
            cg.setAlpha(min(1, (1 - p) * 2))
            let r = 5 * sin(sqrt(p) * .pi)
            cg.move(to: CGPoint(x: 0, y: -r))
            for point in [CGPoint(x: r, y: 0), CGPoint(x: 0, y: r), CGPoint(x: -r, y: 0), CGPoint(x: 0, y: -r)] {
                cg.addQuadCurve(to: point, control: .zero)
            }
            cg.fillPath()
            cg.restoreGState()
        }
    }
}

// Bézier coordinates are in the portrait's 80-unit drawing space, control points first.
private extension CGContext {
    func start(_ x: CGFloat, _ y: CGFloat) { move(to: CGPoint(x: x, y: y)) }
    func line(_ x: CGFloat, _ y: CGFloat) { addLine(to: CGPoint(x: x, y: y)) }
    func quad(_ cx: CGFloat, _ cy: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
    }
    func curve(_ ax: CGFloat, _ ay: CGFloat, _ bx: CGFloat, _ by: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: ax, y: ay), control2: CGPoint(x: bx, y: by))
    }
    func paint(_ color: CGColor, edge: CGColor? = nil, width: CGFloat = 1) {
        closePath()
        setFillColor(color)
        if let edge { setStrokeColor(edge) }
        setLineWidth(width)
        drawPath(using: edge == nil ? .fill : .fillStroke)
    }
    func stroke(_ color: CGColor, width: CGFloat) {
        setStrokeColor(color)
        setLineWidth(width)
        strokePath()
    }
}
