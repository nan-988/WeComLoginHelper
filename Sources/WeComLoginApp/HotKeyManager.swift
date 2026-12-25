import AppKit
import Carbon.HIToolbox
import Foundation
import WeComLoginCore

public final class HotKeyManager {
    private var hotKeyRefs: [HotKeyAction: EventHotKeyRef] = [:]
    private var activeSpecs: [HotKeyAction: HotKeySpec] = [:]
    private var eventHandlerRef: EventHandlerRef?
    private let onTrigger: (HotKeyAction) -> Void
    private let signature: OSType = 0x57434C48 // 'WCLH'

    private let doubleTapDetector = DoubleTapModifierDetector()
    private var localFlagsMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?

    /// Temporarily suppresses double-tap modifier triggers while user is recording a shortcut.
    public var isPausedForRecording: Bool = false {
        didSet {
            if isPausedForRecording {
                doubleTapDetector.reset()
            }
        }
    }

    private static let actionIDs: [HotKeyAction: UInt32] = [
        .capture: 1,
        .pasteToPin: 2,
        .toggleHidePins: 3,
        .captureOnly: 4,
        .delayedCapture: 5,
        .repeatLastCapture: 6,
        .toggleClickThroughPins: 7,
        .closeAllPins: 8,
        .openPreferences: 9,
        .captureAndCopy: 10,
        .captureAndPin: 11
    ]

    public init(onTrigger: @escaping (HotKeyAction) -> Void) {
        self.onTrigger = onTrigger
        installHandler()
    }

    deinit {
        unregisterAll()
        removeDoubleTapMonitors()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    @discardableResult
    public func register(_ spec: HotKeySpec, for action: HotKeyAction) -> Bool {
        let previousSpec = activeSpecs[action]
        unregisterInternal(action: action, clearActiveSpec: false)

        if spec.isDoubleTapModifier {
            activeSpecs[action] = spec
            syncDoubleTapMonitors()
            return true
        }

        if let ref = registerCarbonHotKey(spec, for: action) {
            hotKeyRefs[action] = ref
            activeSpecs[action] = spec
            syncDoubleTapMonitors()
            return true
        }

        // Roll back to previous active shortcut so a failed registration never drops the existing binding
        if let previousSpec {
            if previousSpec.isDoubleTapModifier {
                activeSpecs[action] = previousSpec
            } else if let rollbackRef = registerCarbonHotKey(previousSpec, for: action) {
                hotKeyRefs[action] = rollbackRef
                activeSpecs[action] = previousSpec
            } else {
                activeSpecs[action] = nil
            }
        } else {
            activeSpecs[action] = nil
        }
        syncDoubleTapMonitors()
        return false
    }

    public func unregister(action: HotKeyAction) {
        unregisterInternal(action: action, clearActiveSpec: true)
        syncDoubleTapMonitors()
    }

    public func unregisterAll() {
        for action in HotKeyAction.allCases {
            unregisterInternal(action: action, clearActiveSpec: true)
        }
        syncDoubleTapMonitors()
    }

    public func activeSpec(for action: HotKeyAction) -> HotKeySpec? {
        activeSpecs[action]
    }

    private func unregisterInternal(action: HotKeyAction, clearActiveSpec: Bool) {
        if let ref = hotKeyRefs.removeValue(forKey: action) {
            UnregisterEventHotKey(ref)
        }
        if clearActiveSpec {
            activeSpecs[action] = nil
        }
    }

    private func registerCarbonHotKey(_ spec: HotKeySpec, for action: HotKeyAction) -> EventHotKeyRef? {
        guard let id = Self.actionIDs[action] else { return nil }
        let hotKeyID = EventHotKeyID(signature: signature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            spec.keyCode,
            spec.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        return (status == noErr) ? ref : nil
    }

    private static func action(for id: UInt32) -> HotKeyAction? {
        for (action, actionID) in actionIDs where actionID == id {
            return action
        }
        return nil
    }

    private func syncDoubleTapMonitors() {
        let needsDoubleTap = activeSpecs.values.contains { $0.isDoubleTapModifier }
        if needsDoubleTap {
            installDoubleTapMonitorsIfNeeded()
        } else {
            removeDoubleTapMonitors()
        }
    }

    private func installDoubleTapMonitorsIfNeeded() {
        guard localFlagsMonitor == nil else { return }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            DispatchQueue.main.async {
                self?.handleFlagsChanged(event)
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.doubleTapDetector.handleOtherKeyDown()
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            DispatchQueue.main.async {
                self?.doubleTapDetector.handleOtherKeyDown()
            }
        }
    }

    private func removeDoubleTapMonitors() {
        if let m = localFlagsMonitor { NSEvent.removeMonitor(m); localFlagsMonitor = nil }
        if let m = globalFlagsMonitor { NSEvent.removeMonitor(m); globalFlagsMonitor = nil }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m); globalKeyMonitor = nil }
        doubleTapDetector.reset()
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        guard !isPausedForRecording else { return }
        let mods = DoubleTapModifierDetector.modifiers(from: event.modifierFlags)
        guard let triggered = doubleTapDetector.handleFlagsChanged(
            activeModifiers: mods,
            timestamp: event.timestamp
        ) else {
            return
        }

        if let (action, _) = activeSpecs.first(where: { $0.value.doubleTapModifier == triggered }) {
            DispatchQueue.main.async { [weak self] in
                self?.onTrigger(action)
            }
        }
    }

    private func installHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, event, userData in
            guard let userData, let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            if err == noErr && hotKeyID.signature == manager.signature,
               let action = HotKeyManager.action(for: hotKeyID.id) {
                DispatchQueue.main.async {
                    manager.onTrigger(action)
                }
                return noErr
            }
            return OSStatus(eventNotHandledErr)
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
    }
}
