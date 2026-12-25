import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os
@preconcurrency import WeComLoginCore

final class WeComTrafficLightGuard: @unchecked Sendable {
    private struct State {
        var eventTap: CFMachPort?
        var tapRunLoop: CFRunLoop?
        var isTapEnabled = false
        var frontmostWeComPID: pid_t?
        var activationGeneration: UInt64 = 0
        var cachedSnapshot: TrafficLightLogic.WindowSnapshot?
        var clickMachine = TrafficLightLogic.ClickStateMachine()
        var lastMouseDownPoint: CGPoint?
        var refreshGeneration: UInt64 = 0
        var shouldStop = false
        var refreshThrottle = TrafficLightLogic.RefreshThrottle()
        var timeoutBreaker = TrafficLightLogic.TapTimeoutCircuitBreaker()
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: State())
    private let axQueue = DispatchQueue(
        label: "com.local.WeComLoginHelper.trafficLightAX",
        qos: .utility
    )
    // Accessed exclusively on axQueue.
    private var refreshWorkItem: DispatchWorkItem?

    private let readySemaphore = DispatchSemaphore(value: 0)
    private let stoppedSemaphore = DispatchSemaphore(value: 0)
    private var tapThread: Thread?

    // Accessed exclusively on @MainActor.
    private var activateObserver: NSObjectProtocol?
    private var deactivateObserver: NSObjectProtocol?
    private var hideObserver: NSObjectProtocol?
    private var breakerRecoveryWorkItem: DispatchWorkItem?

    var isActive: Bool {
        stateLock.withLock { $0.eventTap != nil }
    }

    @MainActor
    @discardableResult
    func start() -> Bool {
        if stateLock.withLock({ $0.eventTap != nil }) {
            return true
        }
        guard AXHelper.isAccessibilityTrusted() else {
            return false
        }

        let initialApp = NSWorkspace.shared.frontmostApplication
        let initialPID: pid_t? = (initialApp?.bundleIdentifier == WeComInspector.weComBundleID)
            ? initialApp?.processIdentifier
            : nil

        stateLock.withLock { state in
            state.shouldStop = false
            state.refreshThrottle.reset()
            state.timeoutBreaker.reset()
            state.clickMachine.invalidate(reason: .stopped)
            state.activationGeneration &+= 1
            state.lastMouseDownPoint = nil
            state.frontmostWeComPID = initialPID
            if let pid = initialPID, state.cachedSnapshot?.pid != pid {
                state.cachedSnapshot = nil
            }
        }

        let thread = Thread { [self] in
            self.runTapThread()
        }
        thread.name = "com.local.WeComLoginHelper.trafficLightTap"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        thread.start()

        _ = readySemaphore.wait(timeout: .now() + 1.0)
        guard stateLock.withLock({ $0.eventTap != nil }) else {
            tapThread = nil
            return false
        }

        let center = NSWorkspace.shared.notificationCenter
        activateObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor [weak self] in
                self?.updateFrontmostWeCom(app)
            }
        }
        deactivateObserver = center.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor [weak self] in
                self?.handleApplicationDeactivated(app)
            }
        }
        hideObserver = center.addObserver(
            forName: NSWorkspace.didHideApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor [weak self] in
                self?.handleApplicationHidden(app)
            }
        }

        if let initialPID {
            scheduleSnapshotRefresh(for: initialPID, delay: 0)
        }
        return true
    }

    @MainActor
    func stop() {
        let center = NSWorkspace.shared.notificationCenter
        if let obs = activateObserver {
            center.removeObserver(obs)
            activateObserver = nil
        }
        if let obs = deactivateObserver {
            center.removeObserver(obs)
            deactivateObserver = nil
        }
        if let obs = hideObserver {
            center.removeObserver(obs)
            hideObserver = nil
        }

        breakerRecoveryWorkItem?.cancel()
        breakerRecoveryWorkItem = nil

        axQueue.async { [weak self] in
            self?.refreshWorkItem?.cancel()
            self?.refreshWorkItem = nil
        }

        let (tap, runLoop, hasThread) = stateLock.withLock { state -> (CFMachPort?, CFRunLoop?, Bool) in
            state.shouldStop = true
            state.frontmostWeComPID = nil
            state.activationGeneration &+= 1
            state.clickMachine.invalidate(reason: .stopped)
            state.lastMouseDownPoint = nil
            state.refreshGeneration &+= 1
            state.isTapEnabled = false
            return (state.eventTap, state.tapRunLoop, tapThread != nil)
        }

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let runLoop {
            CFRunLoopStop(runLoop)
        }
        if hasThread {
            _ = stoppedSemaphore.wait(timeout: .now() + 1.0)
        }
        tapThread = nil
    }

    private func runTapThread() {
        let mask = (UInt64(1) << CGEventType.leftMouseDown.rawValue)
            | (UInt64(1) << CGEventType.leftMouseUp.rawValue)
            | (UInt64(1) << CGEventType.leftMouseDragged.rawValue)
            | (UInt64(1) << CGEventType.rightMouseDown.rawValue)
            | (UInt64(1) << CGEventType.otherMouseDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { proxy, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let guardObj = Unmanaged<WeComTrafficLightGuard>.fromOpaque(refcon).takeUnretainedValue()
            return guardObj.handleCGEvent(proxy: proxy, type: type, event: event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: refcon
        ) else {
            readySemaphore.signal()
            stoppedSemaphore.signal()
            return
        }

        let runLoop = CFRunLoopGetCurrent()
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(runLoop, source, .commonModes)

        let (shouldRun, shouldEnable) = stateLock.withLock { state -> (Bool, Bool) in
            if state.shouldStop {
                state.isTapEnabled = false
                return (false, false)
            }
            state.eventTap = tap
            state.tapRunLoop = runLoop
            let desired = state.frontmostWeComPID != nil && !state.timeoutBreaker.isOpen()
            state.isTapEnabled = desired
            return (true, desired)
        }
        if !shouldRun {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
            CFMachPortInvalidate(tap)
            stateLock.withLock { state in
                state.eventTap = nil
                state.tapRunLoop = nil
                state.isTapEnabled = false
            }
            readySemaphore.signal()
            stoppedSemaphore.signal()
            return
        }
        if !shouldEnable {
            CGEvent.tapEnable(tap: tap, enable: false)
        }

        readySemaphore.signal()
        CFRunLoopRun()

        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        CFMachPortInvalidate(tap)

        stateLock.withLock { state in
            state.eventTap = nil
            state.tapRunLoop = nil
            state.isTapEnabled = false
        }
        stoppedSemaphore.signal()
    }

    @MainActor
    private func updateFrontmostWeCom(_ app: NSRunningApplication?) {
        if let app, app.bundleIdentifier == WeComInspector.weComBundleID {
            let pid = app.processIdentifier

            stateLock.withLock { state in
                state.frontmostWeComPID = pid
                state.activationGeneration &+= 1
                state.clickMachine.invalidate(reason: .appActivated)
                state.lastMouseDownPoint = nil
                state.refreshThrottle.reset()
                if state.cachedSnapshot?.pid != pid {
                    state.cachedSnapshot = nil
                }
            }
            setTapEnabledIfNeeded(true)
            scheduleSnapshotRefresh(for: pid, delay: 0.08, force: true)
        } else {
            clearFrontmostWeCom()
        }
    }

    @MainActor
    private func handleApplicationDeactivated(_ app: NSRunningApplication?) {
        let shouldClear = stateLock.withLock { state -> Bool in
            guard let app else { return false }
            return app.bundleIdentifier == WeComInspector.weComBundleID
                || app.processIdentifier == state.frontmostWeComPID
        }
        if shouldClear {
            clearFrontmostWeCom()
        }
    }

    @MainActor
    private func handleApplicationHidden(_ app: NSRunningApplication?) {
        let shouldClear = stateLock.withLock { state -> Bool in
            guard let app else { return false }
            return app.bundleIdentifier == WeComInspector.weComBundleID
                || app.processIdentifier == state.frontmostWeComPID
        }
        if shouldClear {
            clearFrontmostWeCom()
        }
    }

    @MainActor
    private func clearFrontmostWeCom() {
        breakerRecoveryWorkItem?.cancel()
        breakerRecoveryWorkItem = nil

        stateLock.withLock { state in
            state.frontmostWeComPID = nil
            state.activationGeneration &+= 1
            state.clickMachine.invalidate(reason: .appDeactivated)
            state.lastMouseDownPoint = nil
            state.refreshGeneration &+= 1
            state.refreshThrottle.reset()
            // Keep cachedSnapshot warm so the very first click after switching back never stalls;
            // unique windowID and live bounds are re-verified on any traffic-light button hit.
        }

        axQueue.async { [weak self] in
            self?.refreshWorkItem?.cancel()
            self?.refreshWorkItem = nil
        }

        setTapEnabledIfNeeded(false)
    }

    private func setTapEnabledIfNeeded(_ desired: Bool, forceEnable: Bool = false) {
        let action: (CFMachPort, Bool)? = stateLock.withLock { state in
            guard let tap = state.eventTap else { return nil }
            if desired {
                guard (!state.isTapEnabled || forceEnable) && (!state.timeoutBreaker.isOpen() || forceEnable) else {
                    return nil
                }
                state.isTapEnabled = true
                return (tap, true)
            } else {
                guard state.isTapEnabled else { return nil }
                state.isTapEnabled = false
                return (tap, false)
            }
        }
        if let (tap, enable) = action {
            CGEvent.tapEnable(tap: tap, enable: enable)
        }
    }

    private func scheduleMouseUpTimeout(generation: UInt64) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            let shouldDisable = self.stateLock.withLock { state -> Bool in
                _ = state.clickMachine.expirePendingClick(generation: generation)
                return state.frontmostWeComPID == nil
            }
            if shouldDisable {
                self.setTapEnabledIfNeeded(false)
            }
        }
    }

    private func scheduleSnapshotRefresh(for pid: pid_t, delay: TimeInterval, force: Bool = false) {
        guard let gen = stateLock.withLock({ state -> UInt64? in
            guard state.refreshThrottle.shouldAllow(force: force) else {
                return nil
            }
            state.refreshGeneration &+= 1
            return state.refreshGeneration
        }) else {
            return
        }

        axQueue.async { [weak self] in
            guard let self else { return }
            self.refreshWorkItem?.cancel()

            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.refreshWorkItem = nil
                guard self.stateLock.withLock({ $0.refreshGeneration == gen && $0.frontmostWeComPID == pid }) else {
                    return
                }
                let snapshot = Self.fetchSnapshot(for: pid, timeout: 0.25, generation: gen)
                self.stateLock.withLock { state in
                    guard state.frontmostWeComPID == pid else {
                        return
                    }
                    state.refreshThrottle.recordResult(succeeded: snapshot != nil)
                    guard state.refreshGeneration == gen else {
                        return
                    }
                    state.cachedSnapshot = snapshot
                    _ = state.clickMachine.handleSnapshotUpdated(snapshot)
                }
            }
            self.refreshWorkItem = work

            if delay <= 0 {
                work.perform()
            } else {
                self.axQueue.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }
    }

    private func handleCGEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout {
            let (tapToReenable, tripped) = stateLock.withLock { state -> (CFMachPort?, Bool) in
                state.isTapEnabled = false
                state.lastMouseDownPoint = nil
                _ = state.clickMachine.invalidate(reason: .tapDisabled)
                let allowReenable = state.timeoutBreaker.recordTimeout()
                guard allowReenable else {
                    return (nil, true)
                }
                guard !state.shouldStop,
                      state.frontmostWeComPID != nil,
                      let tap = state.eventTap else {
                    return (nil, false)
                }
                state.isTapEnabled = true
                return (tap, false)
            }
            if tripped {
                Logger(subsystem: "com.local.WeComLoginHelper", category: "TrafficLightGuard")
                    .notice("tapDisabledByTimeout tripped circuit breaker; pausing guard for 15s")
                DispatchQueue.main.async { [weak self] in
                    self?.scheduleBreakerRecovery()
                }
            } else if let tap = tapToReenable {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .tapDisabledByUserInput {
            // SkyLight just disabled the tap; only re-enable when actively watching WeCom.
            // Never call tapEnable(enable: false) here or SkyLight re-emits tapDisabledByUserInput forever.
            let tapToReenable = stateLock.withLock { state -> CFMachPort? in
                state.isTapEnabled = false
                state.lastMouseDownPoint = nil
                _ = state.clickMachine.invalidate(reason: .tapDisabled)
                guard !state.shouldStop,
                      state.frontmostWeComPID != nil,
                      !state.timeoutBreaker.isOpen(),
                      let tap = state.eventTap else {
                    return nil
                }
                state.isTapEnabled = true
                return tap
            }
            if let tap = tapToReenable {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .rightMouseDown || type == .otherMouseDown {
            stateLock.withLock { state in
                guard state.clickMachine.hasActiveState else { return }
                state.lastMouseDownPoint = nil
                _ = state.clickMachine.invalidate(reason: .otherInput)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .leftMouseDragged {
            let eventNumber = event.getIntegerValueField(.mouseEventNumber)
            let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
            let dragPoint = event.location
            let now = ContinuousClock.now
            stateLock.withLock { state in
                guard state.clickMachine.hasPendingClick else { return }
                _ = state.clickMachine.handleMouseDragged(
                    eventNumber: eventNumber,
                    buttonNumber: buttonNumber,
                    location: dragPoint,
                    now: now
                )
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .leftMouseUp {
            let eventNumber = event.getIntegerValueField(.mouseEventNumber)
            let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
            let upPoint = event.location
            let optionHeld = event.flags.contains(.maskAlternate)
            let now = ContinuousClock.now

            let outcome = stateLock.withLock { state -> (
                upOutcome: TrafficLightLogic.MouseUpOutcome,
                refreshPID: pid_t?
            ) in
                let upOutcome = state.clickMachine.handleMouseUp(
                    eventNumber: eventNumber,
                    buttonNumber: buttonNumber,
                    location: upPoint,
                    optionKeyHeld: optionHeld,
                    frontmostPID: state.frontmostWeComPID,
                    activationGeneration: state.activationGeneration,
                    activeSnapshot: state.cachedSnapshot,
                    now: now
                )
                switch upOutcome {
                case .swallowAndHide, .swallowNoHide:
                    state.lastMouseDownPoint = nil
                    return (upOutcome, nil)
                case .passThrough:
                    let downPoint = state.lastMouseDownPoint
                    state.lastMouseDownPoint = nil
                    guard !state.clickMachine.hasActiveState,
                          let pid = state.frontmostWeComPID,
                          let snapshot = state.cachedSnapshot,
                          snapshot.pid == pid else {
                        return (upOutcome, nil)
                    }
                    if let down = downPoint, hypot(upPoint.x - down.x, upPoint.y - down.y) > 4 {
                        let f = snapshot.windowFrame
                        if down.y <= f.minY + 60 || down.x <= f.minX + 16 {
                            return (upOutcome, pid)
                        }
                    }
                    return (upOutcome, nil)
                }
            }

            switch outcome.upOutcome {
            case .swallowAndHide(let hideRequest):
                DispatchQueue.main.async { [weak self] in
                    self?.performHideIfStillValid(hideRequest)
                }
                return nil
            case .swallowNoHide:
                return nil
            case .passThrough:
                if let pid = outcome.refreshPID {
                    scheduleSnapshotRefresh(for: pid, delay: 0.06)
                }
                return Unmanaged.passUnretained(event)
            }
        }

        guard type == .leftMouseDown else {
            return Unmanaged.passUnretained(event)
        }

        let eventNumber = event.getIntegerValueField(.mouseEventNumber)
        let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
        let optionHeld = event.flags.contains(.maskAlternate)
        let clickPoint = event.location
        let now = ContinuousClock.now

        // Option-click or non-primary button escape hatch: always invalidate old state first, zero IPC.
        if optionHeld || buttonNumber != 0 {
            stateLock.withLock { state in
                state.lastMouseDownPoint = nil
                _ = state.clickMachine.invalidate(reason: optionHeld ? .optionKey : .otherInput)
            }
            return Unmanaged.passUnretained(event)
        }

        enum DownDecision {
            case passThrough
            case refreshAndPass(pid: pid_t)
            case verifyHit(
                pid: pid_t,
                snapshot: TrafficLightLogic.WindowSnapshot,
                button: TrafficLightLogic.TrafficLightButton,
                hitRect: CGRect,
                windowID: CGWindowID,
                downGeneration: UInt64,
                activationGeneration: UInt64
            )
        }

        let decision = stateLock.withLock { state -> DownDecision in
            let downGen = state.clickMachine.beginMouseDown(now: now).generation
            guard !state.shouldStop, let pid = state.frontmostWeComPID else {
                state.lastMouseDownPoint = nil
                return .passThrough
            }
            state.lastMouseDownPoint = clickPoint

            // Cold cache: never block clicks with synchronous AX IPC or CGWindowList calls.
            guard let snapshot = state.cachedSnapshot, snapshot.pid == pid else {
                return .refreshAndPass(pid: pid)
            }

            // Fast path: pure in-memory hit test (~20ns, zero IPC, zero CGWindowList).
            guard let match = snapshot.matchedButton(clickPoint: clickPoint, optionKeyHeld: false) else {
                return .passThrough
            }

            // Identity cannot be uniquely confirmed without a resolved CGWindowID.
            guard let expectedWindowID = snapshot.windowID else {
                return .refreshAndPass(pid: pid)
            }

            return .verifyHit(
                pid: pid,
                snapshot: snapshot,
                button: match.button,
                hitRect: match.hitRect,
                windowID: expectedWindowID,
                downGeneration: downGen,
                activationGeneration: state.activationGeneration
            )
        }

        switch decision {
        case .passThrough:
            return Unmanaged.passUnretained(event)

        case .refreshAndPass(let pid):
            scheduleSnapshotRefresh(for: pid, delay: 0)
            return Unmanaged.passUnretained(event)

        case .verifyHit(let pid, let snapshot, let button, let hitRect, let windowID, let downGen, let activationGen):
            // Only runs when click lands on the 12x14pt red/yellow traffic-light button.
            guard stateLock.withLock({ $0.frontmostWeComPID == pid && $0.activationGeneration == activationGen }) else {
                return Unmanaged.passUnretained(event)
            }
            let entries = Self.onScreenWindowEntries()
            let displays = Self.activeDisplayBounds()
            let selfPID = ProcessInfo.processInfo.processIdentifier
            guard TrafficLightLogic.topmostWindowMatchesMainFrame(
                windows: entries,
                clickPoint: clickPoint,
                expectedPID: pid,
                expectedFrame: snapshot.windowFrame,
                expectedWindowID: windowID,
                requireUniqueWindowID: true,
                selfPID: selfPID,
                displayBounds: displays
            ) else {
                scheduleSnapshotRefresh(for: pid, delay: 0)
                return Unmanaged.passUnretained(event)
            }

            let target = TrafficLightLogic.TargetButtonHit(
                button: button,
                hitRect: hitRect,
                pid: pid,
                windowID: windowID,
                windowFrame: snapshot.windowFrame,
                snapshotGeneration: snapshot.generation,
                activationGeneration: activationGen
            )
            let armed = stateLock.withLock { state -> TrafficLightLogic.PendingClick? in
                guard !state.shouldStop,
                      state.isTapEnabled,
                      !state.timeoutBreaker.isOpen(),
                      state.frontmostWeComPID == pid,
                      state.activationGeneration == activationGen,
                      let currentSnap = state.cachedSnapshot,
                      TrafficLightLogic.snapshotMatchesTarget(
                          currentSnap,
                          pid: pid,
                          windowID: windowID,
                          windowFrame: snapshot.windowFrame
                      ) else {
                    return nil
                }
                let pending = state.clickMachine.armPendingClick(
                    expectedGeneration: downGen,
                    eventNumber: eventNumber,
                    buttonNumber: buttonNumber,
                    target: target,
                    now: .now
                )
                if pending != nil {
                    state.lastMouseDownPoint = nil
                }
                return pending
            }

            guard let pending = armed else {
                return Unmanaged.passUnretained(event)
            }
            scheduleMouseUpTimeout(generation: pending.generation)
            return nil
        }
    }

    @MainActor
    private func scheduleBreakerRecovery() {
        breakerRecoveryWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.breakerRecoveryWorkItem = nil
            let shouldReenable = self.stateLock.withLock { state -> Bool in
                guard !state.shouldStop, state.frontmostWeComPID != nil, !state.timeoutBreaker.isOpen() else {
                    return false
                }
                return true
            }
            if shouldReenable {
                self.setTapEnabledIfNeeded(true)
            }
        }
        breakerRecoveryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 15.5, execute: item)
    }

    @MainActor
    private func performHideIfStillValid(_ request: TrafficLightLogic.HideRequest) {
        guard stateLock.withLock({ $0.clickMachine.pendingHide == request }) else { return }
        // WindowServer can block while a newer click invalidates this request.
        let stillOnTarget = TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: Self.onScreenWindowEntries(),
            clickPoint: request.buttonCenter,
            expectedPID: request.pid,
            expectedFrame: request.windowFrame,
            expectedWindowID: request.windowID,
            requireUniqueWindowID: true,
            selfPID: ProcessInfo.processInfo.processIdentifier,
            displayBounds: Self.activeDisplayBounds()
        ) && NSWorkspace.shared.frontmostApplication?.processIdentifier == request.pid
        let allowed = stateLock.withLock { state in
            state.clickMachine.consumeHideRequest(
                request,
                shouldStop: state.shouldStop || !stillOnTarget,
                frontmostPID: state.frontmostWeComPID,
                activationGeneration: state.activationGeneration,
                activeSnapshot: state.cachedSnapshot
            )
        }
        if allowed {
            let app = NSRunningApplication(processIdentifier: request.pid)
            if app?.hide() != true {
                let axApp = AXUIElementCreateApplication(request.pid)
                AXHelper.setMessagingTimeout(0.25, on: axApp)
                _ = AXHelper.setAttribute(kAXHiddenAttribute, value: kCFBooleanTrue, on: axApp)
            }
        }
    }

    nonisolated private static func activeDisplayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return []
        }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    nonisolated private static func onScreenWindowEntries() -> [TrafficLightLogic.ScreenWindowEntry] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        var entries: [TrafficLightLogic.ScreenWindowEntry] = []
        entries.reserveCapacity(list.count)
        for info in list {
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            let windowID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
            let title = info[kCGWindowName as String] as? String
            entries.append(
                TrafficLightLogic.ScreenWindowEntry(
                    ownerPID: ownerPID,
                    layer: layer,
                    alpha: alpha,
                    bounds: bounds,
                    windowID: windowID,
                    title: title
                )
            )
        }
        return entries
    }

    nonisolated private static func fetchSnapshot(
        for pid: pid_t,
        timeout: Float = 0.25,
        generation: UInt64 = 0
    ) -> TrafficLightLogic.WindowSnapshot? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, timeout)

        guard let window = focusedOrMainWindow(of: axApp) else {
            return nil
        }
        AXUIElementSetMessagingTimeout(window, timeout)

        guard let winFrame = AXHelper.frame(of: window) else {
            return nil
        }
        let title = AXHelper.stringAttribute(window, kAXTitleAttribute)
        let subrole = AXHelper.stringAttribute(window, kAXSubroleAttribute)
        let isMin = AXHelper.boolAttribute(window, kAXMinimizedAttribute)
        let isModal = AXHelper.boolAttribute(window, kAXModalAttribute)

        if !TrafficLightLogic.isMainWindowCandidate(
            title: title,
            subrole: subrole,
            isMinimized: isMin,
            isModal: isModal,
            hasMinimizeButton: true
        ) {
            return TrafficLightLogic.WindowSnapshot(
                pid: pid,
                windowTitle: title,
                isMinimized: isMin,
                childCount: 0,
                windowFrame: winFrame,
                closeButtonFrame: nil,
                minimizeButtonFrame: nil,
                windowID: nil,
                generation: generation
            )
        }

        let childCount = AXHelper.childCount(of: window)
        let closeFrame = buttonFrame(on: window, attribute: kAXCloseButtonAttribute, timeout: timeout)
        let minFrame = buttonFrame(on: window, attribute: kAXMinimizeButtonAttribute, timeout: timeout)
        guard TrafficLightLogic.isMainWindowCandidate(
            title: title,
            subrole: subrole,
            isMinimized: isMin,
            isModal: isModal,
            hasMinimizeButton: minFrame != nil
        ) else {
            return TrafficLightLogic.WindowSnapshot(
                pid: pid,
                windowTitle: title,
                isMinimized: isMin,
                childCount: 0,
                windowFrame: winFrame,
                closeButtonFrame: nil,
                minimizeButtonFrame: nil,
                windowID: nil,
                generation: generation
            )
        }
        let uniqueWindowID = TrafficLightLogic.resolveUniqueMainWindowID(
            windows: onScreenWindowEntries(),
            expectedPID: pid,
            expectedFrame: winFrame
        )

        return TrafficLightLogic.WindowSnapshot(
            pid: pid,
            windowTitle: title,
            isMinimized: isMin,
            childCount: childCount,
            windowFrame: winFrame,
            closeButtonFrame: closeFrame,
            minimizeButtonFrame: minFrame,
            windowID: uniqueWindowID,
            generation: generation
        )
    }

    nonisolated private static func focusedOrMainWindow(of axApp: AXUIElement) -> AXUIElement? {
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let ref = AXHelper.attribute(axApp, attr),
               CFGetTypeID(ref) == AXUIElementGetTypeID() {
                return (ref as! AXUIElement)
            }
        }
        return nil
    }

    nonisolated private static func buttonFrame(
        on window: AXUIElement,
        attribute: String,
        timeout: Float
    ) -> CGRect? {
        guard let ref = AXHelper.attribute(window, attribute),
              CFGetTypeID(ref) == AXUIElementGetTypeID() else {
            return nil
        }
        let btn = (ref as! AXUIElement)
        AXUIElementSetMessagingTimeout(btn, timeout)
        return AXHelper.frame(of: btn)
    }
}
