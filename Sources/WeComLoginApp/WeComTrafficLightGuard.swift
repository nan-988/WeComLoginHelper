import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
@preconcurrency import WeComLoginCore

@MainActor
final class WeComTrafficLightGuard {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var workspaceObserver: NSObjectProtocol?
    private var frontmostWeComPID: pid_t?
    private var swallowNextMouseUp = false

    var isActive: Bool {
        eventTap != nil
    }

    @discardableResult
    func start() -> Bool {
        if eventTap != nil {
            return true
        }
        guard AXHelper.isAccessibilityTrusted() else {
            return false
        }

        updateFrontmostWeComPID(NSWorkspace.shared.frontmostApplication)
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor [weak self] in
                self?.updateFrontmostWeComPID(app)
            }
        }

        let mask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { proxy, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            return MainActor.assumeIsolated {
                let guardObj = Unmanaged<WeComTrafficLightGuard>.fromOpaque(refcon).takeUnretainedValue()
                return guardObj.handleCGEvent(proxy: proxy, type: type, event: event)
            }
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: refcon
        ) else {
            if let obs = workspaceObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(obs)
                workspaceObserver = nil
            }
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        return true
    }

    func stop() {
        swallowNextMouseUp = false
        frontmostWeComPID = nil

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        eventTap = nil

        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceObserver = nil
        }
    }

    private func updateFrontmostWeComPID(_ app: NSRunningApplication?) {
        if let app, app.bundleIdentifier == WeComInspector.weComBundleID {
            frontmostWeComPID = app.processIdentifier
        } else {
            frontmostWeComPID = nil
        }
    }

    private func handleCGEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .leftMouseUp {
            if swallowNextMouseUp {
                swallowNextMouseUp = false
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .leftMouseDown, let pid = frontmostWeComPID else {
            return Unmanaged.passUnretained(event)
        }

        let clickPoint = event.location
        let optionHeld = event.flags.contains(.maskAlternate)

        let axApp = AXUIElementCreateApplication(pid)
        guard let window = focusedOrMainWindow(of: axApp),
              let winFrame = AXHelper.frame(of: window) else {
            return Unmanaged.passUnretained(event)
        }

        let topLeftStrip = CGRect(
            x: winFrame.minX - 4,
            y: winFrame.minY - 4,
            width: 100,
            height: 46
        )
        guard topLeftStrip.contains(clickPoint) else {
            return Unmanaged.passUnretained(event)
        }

        let title = AXHelper.stringAttribute(window, kAXTitleAttribute)
        let isMin = AXHelper.boolAttribute(window, kAXMinimizedAttribute)
        let childCount = AXHelper.children(of: window).count
        let closeFrame = buttonFrame(on: window, attribute: kAXCloseButtonAttribute)
        let minFrame = buttonFrame(on: window, attribute: kAXMinimizeButtonAttribute)

        if TrafficLightLogic.shouldInterceptClick(
            clickPoint: clickPoint,
            windowTitle: title,
            isMinimized: isMin,
            childCount: childCount,
            windowFrame: winFrame,
            closeButtonFrame: closeFrame,
            minimizeButtonFrame: minFrame,
            optionKeyHeld: optionHeld
        ) {
            swallowNextMouseUp = true
            DispatchQueue.main.async {
                NSRunningApplication(processIdentifier: pid)?.hide()
            }
            return nil
        }

        return Unmanaged.passUnretained(event)
    }

    private func focusedOrMainWindow(of axApp: AXUIElement) -> AXUIElement? {
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let ref = AXHelper.attribute(axApp, attr),
               CFGetTypeID(ref) == AXUIElementGetTypeID() {
                return (ref as! AXUIElement)
            }
        }
        return nil
    }

    private func buttonFrame(on window: AXUIElement, attribute: String) -> CGRect? {
        guard let ref = AXHelper.attribute(window, attribute),
              CFGetTypeID(ref) == AXUIElementGetTypeID() else {
            return nil
        }
        return AXHelper.frame(of: (ref as! AXUIElement))
    }
}
