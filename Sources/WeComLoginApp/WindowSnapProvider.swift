import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import WeComLoginCore

enum WindowSnapProvider {
    /// Captures on-screen window rects before the overlay panels appear.
    /// Returned rects are ordered front-to-back and expressed in each display's local AppKit coordinates.
    @MainActor
    static func snapshotWindowsByDisplay(displays: [CapturedDisplay]) -> [CGDirectDisplayID: [CGRect]] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let primaryHeight = primaryDisplayHeight()
        let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []

        var appKitWindows: [CGRect] = []
        appKitWindows.reserveCapacity(rawList.count)

        for info in rawList {
            if let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid == ownPID {
                continue
            }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }
            if let layer = info[kCGWindowLayer as String] as? Int, layer < 0 || layer > 25 {
                // Skip desktop wallpaper/negative layers and screensaver overlays; keep normal windows, docks, and menus.
                continue
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  cgRect.width >= 12,
                  cgRect.height >= 12 else {
                continue
            }
            let appKitRect = SelectionGeometry.convertCGWindowRectToAppKit(
                cgRect,
                primaryDisplayHeight: primaryHeight
            )
            appKitWindows.append(appKitRect)
        }

        var result: [CGDirectDisplayID: [CGRect]] = [:]
        for display in displays {
            let screenFrame = display.screen.frame
            var localRects: [CGRect] = []
            for winRect in appKitWindows {
                let clipped = winRect.intersection(screenFrame)
                guard !clipped.isNull, clipped.width >= 12, clipped.height >= 12 else {
                    continue
                }
                let local = clipped.offsetBy(dx: -screenFrame.origin.x, dy: -screenFrame.origin.y)
                if localRects.last != local {
                    localRects.append(local)
                }
            }
            // Append full display bounds as lowest fallback snap target.
            localRects.append(CGRect(origin: .zero, size: screenFrame.size))
            result[display.displayID] = localRects
        }
        return result
    }

    @MainActor
    static func primaryDisplayHeight() -> CGFloat {
        if let main = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            return main.frame.height
        }
        return NSScreen.screens.first?.frame.height ?? CGFloat(CGDisplayPixelsHigh(CGMainDisplayID()))
    }
}

/// Optional throttled AX sub-element snap helper running on a dedicated background queue.
final class AXElementSnapper {
    private let queue = DispatchQueue(label: "com.local.WeComLoginHelper.axElementSnap", qos: .userInteractive)
    private let systemWide: AXUIElement
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private var lastQueryTime: CFAbsoluteTime = 0
    private var requestToken: UInt64 = 0
    private let lock = NSLock()
    private let minInterval: CFAbsoluteTime = 0.045

    init() {
        self.systemWide = AXUIElementCreateSystemWide()
    }

    func query(
        screenPoint: NSPoint,
        displayFrame: NSRect,
        primaryDisplayHeight: CGFloat,
        completion: @escaping (CGRect?) -> Void
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        guard now - lastQueryTime >= minInterval else {
            lock.unlock()
            return
        }
        lastQueryTime = now
        requestToken &+= 1
        let token = requestToken
        lock.unlock()

        let quartzX = Float(screenPoint.x)
        let quartzY = Float(primaryDisplayHeight - screenPoint.y)

        queue.async { [weak self] in
            guard let self else { return }
            var found: AXUIElement?
            let err = AXUIElementCopyElementAtPosition(self.systemWide, quartzX, quartzY, &found)
            var resultRect: CGRect?

            if err == .success, let element = found {
                var pid: pid_t = 0
                AXUIElementGetPid(element, &pid)
                if pid != self.ownPID {
                    AXUIElementSetMessagingTimeout(element, 0.04)
                    if let cgRect = Self.readFrame(of: element) {
                        let appKitRect = SelectionGeometry.convertCGWindowRectToAppKit(
                            cgRect,
                            primaryDisplayHeight: primaryDisplayHeight
                        )
                        let clipped = appKitRect.intersection(displayFrame)
                        if !clipped.isNull,
                           clipped.width >= 12,
                           clipped.height >= 12,
                           clipped.width * clipped.height < displayFrame.width * displayFrame.height * 0.98 {
                            resultRect = clipped.offsetBy(dx: -displayFrame.origin.x, dy: -displayFrame.origin.y)
                        }
                    }
                }
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let isCurrent = (self.requestToken == token)
                self.lock.unlock()
                if isCurrent {
                    completion(resultRect)
                }
            }
        }
    }

    func cancelPending() {
        lock.lock()
        requestToken &+= 1
        lock.unlock()
    }

    private static func readFrame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, CFGetTypeID(posVal) == AXValueGetTypeID(),
              let sizeVal = sizeRef, CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }
}
