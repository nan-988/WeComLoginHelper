import CoreGraphics
import Foundation

public enum TrafficLightLogic {
    public enum TrafficLightButton: String, Sendable, Equatable {
        case close
        case minimize
    }

    public enum ClickInvalidationReason: String, Sendable, Equatable {
        case newMouseDown
        case optionKey
        case otherInput
        case draggedOut
        case mismatchedUp
        case timeout
        case appDeactivated
        case appActivated
        case windowChanged
        case tapDisabled
        case stopped
    }

    public struct TargetButtonHit: Sendable, Equatable {
        public let button: TrafficLightButton
        public let hitRect: CGRect
        public let pid: pid_t
        public let windowID: CGWindowID
        public let windowFrame: CGRect
        public let snapshotGeneration: UInt64
        public let activationGeneration: UInt64

        public init(
            button: TrafficLightButton,
            hitRect: CGRect,
            pid: pid_t,
            windowID: CGWindowID,
            windowFrame: CGRect,
            snapshotGeneration: UInt64 = 0,
            activationGeneration: UInt64 = 0
        ) {
            self.button = button
            self.hitRect = hitRect
            self.pid = pid
            self.windowID = windowID
            self.windowFrame = windowFrame
            self.snapshotGeneration = snapshotGeneration
            self.activationGeneration = activationGeneration
        }
    }

    public struct PendingClick: Sendable, Equatable {
        public let generation: UInt64
        public let eventNumber: Int64
        public let buttonNumber: Int64
        public let target: TargetButtonHit
        public let armedAt: ContinuousClock.Instant
    }

    public struct HideRequest: Sendable, Equatable {
        public let generation: UInt64
        public let pid: pid_t
        public let windowID: CGWindowID
        public let button: TrafficLightButton
        public let buttonCenter: CGPoint
        public let windowFrame: CGRect
        public let snapshotGeneration: UInt64
        public let activationGeneration: UInt64
        public let requestedAt: ContinuousClock.Instant
    }

    public enum MouseUpOutcome: Sendable, Equatable {
        case passThrough
        case swallowNoHide
        case swallowAndHide(HideRequest)
    }

    public struct WindowSnapshot: Sendable, Equatable {
        public let pid: pid_t
        public let windowTitle: String
        public let isMinimized: Bool
        public let childCount: Int
        public let windowFrame: CGRect
        public let closeButtonFrame: CGRect?
        public let minimizeButtonFrame: CGRect?
        public let windowID: CGWindowID?
        public let generation: UInt64

        public init(
            pid: pid_t,
            windowTitle: String,
            isMinimized: Bool,
            childCount: Int,
            windowFrame: CGRect,
            closeButtonFrame: CGRect?,
            minimizeButtonFrame: CGRect?,
            windowID: CGWindowID? = nil,
            generation: UInt64 = 0
        ) {
            self.pid = pid
            self.windowTitle = windowTitle
            self.isMinimized = isMinimized
            self.childCount = childCount
            self.windowFrame = windowFrame
            self.closeButtonFrame = closeButtonFrame
            self.minimizeButtonFrame = minimizeButtonFrame
            self.windowID = windowID
            self.generation = generation
        }

        public var topLeftStrip: CGRect {
            TrafficLightLogic.topLeftStrip(for: windowFrame)
        }

        public func matchedButton(
            clickPoint: CGPoint,
            optionKeyHeld: Bool
        ) -> (button: TrafficLightButton, hitRect: CGRect)? {
            if optionKeyHeld {
                return nil
            }
            guard windowTitle == "企业微信",
                  !isMinimized,
                  childCount > 3 else {
                return nil
            }
            guard topLeftStrip.contains(clickPoint) else {
                return nil
            }
            if let closeFrame = closeButtonFrame {
                let hit = closeFrame.insetBy(dx: -2, dy: -2)
                if hit.contains(clickPoint) {
                    return (.close, hit)
                }
            }
            if let minFrame = minimizeButtonFrame {
                let hit = minFrame.insetBy(dx: -2, dy: -2)
                if hit.contains(clickPoint) {
                    return (.minimize, hit)
                }
            }
            return nil
        }

        public func shouldIntercept(clickPoint: CGPoint, optionKeyHeld: Bool) -> Bool {
            matchedButton(clickPoint: clickPoint, optionKeyHeld: optionKeyHeld) != nil
        }
    }

    public struct ScreenWindowEntry: Sendable, Equatable {
        public let ownerPID: pid_t
        public let layer: Int
        public let alpha: Double
        public let bounds: CGRect
        public let windowID: CGWindowID?
        public let title: String?

        public init(
            ownerPID: pid_t,
            layer: Int,
            alpha: Double,
            bounds: CGRect,
            windowID: CGWindowID? = nil,
            title: String? = nil
        ) {
            self.ownerPID = ownerPID
            self.layer = layer
            self.alpha = alpha
            self.bounds = bounds
            self.windowID = windowID
            self.title = title
        }
    }

    public static func topLeftStrip(for windowFrame: CGRect) -> CGRect {
        CGRect(
            x: windowFrame.minX - 4,
            y: windowFrame.minY - 4,
            width: 100,
            height: 46
        )
    }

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
        WindowSnapshot(
            pid: 0,
            windowTitle: windowTitle,
            isMinimized: isMinimized,
            childCount: childCount,
            windowFrame: windowFrame,
            closeButtonFrame: closeButtonFrame,
            minimizeButtonFrame: minimizeButtonFrame
        ).shouldIntercept(clickPoint: clickPoint, optionKeyHeld: optionKeyHeld)
    }

    public static func boundsMatch(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 2.0) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    public static func snapshotMatchesTarget(
        _ snapshot: WindowSnapshot,
        pid: pid_t,
        windowID: CGWindowID,
        windowFrame: CGRect,
        tolerance: CGFloat = 2.0
    ) -> Bool {
        guard snapshot.pid == pid,
              snapshot.windowTitle == "企业微信",
              !snapshot.isMinimized,
              snapshot.childCount > 3,
              snapshot.windowID == windowID else {
            return false
        }
        return boundsMatch(snapshot.windowFrame, windowFrame, tolerance: tolerance)
    }

    public static func resolveUniqueMainWindowID(
        windows: [ScreenWindowEntry],
        expectedPID: pid_t,
        expectedFrame: CGRect,
        expectedTitle: String = "企业微信",
        tolerance: CGFloat = 2.0
    ) -> CGWindowID? {
        let matching = windows.filter { win in
            win.ownerPID == expectedPID
                && win.layer == 0
                && win.alpha > 0.01
                && boundsMatch(win.bounds, expectedFrame, tolerance: tolerance)
        }
        guard matching.count == 1, let only = matching.first, let id = only.windowID else {
            return nil
        }
        if let title = only.title, !title.isEmpty, title != expectedTitle {
            return nil
        }
        return id
    }

    public static func isMainWindowCandidate(
        title: String,
        subrole: String,
        isMinimized: Bool,
        isModal: Bool,
        hasMinimizeButton: Bool
    ) -> Bool {
        guard title == "企业微信", !isMinimized, !isModal else {
            return false
        }
        if subrole.isEmpty || subrole == "AXStandardWindow" {
            return true
        }
        if subrole == "AXDialog" {
            return hasMinimizeButton
        }
        return false
    }

    public static func isNonBlockingOverlay(
        _ win: ScreenWindowEntry,
        expectedPID: pid_t,
        selfPID: pid_t? = nil,
        displayBounds: [CGRect] = [],
        tolerance: CGFloat = 2.0
    ) -> Bool {
        if win.alpha <= 0.01 || win.layer < 0 || win.layer >= 20 {
            return true
        }
        // Full-display untitled floating overlays (layer 1..19, e.g. corporate screen
        // watermarks such as YunshuAgent at layer 7) are click-through and sit above all
        // normal windows. Real apps and native fullscreen windows live on layer 0; floating
        // interactive panels either belong to selfPID, have a title, or are smaller than a display.
        if win.layer > 0,
           win.ownerPID != expectedPID,
           win.ownerPID != selfPID,
           (win.title == nil || win.title?.isEmpty == true),
           !displayBounds.isEmpty,
           displayBounds.contains(where: { display in
               !display.isEmpty && win.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(display)
           }) {
            return true
        }
        return false
    }

    public static func topmostWindowMatchesMainFrame(
        windows: [ScreenWindowEntry],
        clickPoint: CGPoint,
        expectedPID: pid_t,
        expectedFrame: CGRect,
        expectedWindowID: CGWindowID? = nil,
        expectedTitle: String = "企业微信",
        requireUniqueWindowID: Bool = false,
        selfPID: pid_t? = nil,
        displayBounds: [CGRect] = [],
        tolerance: CGFloat = 2.0
    ) -> Bool {
        if requireUniqueWindowID && expectedWindowID == nil {
            return false
        }
        var topmost: ScreenWindowEntry?
        for win in windows {
            if isNonBlockingOverlay(
                win,
                expectedPID: expectedPID,
                selfPID: selfPID,
                displayBounds: displayBounds,
                tolerance: tolerance
            ) {
                continue
            }
            if win.bounds.contains(clickPoint) {
                topmost = win
                break
            }
        }
        guard let top = topmost,
              top.ownerPID == expectedPID,
              top.layer == 0,
              boundsMatch(top.bounds, expectedFrame, tolerance: tolerance) else {
            return false
        }
        if let title = top.title, !title.isEmpty, title != expectedTitle {
            return false
        }
        if let expectedWindowID {
            guard let actualID = top.windowID, actualID == expectedWindowID else {
                return false
            }
            return true
        }
        let overlappingMatches = windows.filter { win in
            win.alpha > 0.01
                && win.layer == 0
                && win.ownerPID == expectedPID
                && win.bounds.contains(clickPoint)
                && boundsMatch(win.bounds, expectedFrame, tolerance: tolerance)
        }
        return overlappingMatches.count == 1
    }

    public struct ClickStateMachine: Sendable {
        public let pendingTimeout: Duration
        public let hideValidityWindow: Duration
        public private(set) var generation: UInt64 = 0
        public private(set) var pendingClick: PendingClick?
        public private(set) var pendingHide: HideRequest?

        public var hasPendingClick: Bool { pendingClick != nil }
        public var hasPendingHide: Bool { pendingHide != nil }
        public var hasActiveState: Bool { pendingClick != nil || pendingHide != nil }

        public init(
            pendingTimeout: Duration = .milliseconds(350),
            hideValidityWindow: Duration = .milliseconds(300)
        ) {
            self.pendingTimeout = pendingTimeout
            self.hideValidityWindow = hideValidityWindow
        }

        @discardableResult
        public mutating func invalidate(reason: ClickInvalidationReason) -> Bool {
            let hadState = hasActiveState
            pendingClick = nil
            pendingHide = nil
            generation &+= 1
            return hadState
        }

        @discardableResult
        public mutating func beginMouseDown(now: ContinuousClock.Instant = .now) -> (generation: UInt64, cancelledState: Bool) {
            let cancelled = invalidate(reason: .newMouseDown)
            return (generation, cancelled)
        }

        public mutating func armPendingClick(
            expectedGeneration: UInt64,
            eventNumber: Int64,
            buttonNumber: Int64,
            target: TargetButtonHit,
            now: ContinuousClock.Instant = .now
        ) -> PendingClick? {
            guard generation == expectedGeneration, buttonNumber == 0 else {
                return nil
            }
            generation &+= 1
            let pending = PendingClick(
                generation: generation,
                eventNumber: eventNumber,
                buttonNumber: buttonNumber,
                target: target,
                armedAt: now
            )
            pendingClick = pending
            pendingHide = nil
            return pending
        }

        @discardableResult
        public mutating func handleMouseDragged(
            eventNumber: Int64,
            buttonNumber: Int64,
            location: CGPoint,
            now: ContinuousClock.Instant = .now
        ) -> Bool {
            guard let pending = pendingClick else { return false }
            if now - pending.armedAt >= pendingTimeout {
                invalidate(reason: .timeout)
                return true
            }
            if eventNumber != pending.eventNumber || buttonNumber != pending.buttonNumber {
                invalidate(reason: .otherInput)
                return true
            }
            if !pending.target.hitRect.contains(location) {
                invalidate(reason: .draggedOut)
                return true
            }
            return false
        }

        public mutating func handleMouseUp(
            eventNumber: Int64,
            buttonNumber: Int64,
            location: CGPoint,
            optionKeyHeld: Bool,
            frontmostPID: pid_t?,
            activationGeneration: UInt64,
            activeSnapshot: WindowSnapshot?,
            tolerance: CGFloat = 2.0,
            now: ContinuousClock.Instant = .now
        ) -> MouseUpOutcome {
            guard let pending = pendingClick else {
                return .passThrough
            }
            if now - pending.armedAt >= pendingTimeout {
                invalidate(reason: .timeout)
                return .passThrough
            }
            // Pair strictly by CGEvent mouseEventNumber and mouseEventButtonNumber.
            // Never swallow an unmatched mouseUp.
            guard eventNumber == pending.eventNumber,
                  buttonNumber == pending.buttonNumber else {
                return .passThrough
            }

            pendingClick = nil
            generation &+= 1

            guard frontmostPID == pending.target.pid,
                  activationGeneration == pending.target.activationGeneration,
                  let snap = activeSnapshot,
                  TrafficLightLogic.snapshotMatchesTarget(
                      snap,
                      pid: pending.target.pid,
                      windowID: pending.target.windowID,
                      windowFrame: pending.target.windowFrame,
                      tolerance: tolerance
                  ) else {
                pendingHide = nil
                return .passThrough
            }

            guard !optionKeyHeld,
                  pending.target.hitRect.contains(location) else {
                pendingHide = nil
                return .swallowNoHide
            }

            let request = HideRequest(
                generation: generation,
                pid: pending.target.pid,
                windowID: pending.target.windowID,
                button: pending.target.button,
                buttonCenter: CGPoint(x: pending.target.hitRect.midX, y: pending.target.hitRect.midY),
                windowFrame: pending.target.windowFrame,
                snapshotGeneration: snap.generation,
                activationGeneration: activationGeneration,
                requestedAt: now
            )
            pendingHide = request
            return .swallowAndHide(request)
        }

        @discardableResult
        public mutating func expirePendingClick(generation expectedGen: UInt64) -> Bool {
            guard let pending = pendingClick, pending.generation == expectedGen else {
                return false
            }
            invalidate(reason: .timeout)
            return true
        }

        public mutating func consumeHideRequest(
            _ request: HideRequest,
            shouldStop: Bool,
            frontmostPID: pid_t?,
            activationGeneration: UInt64,
            activeSnapshot: WindowSnapshot?,
            tolerance: CGFloat = 2.0,
            now: ContinuousClock.Instant = .now
        ) -> Bool {
            guard let current = pendingHide, current == request else {
                return false
            }
            pendingHide = nil
            generation &+= 1
            guard !shouldStop,
                  now - current.requestedAt < hideValidityWindow,
                  frontmostPID == current.pid,
                  activationGeneration == current.activationGeneration,
                  let snap = activeSnapshot,
                  TrafficLightLogic.snapshotMatchesTarget(
                      snap,
                      pid: current.pid,
                      windowID: current.windowID,
                      windowFrame: current.windowFrame,
                      tolerance: tolerance
                  ) else {
                return false
            }
            return true
        }

        @discardableResult
        public mutating func handleSnapshotUpdated(
            _ newSnapshot: WindowSnapshot?,
            tolerance: CGFloat = 2.0
        ) -> Bool {
            if let pending = pendingClick {
                guard let snap = newSnapshot,
                      TrafficLightLogic.snapshotMatchesTarget(
                          snap,
                          pid: pending.target.pid,
                          windowID: pending.target.windowID,
                          windowFrame: pending.target.windowFrame,
                          tolerance: tolerance
                      ) else {
                    return invalidate(reason: .windowChanged)
                }
            }
            if let hide = pendingHide {
                guard let snap = newSnapshot,
                      TrafficLightLogic.snapshotMatchesTarget(
                          snap,
                          pid: hide.pid,
                          windowID: hide.windowID,
                          windowFrame: hide.windowFrame,
                          tolerance: tolerance
                      ) else {
                    return invalidate(reason: .windowChanged)
                }
            }
            return false
        }
    }

    public static func topmostAppWindowBounds(
        windows: [ScreenWindowEntry],
        clickPoint: CGPoint,
        ownerPID: pid_t,
        selfPID: pid_t? = nil,
        displayBounds: [CGRect] = [],
        tolerance: CGFloat = 2.0
    ) -> CGRect? {
        for win in windows {
            if isNonBlockingOverlay(
                win,
                expectedPID: ownerPID,
                selfPID: selfPID,
                displayBounds: displayBounds,
                tolerance: tolerance
            ) {
                continue
            }
            if win.bounds.contains(clickPoint) {
                return (win.ownerPID == ownerPID && win.layer == 0) ? win.bounds : nil
            }
        }
        return nil
    }

    public struct RefreshThrottle: Sendable {
        public let minRefreshInterval: Duration
        public let baseFailureCooldown: Duration
        public let maxFailureCooldown: Duration
        private var lastSuccess: ContinuousClock.Instant?
        private var lastFailure: ContinuousClock.Instant?
        private var consecutiveFailures: Int = 0

        public init(
            minRefreshInterval: Duration = .milliseconds(250),
            baseFailureCooldown: Duration = .seconds(1),
            maxFailureCooldown: Duration = .seconds(4)
        ) {
            self.minRefreshInterval = minRefreshInterval
            self.baseFailureCooldown = baseFailureCooldown
            self.maxFailureCooldown = maxFailureCooldown
        }

        public func shouldAllow(force: Bool = false, now: ContinuousClock.Instant = .now) -> Bool {
            if force {
                return true
            }
            if consecutiveFailures > 0, let lastFail = lastFailure {
                let factor = 1 << min(consecutiveFailures - 1, 4)
                let cooldown = min(maxFailureCooldown, baseFailureCooldown * factor)
                return now - lastFail >= cooldown
            }
            if let lastSuccess {
                return now - lastSuccess >= minRefreshInterval
            }
            return true
        }

        public mutating func recordResult(succeeded: Bool, now: ContinuousClock.Instant = .now) {
            if succeeded {
                lastSuccess = now
                lastFailure = nil
                consecutiveFailures = 0
            } else {
                lastFailure = now
                consecutiveFailures += 1
            }
        }

        public mutating func reset() {
            lastSuccess = nil
            lastFailure = nil
            consecutiveFailures = 0
        }
    }

    public struct TapTimeoutCircuitBreaker: Sendable {
        public let window: Duration
        public let maxTimeouts: Int
        public let cooldown: Duration
        private var recentTimeouts: [ContinuousClock.Instant] = []
        private var openUntil: ContinuousClock.Instant?

        public init(
            window: Duration = .seconds(10),
            maxTimeouts: Int = 3,
            cooldown: Duration = .seconds(15)
        ) {
            self.window = window
            self.maxTimeouts = maxTimeouts
            self.cooldown = cooldown
        }

        public func isOpen(now: ContinuousClock.Instant = .now) -> Bool {
            openUntil.map { now < $0 } ?? false
        }

        public mutating func recordTimeout(now: ContinuousClock.Instant = .now) -> Bool {
            if isOpen(now: now) {
                return false
            }
            let window = self.window
            recentTimeouts.removeAll { now - $0 > window }
            recentTimeouts.append(now)
            if recentTimeouts.count >= maxTimeouts {
                openUntil = now + cooldown
                recentTimeouts.removeAll()
                return false
            }
            return true
        }

        public mutating func reset() {
            recentTimeouts.removeAll()
            openUntil = nil
        }
    }
}
