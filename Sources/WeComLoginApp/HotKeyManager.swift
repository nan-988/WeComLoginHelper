import Carbon.HIToolbox
import Foundation
import WeComLoginCore

public final class HotKeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var activeSpec: HotKeySpec?
    private let onTrigger: () -> Void
    private let signature: OSType = 0x57434C48 // 'WCLH'

    public init(onTrigger: @escaping () -> Void) {
        self.onTrigger = onTrigger
        installHandler()
    }

    deinit {
        unregister()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    @discardableResult
    public func register(_ spec: HotKeySpec) -> Bool {
        let previousSpec = activeSpec
        unregisterInternal(clearActiveSpec: false)

        if let ref = registerCarbonHotKey(spec) {
            hotKeyRef = ref
            activeSpec = spec
            return true
        }

        // Roll back to previous active shortcut so a failed registration never drops the existing binding
        if let previousSpec, let rollbackRef = registerCarbonHotKey(previousSpec) {
            hotKeyRef = rollbackRef
            activeSpec = previousSpec
        } else {
            activeSpec = nil
        }
        return false
    }

    public func unregister() {
        unregisterInternal(clearActiveSpec: true)
    }

    private func unregisterInternal(clearActiveSpec: Bool) {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if clearActiveSpec {
            activeSpec = nil
        }
    }

    private func registerCarbonHotKey(_ spec: HotKeySpec) -> EventHotKeyRef? {
        let hotKeyID = EventHotKeyID(signature: signature, id: 1)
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
            if err == noErr && hotKeyID.signature == manager.signature && hotKeyID.id == 1 {
                DispatchQueue.main.async {
                    manager.onTrigger()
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
