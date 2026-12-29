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

    private let milk = CGColor(red: 1, green: 0.973, blue: 0.9, alpha: 1)
    private let outline = CGColor(red: 0.67, green: 0.54, blue: 0.45, alpha: 1)
    private let ink = CGColor(red: 0.26, green: 0.18, blue: 0.17, alpha: 1)
    private let pink = CGColor(red: 1, green: 0.62, blue: 0.61, alpha: 1)

    private func draw(in cg: CGContext) {
        let loading = feedback == .loading
        let happy: Bool
        let sad: Bool
        let waving: Bool
        switch feedback {
        case .succeeded: (happy, sad, waving) = (true, false, false)
        case .failed: (happy, sad, waving) = (false, true, false)
        case .manualConfirm: (happy, sad, waving) = (false, false, true)
        case .takeover(_, let confirmed): (happy, sad, waving) = (confirmed, !confirmed, false)
        case .loading: (happy, sad, waving) = (false, false, false)
        }
        let breath = loading ? sin(time * 3.7) : 0
        let bounce = happy ? exp(-6 * time) * sin(15 * time) : 0
        cg.translateBy(x: 40, y: 74 - 1.5 * breath - 5 * bounce)
        cg.scaleBy(x: 1 + 0.08 * bounce, y: 1 + 0.014 * breath + 0.11 * bounce)
        cg.translateBy(x: -40, y: -74)
        let twitch = loading ? pow(max(0, sin(time * 2.65)), 6.0) * sin(23 * time) : 0
        let droop = sad ? 1 - exp(-12 * time) : 0
        head(in: cg, droop: droop, twitch: twitch)
        let blink = abs((time + 1.6).truncatingRemainder(dividingBy: 3.3) - 2.8)
        face(in: cg, happy: happy, sad: sad, blink: loading ? min(1, blink / 0.095) : 1)
        phone(in: cg, loading: loading, checked: happy)
        paw(in: cg, x: 22, y: 64, angle: 0.32)
        let wave = waving ? sin(time * 13) : 0
        paw(in: cg, x: waving ? 69 + 3 * wave : 58, y: waving ? 52 : 64, angle: waving ? wave * 0.45 : -0.32)
        if case .succeeded = feedback, time < 1.15 { sparkles(in: cg) }
    }

    private func head(in cg: CGContext, droop: Double, twitch: Double) {
        // Draw each ear into the cheek contour so its tip can fold without a visible joint.
        let lx = 13 - 10 * droop + 3 * twitch, ly = 6 + 16 * droop + 2 * twitch
        let rx = 67 + 10 * droop + 2 * twitch, ry = 6 + 16 * droop - 2 * twitch
        cg.move(to: CGPoint(x: 8, y: 31))
        cg.addCurve(to: CGPoint(x: lx, y: ly), control1: CGPoint(x: 7, y: 23), control2: CGPoint(x: lx - 4, y: ly + 2))
        cg.addCurve(to: CGPoint(x: 28, y: 14), control1: CGPoint(x: lx + 4, y: ly - 3), control2: CGPoint(x: 24, y: 10))
        cg.addCurve(to: CGPoint(x: 52, y: 14), control1: CGPoint(x: 35, y: 11), control2: CGPoint(x: 45, y: 11))
        cg.addCurve(to: CGPoint(x: rx, y: ry), control1: CGPoint(x: 56, y: 10), control2: CGPoint(x: rx - 4, y: ry - 3))
        cg.addCurve(to: CGPoint(x: 72, y: 31), control1: CGPoint(x: rx + 4, y: ry + 2), control2: CGPoint(x: 73, y: 23))
        cg.addCurve(to: CGPoint(x: 65, y: 59), control1: CGPoint(x: 80, y: 43), control2: CGPoint(x: 74, y: 54))
        cg.addCurve(to: CGPoint(x: 15, y: 59), control1: CGPoint(x: 54, y: 66), control2: CGPoint(x: 26, y: 66))
        cg.addCurve(to: CGPoint(x: 8, y: 31), control1: CGPoint(x: 6, y: 54), control2: CGPoint(x: 0, y: 43))
        cg.closePath()
        cg.setLineWidth(2)
        cg.setStrokeColor(outline)
        cg.setFillColor(milk)
        cg.drawPath(using: .fillStroke)
        for (x, y, side) in [(lx, ly, 1.0), (rx, ry, -1.0)] {
            cg.saveGState()
            cg.translateBy(x: x, y: y)
            cg.scaleBy(x: side, y: 1)
            cg.rotate(by: -droop * 0.96)
            cg.move(to: CGPoint(x: 0, y: 15))
            cg.addQuadCurve(to: CGPoint(x: 2, y: 5), control: CGPoint(x: -1, y: 7))
            cg.addQuadCurve(to: CGPoint(x: 10, y: 10), control: CGPoint(x: 4, y: 4))
            cg.addQuadCurve(to: CGPoint(x: 0, y: 15), control: CGPoint(x: 5, y: 11))
            cg.setFillColor(pink)
            cg.fillPath()
            cg.restoreGState()
        }
        cg.setStrokeColor(CGColor(red: 0.95, green: 0.82, blue: 0.65, alpha: 0.85))
        cg.setLineWidth(3.5)
        for x in [34, 40, 46] {
            cg.move(to: CGPoint(x: x, y: 15))
            cg.addLine(to: CGPoint(x: x, y: x == 40 ? 21 : 18))
        }
        cg.strokePath()
    }

    private func face(in cg: CGContext, happy: Bool, sad: Bool, blink: CGFloat) {
        for side in [-1.0, 1.0] {
            cg.saveGState()
            cg.translateBy(x: 40, y: 0)
            cg.scaleBy(x: side, y: 1)
            cg.setFillColor(pink.copy(alpha: 0.56)!)
            cg.fillEllipse(in: CGRect(x: 16, y: 41, width: 12, height: 6))
            cg.setLineWidth(1.6)
            cg.setStrokeColor(outline)
            cg.move(to: CGPoint(x: 27, y: 42))
            cg.addLine(to: CGPoint(x: 38, y: 40))
            cg.move(to: CGPoint(x: 27, y: 47))
            cg.addLine(to: CGPoint(x: 36, y: 50))
            cg.strokePath()
            cg.setStrokeColor(ink)
            cg.setLineWidth(3.4)
            if happy || sad {
                cg.move(to: CGPoint(x: 8, y: happy ? 37 : 35))
                cg.addQuadCurve(to: CGPoint(x: 19, y: 37), control: CGPoint(x: 13, y: happy ? 25 : 42))
                cg.strokePath()
                if sad {
                    cg.setLineWidth(2.3)
                    cg.move(to: CGPoint(x: 9, y: 28))
                    cg.addQuadCurve(to: CGPoint(x: 17, y: 31), control: CGPoint(x: 12, y: 32))
                    cg.strokePath()
                }
            } else {
                let height = max(2, 12 * blink)
                cg.setFillColor(ink)
                cg.fillEllipse(in: CGRect(x: 8, y: 35 - height / 2, width: 10, height: height))
                if blink > 0.55 {
                    cg.setFillColor(.white)
                    cg.fillEllipse(in: CGRect(x: 10, y: 31, width: 3.7, height: 3.7))
                    cg.fillEllipse(in: CGRect(x: 14, y: 36, width: 1.9, height: 1.9))
                }
            }
            cg.restoreGState()
        }
        cg.setFillColor(CGColor(red: 0.85, green: 0.48, blue: 0.45, alpha: 1))
        cg.fillEllipse(in: CGRect(x: 37.2, y: 38, width: 5.6, height: 3.8))
        cg.setStrokeColor(ink)
        cg.setLineWidth(2)
        cg.move(to: CGPoint(x: 33, y: 44))
        cg.addQuadCurve(to: CGPoint(x: 40, y: 42), control: CGPoint(x: 37, y: sad ? 40 : 49))
        cg.addQuadCurve(to: CGPoint(x: 47, y: 44), control: CGPoint(x: 43, y: sad ? 40 : 49))
        cg.strokePath()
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
        cg.move(to: CGPoint(x: -8, y: -3))
        cg.addCurve(to: CGPoint(x: 8, y: -3), control1: CGPoint(x: -8, y: -13), control2: CGPoint(x: 8, y: -13))
        cg.addCurve(to: CGPoint(x: -8, y: -3), control1: CGPoint(x: 11, y: 12), control2: CGPoint(x: -11, y: 12))
        cg.setStrokeColor(outline)
        cg.setLineWidth(1.7)
        cg.setFillColor(milk)
        cg.drawPath(using: .fillStroke)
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
