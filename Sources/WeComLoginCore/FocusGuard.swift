import AppKit
import CoreGraphics
import Foundation

public struct EnvironmentSnapshot: Equatable {
    public let frontmostBundleID: String?
    public let frontmostPID: pid_t?
    public let mouseLocation: CGPoint?
    public let pasteboardChangeCount: Int

    public init(
        frontmostBundleID: String?,
        frontmostPID: pid_t?,
        mouseLocation: CGPoint?,
        pasteboardChangeCount: Int
    ) {
        self.frontmostBundleID = frontmostBundleID
        self.frontmostPID = frontmostPID
        self.mouseLocation = mouseLocation
        self.pasteboardChangeCount = pasteboardChangeCount
    }
}

public struct FocusGuardDiff: Equatable {
    public let focusChanged: Bool
    public let mouseMovedDistance: CGFloat
    public let pasteboardChanged: Bool
    public let isClean: Bool
    public let spaceChangeCount: Int?

    public init(
        focusChanged: Bool,
        mouseMovedDistance: CGFloat,
        pasteboardChanged: Bool,
        isClean: Bool,
        spaceChangeCount: Int? = nil
    ) {
        self.focusChanged = focusChanged
        self.mouseMovedDistance = mouseMovedDistance
        self.pasteboardChanged = pasteboardChanged
        self.isClean = isClean
        self.spaceChangeCount = spaceChangeCount
    }
}

package final class SpaceChangeObserver {
    private let notificationCenter: NotificationCenter
    private let lock = NSLock()
    private var token: NSObjectProtocol?
    private var count = 0

    package init(notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.notificationCenter = notificationCenter
        lock.lock()
        token = notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            if self.token != nil { self.count += 1 }
            self.lock.unlock()
        }
        lock.unlock()
    }

    @discardableResult
    package func stop() -> Int {
        let tokenToRemove: NSObjectProtocol?
        let recorded: Int
        lock.lock()
        tokenToRemove = token
        token = nil
        recorded = count
        lock.unlock()
        if let tokenToRemove {
            notificationCenter.removeObserver(tokenToRemove)
        }
        return recorded
    }

    deinit {
        stop()
    }
}

public enum FocusGuard {
    public static func capture() -> EnvironmentSnapshot {
        let front = NSWorkspace.shared.frontmostApplication
        let mouse = CGEvent(source: nil)?.location
        let pbCount = NSPasteboard.general.changeCount
        return EnvironmentSnapshot(
            frontmostBundleID: front?.bundleIdentifier,
            frontmostPID: front?.processIdentifier,
            mouseLocation: mouse,
            pasteboardChangeCount: pbCount
        )
    }

    public static func compare(
        before: EnvironmentSnapshot,
        after: EnvironmentSnapshot,
        mouseTolerance: CGFloat = 1.0,
        spaceChangeCount: Int? = nil
    ) -> FocusGuardDiff {
        let focusChanged = before.frontmostBundleID != after.frontmostBundleID
            || before.frontmostPID != after.frontmostPID

        let distance: CGFloat
        if let p1 = before.mouseLocation, let p2 = after.mouseLocation {
            distance = hypot(p2.x - p1.x, p2.y - p1.y)
        } else {
            distance = 0
        }

        let pasteboardChanged = before.pasteboardChangeCount != after.pasteboardChangeCount
        let spaceChanged = (spaceChangeCount ?? 0) != 0
        let isClean = !focusChanged && distance <= mouseTolerance && !pasteboardChanged && !spaceChanged
        return FocusGuardDiff(
            focusChanged: focusChanged,
            mouseMovedDistance: distance,
            pasteboardChanged: pasteboardChanged,
            isClean: isClean,
            spaceChangeCount: spaceChangeCount
        )
    }
}
