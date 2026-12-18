import CoreGraphics
import Foundation

public enum TrafficLightLogic {
    public static func shouldInterceptClick(
        clickPoint: CGPoint,
        windowTitle: String,
        isMinimized: Bool,
        childCount: Int,
        windowFrame: CGRect,
        closeButtonFrame: CGRect?,
        minimizeButtonFrame: CGRect?,
        optionKeyHeld: Bool
    ) -> Bool {
        if optionKeyHeld {
            return false
        }
        guard windowTitle == "企业微信",
              !isMinimized,
              childCount > 3 else {
            return false
        }

        let topLeftStrip = CGRect(
            x: windowFrame.minX - 4,
            y: windowFrame.minY - 4,
            width: 100,
            height: 46
        )
        guard topLeftStrip.contains(clickPoint) else {
            return false
        }

        if let closeFrame = closeButtonFrame,
           closeFrame.insetBy(dx: -2, dy: -2).contains(clickPoint) {
            return true
        }
        if let minFrame = minimizeButtonFrame,
           minFrame.insetBy(dx: -2, dy: -2).contains(clickPoint) {
            return true
        }
        return false
    }
}
