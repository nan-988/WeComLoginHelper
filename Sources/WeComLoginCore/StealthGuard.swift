import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import OSLog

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

// A new visible window after a clear sample starts a fresh hide cycle.
package struct WindowHideCycle {
    private var firstRequest: ContinuousClock.Instant?
    fileprivate private(set) var retriedAt: ContinuousClock.Instant?
    private var triedMenu = false
    fileprivate var retried: Bool { retriedAt != nil }

    package init() {}

    package mutating func request(visible: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        guard visible else {
            firstRequest = nil
            retriedAt = nil
            return false
        }
        guard let firstRequest else {
            self.firstRequest = now
            return true
        }
        guard !retried, now - firstRequest >= .milliseconds(300) else { return false }
        retriedAt = now
        return true
    }

    package mutating func requestMenuRecovery(
        windows: [CGSize?]?, deadline: ContinuousClock.Instant, now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard !triedMenu, let retriedAt, now - retriedAt >= .milliseconds(250), now < deadline,
              let windows, !windows.isEmpty, !windows.contains(nil) else { return false }
        triedMenu = true
        return true
    }
}

public final class StealthGuard {
    private let weComPID: pid_t
    private let axApp: AXUIElement
    private let restoreVisibilityOnStop: Bool
    private let observeOnly: Bool
    private let wasHidden: Bool
    private let originalFrontPID: pid_t?

    private let lock = NSLock()
    // Serialize the observer, timer and pre-send checks without holding the state lock across AX calls.
    private let hideLock = NSLock()
    private var cycle = WindowHideCycle()
    private var targetChange: UserTakeoverReason?
    private var lastHideResult: Int32?
    private var lastAppKitResult = "none"
    private var awaitingRestore = false
    private var recoveringWindow = false
    private var requestedMenuHide = false
    private var suppressActive = false
    private var stopped = true
    private var forceHideOnStop = false

    private var weComActivatedEvents = 0
    private var weComShownEvents = 0
    private var windowCreatedEvents = 0
    private var createdAfterLink: [AXUIElement]?
    private var suppressionsApplied = 0
    private var maxOnScreenWindowsDuringHidden = 0

    private var observerThread: Thread?
    private var observerRunLoop: CFRunLoop?
    private var observerRef: AXObserver?
    private var samplerTimer: DispatchSourceTimer?
    private let readySemaphore = DispatchSemaphore(value: 0)
    private let doneSemaphore = DispatchSemaphore(value: 0)

    public var isHidingEnabled: Bool { !observeOnly }

    public var hasUserTakenOver: Bool { userTakeoverReason != nil }

    public var userTakeoverReason: UserTakeoverReason? {
        lock.withLock { targetChange }
    }

    public init(
        weComPID: pid_t,
        previousFrontApp: NSRunningApplication?,
        restoreVisibilityOnStop: Bool = true,
        observeOnly: Bool = false
    ) {
        self.weComPID = weComPID
        self.originalFrontPID = previousFrontApp?.processIdentifier
        self.axApp = AXUIElementCreateApplication(weComPID)
        AXHelper.setMessagingTimeout(0.5, on: self.axApp)
        self.observeOnly = observeOnly
        self.restoreVisibilityOnStop = restoreVisibilityOnStop && !self.observeOnly
        self.wasHidden = (AXHelper.attribute(axApp, kAXHiddenAttribute) as? Bool)
            ?? NSRunningApplication(processIdentifier: weComPID)?.isHidden ?? false
    }

    deinit {
        _ = stop()
    }

    public func start() {
        start(deferringHideFor: nil)
    }

    func start(deferringHideFor window: AXUIElement?) {
        lock.lock()
        awaitingRestore = window != nil
        suppressActive = !observeOnly && targetChange == nil && !awaitingRestore
        stopped = false
        lock.unlock()

        if !observeOnly && window == nil {
            _ = checkVisibility(ensureHidden: true)
        }
        startObserverThread()
        startSamplerTimer()
    }

    package static func focusTarget<Window>(
        windows: [Window], isChat: (Window) -> Bool, isModal: (Window) -> Bool
    ) -> Window? {
        let chats = windows.filter(isChat)
        guard chats.count == 1, !windows.contains(where: isModal) else { return nil }
        return chats[0]
    }

    private func chatWindow(in windows: [AXUIElement]) -> AXUIElement? {
        Self.focusTarget(windows: windows, isChat: {
            AXHelper.stringAttribute($0, kAXTitleAttribute) == "企业微信" &&
                AXHelper.attribute($0, kAXMinimizedAttribute) as? Bool == false
        }, isModal: { AXHelper.attribute($0, kAXModalAttribute) as? Bool != false })
    }

    func unfocusedChatWindow(in windows: [AXUIElement]) -> AXUIElement? {
        guard !observeOnly, !wasHidden, let window = chatWindow(in: windows),
              !WeComDriver.isMainAndFocused(window, in: axApp) else { return nil }
        return window
    }

    func focusThenHide(_ window: AXUIElement) {
        prepareFocus(window)
        resumeHiding()
    }

    package enum WindowRecovery {
        case raiseChat, activate
    }

    enum ChatPreparationResult {
        case ready
        case focusUnavailable
        case visibilityUnconfirmed
    }

    package static func windowRecovery(
        offscreen: Bool, hidden: Bool?, hideRequests: Int, pictureFocused: Bool, chatFocused: Bool = true
    ) -> WindowRecovery? {
        if offscreen && hidden == true && (pictureFocused || !chatFocused) { return .raiseChat }
        if !offscreen && hidden == false && hideRequests >= 3 { return .activate }
        return nil
    }

    private func isFocusedPicture(_ window: AXUIElement) -> Bool {
        guard WeComDriver.isMainAndFocused(window, in: axApp),
              AXHelper.stringAttribute(window, kAXTitleAttribute).isEmpty,
              let frame = AXHelper.frame(of: window) else { return false }
        let children = AXHelper.children(of: window)
        return children.contains { AXHelper.stringAttribute($0, kAXRoleAttribute) == kAXImageRole } &&
            children.contains {
                AXHelper.stringAttribute($0, kAXRoleAttribute) == kAXStaticTextRole &&
                    (AXHelper.frame(of: $0)?.maxY ?? .infinity) <= frame.minY + 32 &&
                    AXHelper.stringAttribute($0, kAXValueAttribute) == "图片"
            }
    }

    // Only the preparation phase may briefly surface WeCom. Never do this after selecting a chat.
    func prepareForChat(_ window: AXUIElement) -> ChatPreparationResult {
        let clear = waitUntilOffscreen(phase: "prepare", mainWindow: window)
        var chatFocused = WeComDriver.isMainAndFocused(window, in: axApp)
        if clear && chatFocused { return .ready }
        if clear && !chatFocused && axHidden == false {
            _ = WeComDriver.waitUntil(timeout: 0.35, interval: 0.02) {
                self.axHidden == true || WeComDriver.isMainAndFocused(window, in: self.axApp)
            }
            chatFocused = WeComDriver.isMainAndFocused(window, in: axApp)
            if chatFocused { return .ready }
        }
        let currentHidden = axHidden
        let windows = WeComDriver.listWindows(for: weComPID)
        let pictureFocused = clear && windows.contains { $0 != window && isFocusedPicture($0) }
        let requests = lock.withLock { requestedMenuHide ? suppressionsApplied : 0 }
        guard let action = Self.windowRecovery(offscreen: clear, hidden: currentHidden,
                                               hideRequests: requests, pictureFocused: pictureFocused,
                                               chatFocused: chatFocused) else {
            if clear && !chatFocused {
                let hiddenText = currentHidden.map(String.init) ?? "unknown"
                let detail = "phase=prepare skipRecovery=policy clear=\(clear) hidden=\(hiddenText) focused=\(chatFocused) winCount=\(windows.count)"
                Logger(subsystem: "com.local.WeComLoginHelper", category: "WindowVisibility").notice("\(detail, privacy: .public)")
            }
            return clear ? .ready : .visibilityUnconfirmed
        }
        guard !observeOnly, chatWindow(in: windows) == window,
              let app = NSRunningApplication(processIdentifier: weComPID),
              app.bundleIdentifier == WeComInspector.weComBundleID, !app.isTerminated else {
            let hiddenText = currentHidden.map(String.init) ?? "unknown"
            let detail = "phase=prepare skipRecovery=windowGuard hidden=\(hiddenText) focused=\(chatFocused) winCount=\(windows.count)"
            Logger(subsystem: "com.local.WeComLoginHelper", category: "WindowVisibility").notice("\(detail, privacy: .public)")
            return .visibilityUnconfirmed
        }
        func visible() -> [CGSize?]? {
            let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
            return Self.visibleWindows(in: list, for: weComPID)
        }
        guard let current = visible(), current.isEmpty == clear, !current.contains(nil) else { return .visibilityUnconfirmed }
        // Pause the sampler until the requested show and hide have settled.
        hideLock.withLock { lock.withLock { recoveringWindow = true } }
        defer { lock.withLock { recoveringWindow = false } }
        guard chatWindow(in: WeComDriver.listWindows(for: weComPID)) == window else { return .visibilityUnconfirmed }
        let previous = NSWorkspace.shared.frontmostApplication
        switch action {
        case .raiseChat:
            if axHidden == true {
                _ = AXHelper.setAttribute(kAXHiddenAttribute, value: kCFBooleanFalse, on: axApp)
                _ = WeComDriver.waitUntil(timeout: 0.25, interval: 0.015) { self.axHidden == false }
            }
            _ = AXHelper.setAttribute(kAXMainAttribute, value: kCFBooleanTrue, on: window)
            _ = AXHelper.setAttribute(kAXFocusedAttribute, value: kCFBooleanTrue, on: window)
            if !WeComDriver.isMainAndFocused(window, in: axApp) {
                _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            }
        case .activate:
            if !app.isActive { _ = app.activate(options: []) }
        }
        _ = WeComDriver.waitUntil(timeout: 0.35, interval: 0.015) {
            let shown = action == .activate ? app.isActive : self.axHidden == false
            return shown && WeComDriver.isMainAndFocused(window, in: self.axApp)
        }
        guard !app.isTerminated else { return .visibilityUnconfirmed }
        lock.withLock { suppressionsApplied += 1 }
        let hideErr = AXHelper.setAttribute(kAXHiddenAttribute, value: kCFBooleanTrue, on: axApp)
        if hideErr != .success {
            _ = app.hide()
        }
        let restored = WeComDriver.waitUntil(timeout: 0.65, interval: 0.025) {
            self.axHidden == true && visible()?.isEmpty == true && WeComDriver.isMainAndFocused(window, in: self.axApp)
        }
        if app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == weComPID,
           let previous, previous.processIdentifier == originalFrontPID, previous.processIdentifier != weComPID {
            _ = previous.activate(options: [])
        }
        let hiddenOK = self.axHidden == true && visible()?.isEmpty == true
        let focusedOK = WeComDriver.isMainAndFocused(window, in: self.axApp)
        let detail = "phase=prepare recovery=\(action) hidden=\(hiddenOK) focused=\(focusedOK) restored=\(restored)"
        Logger(subsystem: "com.local.WeComLoginHelper", category: "WindowVisibility").notice("\(detail, privacy: .public)")
        return restored ? .ready : (hiddenOK && !focusedOK ? .focusUnavailable : .visibilityUnconfirmed)
    }

    // AXMain can report success while the hidden picture viewer keeps keyboard focus.
    private func prepareFocus(_ window: AXUIElement, allowRaise: Bool = true) {
        guard !observeOnly, !WeComDriver.isMainAndFocused(window, in: axApp),
              let app = NSRunningApplication(processIdentifier: weComPID),
              app.bundleIdentifier == WeComInspector.weComBundleID, !app.isTerminated,
              chatWindow(in: WeComDriver.listWindows(for: weComPID)) == window,
              axHidden == false else { return }
        _ = AXHelper.setAttribute(kAXMainAttribute, value: kCFBooleanTrue, on: window)
        _ = AXHelper.setAttribute(kAXFocusedAttribute, value: kCFBooleanTrue, on: window)
        let quickWait: TimeInterval = allowRaise ? 0.08 : 0.03
        if !WeComDriver.waitUntil(timeout: quickWait, interval: 0.015, condition: {
            WeComDriver.isMainAndFocused(window, in: self.axApp)
        }), allowRaise {
            let previous = NSWorkspace.shared.frontmostApplication
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            _ = WeComDriver.waitUntil(timeout: 0.25, interval: 0.015) {
                WeComDriver.isMainAndFocused(window, in: self.axApp)
            }
            if app.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == weComPID,
               let previous, previous.processIdentifier == originalFrontPID, previous.processIdentifier != weComPID {
                _ = previous.activate(options: [])
            }
        }
    }

    // Restoring a Dock window after hiding its app can put it back onscreen with AXHidden still true.
    package static func restoreBeforeHiding(
        hiddenWhileSafelyMinimized: () -> Bool?, clearHidden: () -> Void,
        restore: () -> Bool, prepareFocus: () -> Void, hide: () -> Void
    ) -> Bool {
        guard let hidden = hiddenWhileSafelyMinimized() else { return false }
        if hidden {
            clearHidden()
            guard hiddenWhileSafelyMinimized() == false else { return false }
        }
        guard restore() else { return false }
        prepareFocus()
        hide()
        return true
    }

    func restoreMinimizedMainWindow(_ window: AXUIElement) -> Bool {
        guard !observeOnly, let app = NSRunningApplication(processIdentifier: weComPID),
              app.bundleIdentifier == WeComInspector.weComBundleID else { return false }
        func safeToRestore() -> Bool? {
            guard let hidden = axHidden,
                  AXHelper.attribute(axApp, kAXWindowsAttribute) as? [AXUIElement] == [window],
                  AXHelper.stringAttribute(window, kAXTitleAttribute) == "企业微信",
                  AXHelper.attribute(window, kAXMinimizedAttribute) as? Bool == true else { return nil }
            let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
            guard !app.isTerminated, Self.visibleWindows(in: list, for: weComPID)?.isEmpty == true else { return nil }
            return hidden
        }
        return Self.restoreBeforeHiding(
            hiddenWhileSafelyMinimized: safeToRestore,
            clearHidden: {
                _ = AXHelper.setAttribute(kAXHiddenAttribute, value: kCFBooleanFalse, on: axApp)
                _ = WeComDriver.waitUntil(timeout: 0.35, interval: 0.02) { self.axHidden == false }
            },
            restore: {
                _ = AXHelper.setAttribute(kAXMinimizedAttribute, value: kCFBooleanFalse, on: window)
                return WeComDriver.waitUntil(timeout: 1.5, interval: 0.025) {
                    AXHelper.attribute(window, kAXMinimizedAttribute) as? Bool == false
                }
            },
            prepareFocus: {
                if WeComDriver.listWindows(for: weComPID) == [window] {
                    prepareFocus(window, allowRaise: false)
                }
            },
            hide: {
                resumeHiding()
                _ = WeComDriver.waitUntil(timeout: 0.5, interval: 0.02) { self.axHidden == true }
            }
        )
    }

    public func markUserTakeover(_ reason: UserTakeoverReason) {
        guard reason.invalidatesTarget else { return }
        lock.withLock {
            if targetChange == nil { targetChange = reason }
            suppressActive = false
        }
    }

    public func temporarilyUnhideForSend() {
        lock.lock()
        suppressActive = false
        let allowed = !stopped && !observeOnly && targetChange == nil
        lock.unlock()
        guard allowed else { return }
        hideLock.lock()
        cycle = WindowHideCycle()
        _ = AXHelper.setAttribute(kAXHiddenAttribute, value: kCFBooleanFalse, on: axApp)
        hideLock.unlock()
    }

    public func resumeHiding() {
        lock.lock()
        guard !stopped && !observeOnly && targetChange == nil else {
            lock.unlock()
            return
        }
        awaitingRestore = false
        suppressActive = true
        lock.unlock()
        _ = checkVisibility(ensureHidden: true)
    }

    public func forceKeepHiddenOnStop() {
        guard !observeOnly else { return }
        lock.lock()
        forceHideOnStop = true
        lock.unlock()
    }

    private typealias VisibilitySample = (windows: [CGSize?], list: [[String: Any]])

    package static func shouldResetFalseHidden(
        offscreen: Bool, hidden: Bool?, front: Bool, menuTried: Bool, alreadyReset: Bool
    ) -> Bool {
        !offscreen && hidden == true && !front && menuTried && !alreadyReset
    }

    private func tryResetFalseHidden() -> Bool {
        guard canProceedWithHide(allowWhenStopped: false),
              let app = NSRunningApplication(processIdentifier: weComPID),
              app.bundleIdentifier == WeComInspector.weComBundleID,
              !app.isTerminated,
              !app.isActive,
              NSWorkspace.shared.frontmostApplication?.processIdentifier != weComPID else {
            return false
        }
        hideLock.lock()
        lock.withLock { recoveringWindow = true }
        defer {
            lock.withLock { recoveringWindow = false }
            hideLock.unlock()
        }
        guard axHidden == true, canProceedWithHide(allowWhenStopped: false) else { return false }

        // Toggle AXHidden off briefly without activating WeCom to break WindowServer's stale hidden state.
        _ = AXHelper.setAttribute(kAXHiddenAttribute, value: kCFBooleanFalse, on: axApp)
        _ = WeComDriver.waitUntil(timeout: 0.15, interval: 0.015) {
            self.axHidden == false || !self.canProceedWithHide(allowWhenStopped: false)
        }
        guard !app.isTerminated, canProceedWithHide(allowWhenStopped: false) else { return false }

        cycle = WindowHideCycle()
        let hideErr = AXHelper.setAttribute(kAXHiddenAttribute, value: kCFBooleanTrue, on: axApp)
        lastHideResult = hideErr.rawValue
        if hideErr != .success {
            let ok = app.hide()
            lastAppKitResult = String(ok)
        } else {
            lastAppKitResult = "none"
        }
        lock.withLock { suppressionsApplied += 1 }
        return true
    }

    func waitUntilOffscreen(phase: StaticString, mainWindow: AXUIElement?) -> Bool {
        guard !observeOnly else { return true }
        var deadline = ContinuousClock.now + .milliseconds(900)
        var sample: VisibilitySample?
        var recovery: String?
        var menuTriedAt: ContinuousClock.Instant?
        var didResetFalseHidden = false
        repeat {
            if hasUserTakenOver { return false }
            sample = checkVisibility()
            if hasUserTakenOver { return false }
            if sample?.windows.isEmpty == true {
                if recovery != nil || didResetFalseHidden {
                    let detail = "phase=\(phase) windows=clear menu=\(recovery ?? "none") resetHidden=\(didResetFalseHidden)"
                    Logger(subsystem: "com.local.WeComLoginHelper", category: "WindowVisibility").notice("\(detail, privacy: .public)")
                }
                return true
            }
            let now = ContinuousClock.now
            if now >= deadline { break }
            if recovery == nil, let sample, let result = tryMenuRecovery(windows: sample.windows, deadline: deadline) {
                recovery = result
                menuTriedAt = ContinuousClock.now
                continue // Always re-read the window list, even if AXPress returned success.
            }
            if let triedAt = menuTriedAt, now - triedAt >= .milliseconds(120) {
                let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == weComPID
                if Self.shouldResetFalseHidden(
                    offscreen: false,
                    hidden: axHidden,
                    front: isFront,
                    menuTried: true,
                    alreadyReset: didResetFalseHidden
                ) {
                    didResetFalseHidden = true
                    if tryResetFalseHidden() {
                        deadline = max(deadline, ContinuousClock.now + .milliseconds(350))
                        continue
                    }
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while true

        let mainSize = mainWindow.flatMap { AXHelper.frame(of: $0)?.size }
        let blockers = sample?.windows.prefix(5).map { size -> String in
            guard let size else { return "unknown" }
            let kind = size == mainSize ? "mainSized" : "other"
            return "\(kind)-\(Int(size.width))x\(Int(size.height))"
        }.joined(separator: ",") ?? "unverified"
        hideLock.lock()
        let code = lastHideResult.map(String.init) ?? "none"
        let appKit = lastAppKitResult
        hideLock.unlock()
        lock.lock()
        let requests = suppressionsApplied
        lock.unlock()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == weComPID
        let coverage = Self.frameCoverage(in: sample?.list, for: weComPID)
        let hidden = axHidden.map(String.init) ?? "unknown"
        let detail = "phase=\(phase) windows=\(blockers) front=\(front) axHidden=\(hidden) requests=\(requests) lastAX=\(code) lastAppKit=\(appKit) menu=\(recovery ?? "none") resetHidden=\(didResetFalseHidden) coverage=\(coverage)"
        Logger(subsystem: "com.local.WeComLoginHelper", category: "WindowVisibility").notice("\(detail, privacy: .public)")
        return false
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
        let skipVisibilityChanges = observeOnly || targetChange != nil || awaitingRestore
        lock.unlock()

        samplerTimer?.cancel()
        samplerTimer = nil

        if let rl {
            CFRunLoopStop(rl)
        }
        if hasThread {
            _ = doneSemaphore.wait(timeout: .now() + 1.0)
        }

        if !skipVisibilityChanges {
            hideLock.lock()
            if restoreVisibilityOnStop && !wasHidden && !shouldForceHide {
                usleep(120_000)
                if !hasUserTakenOver {
                    _ = AXHelper.setAttribute(kAXHiddenAttribute, value: kCFBooleanFalse, on: axApp)
                }
            } else if axHidden != true && cycle.request(visible: true) {
                hideWeComImmediate(allowWhenStopped: true)
            }
            hideLock.unlock()
        }

        lock.lock()
        let report = makeReportLocked()
        lock.unlock()
        return report
    }

    // MARK: - Private

    private func makeReportLocked() -> StealthReport {
        StealthReport(
            weComActivatedEvents: weComActivatedEvents,
            weComShownEvents: weComShownEvents,
            windowCreatedEvents: windowCreatedEvents,
            suppressionsApplied: suppressionsApplied,
            maxOnScreenWindowsDuringHidden: maxOnScreenWindowsDuringHidden
        )
    }

    private func canProceedWithHide(allowWhenStopped: Bool) -> Bool {
        lock.withLock { targetChange == nil && (allowWhenStopped || (!stopped && suppressActive)) }
    }

    private func hideWeComImmediate(allowWhenStopped: Bool = false) {
        guard canProceedWithHide(allowWhenStopped: allowWhenStopped) else { return }
        func hideUsingAppKit() -> Bool {
            let result = NSRunningApplication(processIdentifier: weComPID)?.hide()
            lastAppKitResult = result.map(String.init) ?? "unavailable"
            return result == true
        }
        // A successful AX write can still leave the window visible. Try AppKit on the retry.
        if cycle.retried {
            if hideUsingAppKit() { return }
            guard canProceedWithHide(allowWhenStopped: allowWhenStopped) else { return }
        } else {
            lastAppKitResult = "none"
        }
        let result = AXHelper.setAttribute(kAXHiddenAttribute, value: kCFBooleanTrue, on: axApp)
        lastHideResult = result.rawValue
        if result != .success && !cycle.retried {
            guard canProceedWithHide(allowWhenStopped: allowWhenStopped) else { return }
            _ = hideUsingAppKit()
        }
    }

    private var axHidden: Bool? {
        AXHelper.attribute(axApp, kAXHiddenAttribute) as? Bool
    }

    private func tryMenuRecovery(windows: [CGSize?], deadline: ContinuousClock.Instant) -> String? {
        hideLock.lock()
        let requested = cycle.requestMenuRecovery(windows: windows, deadline: deadline)
        let retry = cycle.retriedAt
        hideLock.unlock()
        guard requested else { return nil }
        guard canProceedWithHide(allowWhenStopped: false),
              let app = NSRunningApplication(processIdentifier: weComPID),
              app.bundleIdentifier == WeComInspector.weComBundleID, let name = app.localizedName,
              let item = Self.hideMenuItem(for: weComPID, appName: name, deadline: deadline) else { return "unavailable" }

        // The sampler can start a new hide cycle while the menu is being read.
        hideLock.lock()
        defer { hideLock.unlock() }
        let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        guard cycle.retriedAt == retry, Self.visibleWindows(in: list, for: weComPID) == windows,
              !app.isTerminated, canProceedWithHide(allowWhenStopped: false),
              ContinuousClock.now < deadline else { return "cancelled" }
        let result = AXHelper.performPress(item)
        lock.lock()
        requestedMenuHide = true
        suppressionsApplied += 1
        lock.unlock()
        return result == .success ? "pressed" : "error\(result.rawValue)"
    }

    package static func matchesHideCommand(title: String, appName: String, key: String?, modifiers: Int?) -> Bool {
        guard !appName.isEmpty, key?.uppercased() == "H", modifiers == 0 else { return false }
        return title == "隐藏\(appName)" || title == "隐藏 \(appName)" || title == "Hide \(appName)"
    }

    // Resolve only the app's own Hide command. Never open a menu or synthesize a global shortcut.
    package static func hideMenuItem(for pid: pid_t, appName: String, deadline: ContinuousClock.Instant) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXHelper.setMessagingTimeout(0.08, on: app)
        guard ContinuousClock.now < deadline, let raw = AXHelper.attribute(app, kAXMenuBarAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let bar = raw as! AXUIElement
        AXHelper.setMessagingTimeout(0.08, on: bar)
        let groups = AXHelper.children(of: bar).filter { group in
            AXHelper.setMessagingTimeout(0.08, on: group)
            return ContinuousClock.now < deadline && AXHelper.stringAttribute(group, kAXTitleAttribute) == appName
                && AXHelper.stringAttribute(group, kAXRoleAttribute) == kAXMenuBarItemRole
        }
        guard groups.count == 1, ContinuousClock.now < deadline else { return nil }
        let menus = AXHelper.children(of: groups[0])
        guard menus.count == 1, ContinuousClock.now < deadline else { return nil }
        let menu = menus[0]
        AXHelper.setMessagingTimeout(0.08, on: menu)
        guard AXHelper.stringAttribute(menu, kAXRoleAttribute) == kAXMenuRole else { return nil }
        let names = [kAXRoleAttribute, kAXTitleAttribute, kAXMenuItemCmdCharAttribute,
                     kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute] as CFArray
        var match: AXUIElement?
        for item in AXHelper.children(of: menu) {
            guard ContinuousClock.now < deadline else { return nil }
            AXHelper.setMessagingTimeout(0.08, on: item)
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(item, names, [], &values) == .success,
                  let fields = values as? [AnyObject], fields.count == 5 else { return nil }
            guard fields[0] as? String == kAXMenuItemRole, let title = fields[1] as? String,
                  matchesHideCommand(title: title, appName: appName, key: fields[2] as? String,
                                     modifiers: fields[3] as? Int) else { continue }
            var owner: pid_t = 0
            guard match == nil, fields[4] as? Bool == true, AXUIElementGetPid(item, &owner) == .success,
                  owner == pid, AXHelper.actions(of: item).contains(kAXPressAction) else { return nil }
            match = item
        }
        return match
    }

    private func checkVisibility(ensureHidden: Bool = false) -> VisibilitySample? {
        hideLock.lock()
        defer { hideLock.unlock() }
        guard lock.withLock({ !stopped && !recoveringWindow && suppressActive }) else { return nil }

        let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        let windows = Self.visibleWindows(in: list, for: weComPID)
        let shouldHide = windows?.isEmpty == false || (ensureHidden && axHidden != true)
        lock.lock()
        guard suppressActive && !stopped && targetChange == nil else { lock.unlock(); return nil }
        if !ensureHidden {
            maxOnScreenWindowsDuringHidden = max(maxOnScreenWindowsDuringHidden, windows?.count ?? 0)
        }
        let request = (windows != nil || shouldHide) && cycle.request(visible: shouldHide)
        if request { suppressionsApplied += 1 }
        lock.unlock()
        if request { hideWeComImmediate() }
        guard let windows, let list else { return nil }
        return (windows, list)
    }

    // Arm before AXPress: the creation notification may arrive before the press returns.
    package func beginLinkWindowCapture() {
        lock.withLock { createdAfterLink = [] }
    }

    package func takeCreatedWindows() -> [AXUIElement] {
        lock.lock()
        defer { lock.unlock() }
        let windows = createdAfterLink ?? []
        createdAfterLink?.removeAll()
        return windows
    }

    private func handleObserverNotification(_ notification: String, element: AXUIElement) {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        switch notification {
        case kAXApplicationActivatedNotification:
            weComActivatedEvents += 1
        case kAXApplicationShownNotification:
            weComShownEvents += 1
        case kAXWindowCreatedNotification:
            windowCreatedEvents += 1
            createdAfterLink?.append(element)
        default:
            break
        }
        let active = suppressActive && !recoveringWindow
        lock.unlock()
        if active { _ = checkVisibility() }
    }

    private func startObserverThread() {
        let thread = Thread { [weak self] in
            guard let self else { return }
            let rl = CFRunLoopGetCurrent()
            self.lock.lock()
            if self.stopped {
                self.lock.unlock()
                self.readySemaphore.signal()
                self.doneSemaphore.signal()
                return
            }
            self.observerRunLoop = rl
            self.lock.unlock()

            var obs: AXObserver?
            let callback: AXObserverCallback = { _, element, notification, refcon in
                guard let refcon else { return }
                let guardObj = Unmanaged<StealthGuard>.fromOpaque(refcon).takeUnretainedValue()
                guardObj.handleObserverNotification(notification as String, element: element)
            }

            let err = AXObserverCreate(self.weComPID, callback, &obs)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            let notifications = [
                kAXWindowCreatedNotification,
                kAXApplicationShownNotification,
                kAXApplicationActivatedNotification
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

            self.lock.lock()
            let shouldRun = !self.stopped
            self.lock.unlock()

            self.readySemaphore.signal()
            if shouldRun {
                CFRunLoopRun()
            }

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
        let queue = DispatchQueue(label: "com.local.WeComLoginHelper.stealthSampler", qos: .utility)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(80), repeating: .milliseconds(80), leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            _ = self.checkVisibility()
        }
        samplerTimer = timer
        timer.resume()
    }

    // Geometry alone cannot establish occlusion. Use this only for timeout diagnostics.
    package static func frameCoverage(in list: [[String: Any]]?, for pid: pid_t) -> String {
        guard let list else { return "unknown" }
        var above: [CGRect] = []
        var found = false
        for info in list {
            guard let owner = info[kCGWindowOwnerPID as String] as? Int32,
                  info[kCGWindowLayer as String] as? Int == 0 else { continue }
            let alpha = info[kCGWindowAlpha as String] as? Double
            if alpha == 0 { continue }
            guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict) else {
                if owner == pid { return "unknown" }
                continue
            }
            if frame.isEmpty { continue }
            if owner == pid {
                found = true
                if !above.contains(where: { $0.contains(frame) }) { return "notContained" }
            } else if alpha == 1 {
                above.append(frame)
            }
        }
        return found ? "contained" : "absent"
    }

    // nil list means the system could not establish visibility. Missing bounds still block sending.
    package static func visibleWindows(in list: [[String: Any]]?, for pid: pid_t) -> [CGSize?]? {
        guard let list else { return nil }
        var windows: [CGSize?] = []
        for info in list {
            guard info[kCGWindowOwnerPID as String] as? Int32 == pid,
                  info[kCGWindowLayer as String] as? Int == 0,
                  info[kCGWindowAlpha as String] as? Double != 0 else { continue }
            guard let bounds = info[kCGWindowBounds as String] as? [String: Double],
                  let width = bounds["Width"], let height = bounds["Height"] else {
                windows.append(nil)
                continue
            }
            if width > 0 && height > 0 { windows.append(CGSize(width: width, height: height)) }
        }
        return windows
    }
}
