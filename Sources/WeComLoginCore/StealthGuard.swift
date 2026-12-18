import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

public struct StealthReport: Equatable {
    public let weComActivatedEvents: Int
    public let weComShownEvents: Int
    public let windowCreatedEvents: Int
    public let suppressionsApplied: Int
    public let maxOnScreenWindowsDuringHidden: Int

    public var isStealthClean: Bool {
        weComActivatedEvents == 0 && maxOnScreenWindowsDuringHidden == 0
    }

    public init(
        weComActivatedEvents: Int,
        weComShownEvents: Int,
        windowCreatedEvents: Int,
        suppressionsApplied: Int,
        maxOnScreenWindowsDuringHidden: Int
    ) {
        self.weComActivatedEvents = weComActivatedEvents
        self.weComShownEvents = weComShownEvents
        self.windowCreatedEvents = windowCreatedEvents
        self.suppressionsApplied = suppressionsApplied
        self.maxOnScreenWindowsDuringHidden = maxOnScreenWindowsDuringHidden
    }
}

public final class StealthGuard {
    private let weComPID: pid_t
    private let axApp: AXUIElement
    private let targetFrontApp: NSRunningApplication?
    private let targetFocusedWindow: AXUIElement?
    private let restoreVisibilityOnStop: Bool
    private let wasHidden: Bool

    private let lock = NSLock()
    private var suppressActive = false
    private var stopped = false
    private var forceHideOnStop = false

    private var weComActivatedEvents = 0
    private var weComShownEvents = 0
    private var windowCreatedEvents = 0
    private var suppressionsApplied = 0
    private var maxOnScreenWindowsDuringHidden = 0

    private var observerThread: Thread?
    private var observerRunLoop: CFRunLoop?
    private var observerRef: AXObserver?
    private var samplerTimer: DispatchSourceTimer?
    private let readySemaphore = DispatchSemaphore(value: 0)
    private let doneSemaphore = DispatchSemaphore(value: 0)

    public init(
        weComPID: pid_t,
        previousFrontApp: NSRunningApplication?,
        restoreVisibilityOnStop: Bool = true
    ) {
        self.weComPID = weComPID
        self.axApp = AXUIElementCreateApplication(weComPID)
        let resolvedTarget = Self.resolveNonWeComFrontApp(weComPID: weComPID, preferred: previousFrontApp)
        self.targetFrontApp = resolvedTarget
        if let target = resolvedTarget {
            let targetAx = AXUIElementCreateApplication(target.processIdentifier)
            if let focusedWin = AXHelper.attribute(targetAx, kAXFocusedWindowAttribute),
               CFGetTypeID(focusedWin) == AXUIElementGetTypeID() {
                self.targetFocusedWindow = (focusedWin as! AXUIElement)
            } else {
                self.targetFocusedWindow = nil
            }
        } else {
            self.targetFocusedWindow = nil
        }
        self.restoreVisibilityOnStop = restoreVisibilityOnStop
        self.wasHidden = NSRunningApplication(processIdentifier: weComPID)?.isHidden ?? false
    }

    deinit {
        _ = stop()
    }

    public func start() {
        lock.lock()
        suppressActive = true
        stopped = false
        lock.unlock()

        hideWeComImmediate()
        startObserverThread()
        startSamplerTimer()
    }

    public func temporarilyUnhideForSend() {
        lock.lock()
        suppressActive = false
        lock.unlock()
        _ = AXHelper.setAttribute(kAXHiddenAttribute, value: kCFBooleanFalse, on: axApp)
    }

    public func resumeHiding() {
        lock.lock()
        suppressActive = true
        lock.unlock()
        hideWeComImmediate()
    }

    public func forceKeepHiddenOnStop() {
        lock.lock()
        forceHideOnStop = true
        lock.unlock()
    }

    func waitUntilOffscreen() -> Bool {
        WeComDriver.waitUntil(timeout: 0.25, interval: 0.025) {
            Self.countOnScreenLayer0Windows(for: self.weComPID) == 0
        }
    }

    @discardableResult
    public func stop() -> StealthReport {
        lock.lock()
        if stopped {
            let report = makeReportLocked()
            lock.unlock()
            return report
        }
        stopped = true
        suppressActive = false
        let rl = observerRunLoop
        let hasThread = observerThread != nil
        let shouldForceHide = forceHideOnStop
        lock.unlock()

        samplerTimer?.cancel()
        samplerTimer = nil

        if let rl {
            CFRunLoopStop(rl)
        }
        if hasThread {
            _ = doneSemaphore.wait(timeout: .now() + 1.0)
        }

        if restoreVisibilityOnStop && !wasHidden && !shouldForceHide {
            usleep(120_000)
            _ = AXHelper.setAttribute(kAXHiddenAttribute, value: kCFBooleanFalse, on: axApp)
        } else {
            hideWeComImmediate()
            if NSRunningApplication(processIdentifier: weComPID)?.isHidden != true {
                usleep(40_000)
                hideWeComImmediate()
            }
        }

        lock.lock()
        let report = makeReportLocked()
        lock.unlock()
        return report
    }

    // MARK: - Private

    private static func resolveNonWeComFrontApp(
        weComPID: pid_t,
        preferred: NSRunningApplication?
    ) -> NSRunningApplication? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let preferred,
           preferred.processIdentifier != weComPID,
           preferred.processIdentifier != selfPID {
            return preferred
        }

        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            let layer = info[kCGWindowLayer as String] as? Int ?? -1
            let ownerPID = info[kCGWindowOwnerPID as String] as? Int32 ?? 0
            if layer == 0 && ownerPID > 0 && ownerPID != weComPID && ownerPID != selfPID {
                if let app = NSRunningApplication(processIdentifier: ownerPID) {
                    return app
                }
            }
        }
        return nil
    }

    private func makeReportLocked() -> StealthReport {
        StealthReport(
            weComActivatedEvents: weComActivatedEvents,
            weComShownEvents: weComShownEvents,
            windowCreatedEvents: windowCreatedEvents,
            suppressionsApplied: suppressionsApplied,
            maxOnScreenWindowsDuringHidden: maxOnScreenWindowsDuringHidden
        )
    }

    private func hideWeComImmediate() {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == weComPID,
           let target = targetFrontApp {
            let targetAx = AXUIElementCreateApplication(target.processIdentifier)
            if let focusedWin = targetFocusedWindow {
                _ = AXHelper.setAttribute(kAXMainAttribute, value: kCFBooleanTrue, on: focusedWin)
                _ = AXHelper.setAttribute(kAXFocusedAttribute, value: kCFBooleanTrue, on: focusedWin)
                _ = AXUIElementPerformAction(focusedWin, kAXRaiseAction as CFString)
                _ = AXHelper.setAttribute(kAXFrontmostAttribute, value: kCFBooleanTrue, on: targetAx)
            } else {
                _ = AXHelper.setAttribute(kAXFrontmostAttribute, value: kCFBooleanTrue, on: targetAx)
                _ = target.activate()
            }
        }
        _ = AXHelper.setAttribute(kAXHiddenAttribute, value: kCFBooleanTrue, on: axApp)
        NSRunningApplication(processIdentifier: weComPID)?.hide()
    }

    private func suppressIfNeeded() {
        lock.lock()
        let active = suppressActive && !stopped
        if active {
            suppressionsApplied += 1
        }
        lock.unlock()

        guard active else { return }
        hideWeComImmediate()
    }

    private func handleObserverNotification(_ notification: String) {
        lock.lock()
        switch notification {
        case kAXApplicationActivatedNotification:
            weComActivatedEvents += 1
        case kAXApplicationShownNotification:
            weComShownEvents += 1
        case kAXWindowCreatedNotification:
            windowCreatedEvents += 1
        default:
            break
        }
        let active = suppressActive && !stopped
        lock.unlock()

        if active {
            suppressIfNeeded()
        }
    }

    private func startObserverThread() {
        let thread = Thread { [weak self] in
            guard let self else { return }
            let rl = CFRunLoopGetCurrent()
            self.lock.lock()
            self.observerRunLoop = rl
            self.lock.unlock()

            var obs: AXObserver?
            let callback: AXObserverCallback = { _, _, notification, refcon in
                guard let refcon else { return }
                let guardObj = Unmanaged<StealthGuard>.fromOpaque(refcon).takeUnretainedValue()
                guardObj.handleObserverNotification(notification as String)
            }

            let err = AXObserverCreate(self.weComPID, callback, &obs)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            let notifications = [
                kAXWindowCreatedNotification,
                kAXWindowDeminiaturizedNotification,
                kAXApplicationShownNotification,
                kAXApplicationActivatedNotification,
                kAXMainWindowChangedNotification,
                kAXFocusedWindowChangedNotification
            ]

            if err == .success, let obs {
                self.lock.lock()
                self.observerRef = obs
                self.lock.unlock()
                for n in notifications {
                    AXObserverAddNotification(obs, self.axApp, n as CFString, refcon)
                }
                CFRunLoopAddSource(rl, AXObserverGetRunLoopSource(obs), .defaultMode)
            }

            self.readySemaphore.signal()
            CFRunLoopRun()

            if let obs {
                for n in notifications {
                    AXObserverRemoveNotification(obs, self.axApp, n as CFString)
                }
                CFRunLoopRemoveSource(rl, AXObserverGetRunLoopSource(obs), .defaultMode)
            }
            self.doneSemaphore.signal()
        }
        thread.name = "WeComStealthObserver"
        observerThread = thread
        thread.start()
        _ = readySemaphore.wait(timeout: .now() + 0.5)
    }

    private func startSamplerTimer() {
        let queue = DispatchQueue(label: "com.local.WeComLoginHelper.stealthSampler", qos: .userInteractive)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(30), repeating: .milliseconds(30))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let active = self.suppressActive && !self.stopped
            self.lock.unlock()
            guard active else { return }

            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let onScreenCount = Self.countOnScreenLayer0Windows(for: self.weComPID)

            self.lock.lock()
            if frontPID == self.weComPID {
                self.weComActivatedEvents += 1
            }
            if onScreenCount > self.maxOnScreenWindowsDuringHidden {
                self.maxOnScreenWindowsDuringHidden = onScreenCount
            }
            self.lock.unlock()

            if frontPID == self.weComPID || onScreenCount > 0 {
                self.suppressIfNeeded()
            }
        }
        samplerTimer = timer
        timer.resume()
    }

    private static func countOnScreenLayer0Windows(for pid: pid_t) -> Int {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return 0
        }
        var count = 0
        for info in list {
            let ownerPID = info[kCGWindowOwnerPID as String] as? Int32 ?? 0
            let layer = info[kCGWindowLayer as String] as? Int ?? -1
            if ownerPID == pid && layer == 0 {
                count += 1
            }
        }
        return count
    }
}
