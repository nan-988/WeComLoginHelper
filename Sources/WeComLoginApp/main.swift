import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import UniformTypeIdentifiers
@preconcurrency import WeComLoginCore

// The Dock can invoke an action without passing the original menu item as sender.
@MainActor
private final class HistoryMenuItem: NSMenuItem {
    var onRepin: (() -> Void)?
    @objc func repin() { onRepin?() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let prefs = AppPreferences.shared
    private let trafficLightGuard = WeComTrafficLightGuard()
    private let captureHistory = CaptureHistoryStore(maxCount: 20, maxMemoryBytes: 128 * 1024 * 1024)
    private var lastCaptureSelection: (displayID: CGDirectDisplayID, rect: CGRect)?
    private var delayedCaptureWorkItem: DispatchWorkItem?
    private var delayedCountdownRemaining: Int = 0
    private var statusItem: NSStatusItem!
    private var hotKeyManager: HotKeyManager!
    private var settingsController: SettingsWindowController?
    private var overlayController: SelectionOverlayController?
    private let loginCapsule = LoginCapsuleController()
    private var isRunning = false
    private var isTestingChat = false
    private var isShowingConfirmHostPrompt = false
    private var isBusy: Bool { isRunning || isTestingChat || isShowingConfirmHostPrompt }
    private var statusText = "状态：已就绪，随时待命"
    private var resetIconWorkItem: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AXHelper.setDefaultMessagingTimeout(1.0)
        Notifier.shared.requestAuthorization()

        let displayMode = prefs.displayMode
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = "WeComLoginHelper.StatusItem"
        if !applyDisplayMode(displayMode) {
            statusItem.isVisible = true
            prefs.displayMode = NSApp.activationPolicy() == .regular ? .menuBarAndDock : .menuBarOnly
        }
        setStatusIcon("qrcode.viewfinder", tooltip: "企微登录助手")

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        PinWindowManager.shared.onStateChanged = { [weak self] in
            guard let self, let menu = self.statusItem.menu else { return }
            self.rebuildMenu(menu)
        }

        UpdateManager.shared.onStateChanged = { [weak self] in
            guard let self, let menu = self.statusItem.menu else { return }
            self.rebuildMenu(menu)
        }
        UpdateManager.shared.startBackgroundChecks()

        hotKeyManager = HotKeyManager { [weak self] action in
            guard let self else { return }
            switch action {
            case .capture:
                self.triggerSmartCapture(mode: .smart)
            case .captureOnly:
                self.triggerSmartCapture(mode: .captureOnly)
            case .captureAndCopy:
                self.triggerSmartCapture(mode: .autoCopy)
            case .captureAndPin:
                self.triggerSmartCapture(mode: .autoPin)
            case .delayedCapture:
                self.triggerDelayedCapture()
            case .repeatLastCapture:
                self.triggerRepeatLastCapture()
            case .pasteToPin:
                self.triggerPasteToPin()
            case .toggleHidePins:
                self.triggerToggleHidePins()
            case .toggleClickThroughPins:
                self.triggerToggleClickThroughPins()
            case .closeAllPins:
                PinWindowManager.shared.closeAll()
            case .openPreferences:
                self.ensureSettingsController().showAndFocus(focusCustomChat: false)
            }
        }

        var conflicts: [String] = []
        for action in HotKeyAction.allCases {
            guard let spec = prefs.hotKey(for: action) else { continue }
            if !hotKeyManager.register(spec, for: action) {
                conflicts.append("\(action.displayName)(\(spec.displayString))")
            }
        }
        if !conflicts.isEmpty {
            let summary = conflicts.joined(separator: "、")
            statusText = "⚠️ 快捷键冲突：\(summary)"
            Notifier.shared.notify(
                title: "快捷键注册冲突",
                body: "以下快捷键已被占用：\(summary)，请在偏好设置中更换。"
            )
        }

        syncTrafficLightGuard()
        rebuildMenu(menu)

        let axGranted = AXHelper.isAccessibilityTrusted()
        let screenGranted = ScreenCaptureService.hasScreenRecordingPermission()
        let shouldShowInitialSettings = !axGranted || (!prefs.hasShownWelcomeSettings && !screenGranted)
        prefs.hasShownWelcomeSettings = true
        if shouldShowInitialSettings {
            DispatchQueue.main.async { [weak self] in
                self?.ensureSettingsController().showAndFocus(focusCustomChat: false)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        ensureSettingsController().showAndFocus(focusCustomChat: false)
        return false
    }

    private func applyDisplayMode(_ mode: AppDisplayMode) -> Bool {
        let policy: NSApplication.ActivationPolicy = mode.showsDock ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            let window = settingsController?.window
            let restoreFocus = !mode.showsDock && window?.isKeyWindow == true
            guard NSApp.setActivationPolicy(policy) else { return false }
            if restoreFocus, let window {
                // AppKit may deactivate the app just after removing its Dock icon.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    guard window.isVisible, !window.isKeyWindow, window.attachedSheet == nil else { return }
                    NSApp.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                }
            }
        }
        statusItem.isVisible = mode.showsMenuBar
        if mode.showsDock && NSApp.mainMenu == nil {
            installApplicationMenu()
        }
        return true
    }

    private func installApplicationMenu() {
        let mainMenu = NSMenu()
        let appMenu = NSMenu(title: "企微登录助手")
        mainMenu.addItem(withTitle: appMenu.title, action: nil, keyEquivalent: "").submenu = appMenu
        appMenu.addItem(withTitle: "偏好设置…", action: #selector(onOpenSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出企微登录助手", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        NSApp.mainMenu = mainMenu
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addCaptureItems(to: menu)
        addPinAndHistoryItems(to: menu, screenCapGranted: ScreenCaptureService.hasScreenRecordingPermission())
        menu.addItem(.separator())
        addSettingsItems(to: menu)
        return menu
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelDelayedCapture()
        trafficLightGuard.stop()
        captureHistory.clear()
    }

    private func syncTrafficLightGuard() {
        if prefs.interceptWeComCloseToHide {
            _ = trafficLightGuard.start()
        } else {
            trafficLightGuard.stop()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu(menu)
    }

    private func shortcutSuffix(for action: HotKeyAction) -> String {
        guard let spec = prefs.hotKey(for: action) else { return "" }
        return "（\(spec.displayString)）"
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let statusMenuItem = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        let screenCapGranted = ScreenCaptureService.hasScreenRecordingPermission()
        addCaptureItems(to: menu)
        addExtraCaptureItems(to: menu)
        addPinAndHistoryItems(to: menu, screenCapGranted: screenCapGranted)
        menu.addItem(.separator())
        addChatMenu(to: menu)
        addSettingsItems(to: menu)
        addPermissionAndQuitItems(to: menu, screenCapGranted: screenCapGranted)
    }

    private func addCaptureItems(to menu: NSMenu) {
        let smartTitle: String
        if isRunning {
            smartTitle = "正在后台处理…"
        } else if isTestingChat {
            smartTitle = "正在查找会话…"
        } else {
            smartTitle = "框选截图 / 扫码登录\(shortcutSuffix(for: .capture))"
        }
        let smartItem = NSMenuItem(title: smartTitle, action: #selector(onSelectSmartCapture), keyEquivalent: "")
        smartItem.target = self
        smartItem.isEnabled = !isBusy && overlayController == nil
        menu.addItem(smartItem)

        let captureOnlyItem = NSMenuItem(
            title: "仅框选截图\(shortcutSuffix(for: .captureOnly))",
            action: #selector(onSelectCaptureOnly),
            keyEquivalent: ""
        )
        captureOnlyItem.target = self
        captureOnlyItem.isEnabled = !isBusy && overlayController == nil
        menu.addItem(captureOnlyItem)
    }

    private func addExtraCaptureItems(to menu: NSMenu) {
        let autoCopyItem = NSMenuItem(
            title: "截屏并自动复制\(shortcutSuffix(for: .captureAndCopy))",
            action: #selector(onSelectCaptureAndCopy),
            keyEquivalent: ""
        )
        autoCopyItem.target = self
        autoCopyItem.isEnabled = !isBusy && overlayController == nil
        menu.addItem(autoCopyItem)

        let autoPinItem = NSMenuItem(
            title: "截屏并自动贴图\(shortcutSuffix(for: .captureAndPin))",
            action: #selector(onSelectCaptureAndPin),
            keyEquivalent: ""
        )
        autoPinItem.target = self
        autoPinItem.isEnabled = !isBusy && overlayController == nil
        menu.addItem(autoPinItem)

        let delayedTitle = delayedCountdownRemaining > 0
            ? "取消延时截屏（剩余 \(delayedCountdownRemaining) 秒）\(shortcutSuffix(for: .delayedCapture))"
            : "延时截屏（\(prefs.delayedCaptureSeconds) 秒）\(shortcutSuffix(for: .delayedCapture))"
        let delayedItem = NSMenuItem(title: delayedTitle, action: #selector(onSelectDelayedCapture), keyEquivalent: "")
        delayedItem.target = self
        delayedItem.isEnabled = delayedCountdownRemaining > 0 || (!isBusy && overlayController == nil)
        menu.addItem(delayedItem)

        let repeatItem = NSMenuItem(
            title: "重复上次选区截屏\(shortcutSuffix(for: .repeatLastCapture))",
            action: #selector(onSelectRepeatLastCapture),
            keyEquivalent: ""
        )
        repeatItem.target = self
        repeatItem.isEnabled = lastCaptureSelection != nil && !isBusy && overlayController == nil
        menu.addItem(repeatItem)
    }

    private func addPinAndHistoryItems(to menu: NSMenu, screenCapGranted: Bool) {
        let pastePinItem = NSMenuItem(
            title: "剪贴板贴图\(shortcutSuffix(for: .pasteToPin))",
            action: #selector(onSelectPasteToPin),
            keyEquivalent: ""
        )
        pastePinItem.target = self
        menu.addItem(pastePinItem)

        if !screenCapGranted {
            let legacyItem = NSMenuItem(title: "备用：仅扫码登录（免录屏权限）", action: #selector(onSelectLegacyLogin), keyEquivalent: "")
            legacyItem.target = self
            legacyItem.isEnabled = !isBusy && overlayController == nil
            menu.addItem(legacyItem)
        }

        let pinCount = PinWindowManager.shared.count
        if pinCount > 0 {
            let hidden = PinWindowManager.shared.areAllHidden
            let hideKey = prefs.toggleHidePinsHotKey.map { " · \($0.displayString)" } ?? ""
            let hideTitle = hidden
                ? "显示全部桌面贴图（\(pinCount) 张\(hideKey)）"
                : "隐藏全部桌面贴图（\(pinCount) 张\(hideKey)）"
            let toggleHideItem = NSMenuItem(title: hideTitle, action: #selector(onToggleHideAllPins), keyEquivalent: "")
            toggleHideItem.target = self
            menu.addItem(toggleHideItem)

            let ctCount = PinWindowManager.shared.clickThroughCount
            let toggleCTItem = NSMenuItem(
                title: "切换全部贴图鼠标穿透\(shortcutSuffix(for: .toggleClickThroughPins))",
                action: #selector(onToggleClickThroughPins),
                keyEquivalent: ""
            )
            toggleCTItem.target = self
            menu.addItem(toggleCTItem)
            if ctCount > 0 {
                let disableCTItem = NSMenuItem(
                    title: "取消全部鼠标穿透（\(ctCount) 张）",
                    action: #selector(onDisableAllClickThrough),
                    keyEquivalent: ""
                )
                disableCTItem.target = self
                menu.addItem(disableCTItem)
            }

            let closePinsItem = NSMenuItem(
                title: "关闭全部桌面贴图（\(pinCount) 张）\(shortcutSuffix(for: .closeAllPins))",
                action: #selector(onCloseAllPins),
                keyEquivalent: ""
            )
            closePinsItem.target = self
            menu.addItem(closePinsItem)
        }

        // In-memory screenshot history submenu
        if !captureHistory.isEmpty {
            let historyMenu = NSMenu()
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm:ss"
            for (idx, entry) in captureHistory.entries.enumerated() {
                let title = "\(idx + 1). \(fmt.string(from: entry.timestamp))  (\(entry.renderedImage.width)×\(entry.renderedImage.height))"
                let item = HistoryMenuItem(title: title, action: #selector(HistoryMenuItem.repin), keyEquivalent: "")
                item.target = item
                item.onRepin = { [weak self, id = entry.id] in self?.repinHistory(id: id) }
                historyMenu.addItem(item)
            }
            historyMenu.addItem(.separator())
            let clearItem = NSMenuItem(title: "清空截图历史", action: #selector(onClearHistory), keyEquivalent: "")
            clearItem.target = self
            historyMenu.addItem(clearItem)

            let historyRoot = NSMenuItem(title: "最近截图（\(captureHistory.count)）", action: nil, keyEquivalent: "")
            historyRoot.submenu = historyMenu
            menu.addItem(historyRoot)
        }
    }

    private func addChatMenu(to menu: NSMenu) {
        let chatMenu = NSMenu()
        for chat in prefs.allChatOptions {
            let item = NSMenuItem(title: chat, action: #selector(onSelectChat(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = chat
            item.state = (chat == prefs.targetChat) ? .on : .off
            chatMenu.addItem(item)
        }
        chatMenu.addItem(.separator())
        let customChatItem = NSMenuItem(title: "自定义会话…", action: #selector(onOpenCustomChat), keyEquivalent: "")
        customChatItem.target = self
        chatMenu.addItem(customChatItem)

        let chatRoot = NSMenuItem(title: "传话会话（\(prefs.targetChat)）", action: nil, keyEquivalent: "")
        chatRoot.submenu = chatMenu
        menu.addItem(chatRoot)
    }

    private func addSettingsItems(to menu: NSMenu) {
        let prefsItem = NSMenuItem(
            title: "偏好设置…\(shortcutSuffix(for: .openPreferences))",
            action: #selector(onOpenSettings),
            keyEquivalent: ","
        )
        prefsItem.target = self
        menu.addItem(prefsItem)

        let updateTitle: String
        if let rel = UpdateManager.shared.availableRelease {
            updateTitle = "发现新版本 \(rel.version.displayString)…"
        } else {
            updateTitle = "检查更新…"
        }
        let updateItem = NSMenuItem(title: updateTitle, action: #selector(onCheckForUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)
    }

    private func addPermissionAndQuitItems(to menu: NSMenu, screenCapGranted: Bool) {
        let axTrusted = AXHelper.isAccessibilityTrusted()
        if axTrusted && screenCapGranted {
            let readyItem = NSMenuItem(title: "通行证：权限已全部就绪", action: nil, keyEquivalent: "")
            readyItem.isEnabled = false
            menu.addItem(readyItem)
        } else {
            if !axTrusted {
                let axItem = NSMenuItem(title: "辅助功能权限：未开启（点此去开启）", action: #selector(onCheckAccessibility), keyEquivalent: "")
                axItem.target = self
                menu.addItem(axItem)
            }
            if !screenCapGranted {
                let screenCapItem = NSMenuItem(title: "屏幕录制权限：未开启（点此去开启）", action: #selector(onCheckScreenRecording), keyEquivalent: "")
                screenCapItem.target = self
                menu.addItem(screenCapItem)
            }
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 企微登录助手", action: #selector(onQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func ensureSettingsController() -> SettingsWindowController {
        if let existing = settingsController {
            return existing
        }
        let controller = SettingsWindowController(
            prefs: prefs,
            hotKeyManager: hotKeyManager,
            historyCountProvider: { [weak self] in self?.captureHistory.count ?? 0 },
            onClearHistory: { [weak self] in
                self?.captureHistory.clear()
                if let menu = self?.statusItem.menu {
                    self?.rebuildMenu(menu)
                }
            },
            onDisplayModeChange: { [weak self] mode in
                self?.applyDisplayMode(mode) ?? false
            },
            onSettingsChanged: { [weak self] in
                guard let self else { return }
                self.syncTrafficLightGuard()
                if let menu = self.statusItem.menu {
                    self.rebuildMenu(menu)
                }
            },
            tryBeginWeComLocate: { [weak self] in
                guard let self, !self.isBusy else { return false }
                self.isTestingChat = true
                return true
            },
            endWeComLocate: { [weak self] in
                self?.isTestingChat = false
            }
        )
        settingsController = controller
        return controller
    }

    @objc private func onSelectSmartCapture() { triggerSmartCapture(mode: .smart) }
    @objc private func onSelectCaptureOnly() { triggerSmartCapture(mode: .captureOnly) }
    @objc private func onSelectCaptureAndCopy() { triggerSmartCapture(mode: .autoCopy) }
    @objc private func onSelectCaptureAndPin() { triggerSmartCapture(mode: .autoPin) }
    @objc private func onSelectDelayedCapture() { triggerDelayedCapture() }
    @objc private func onSelectRepeatLastCapture() { triggerRepeatLastCapture() }
    @objc private func onSelectPasteToPin() { triggerPasteToPin() }
    @objc private func onSelectLegacyLogin() { triggerLegacyQRLogin() }
    @objc private func onToggleHideAllPins() { triggerToggleHidePins() }
    @objc private func onToggleClickThroughPins() { triggerToggleClickThroughPins() }
    @objc private func onDisableAllClickThrough() { PinWindowManager.shared.disableAllClickThrough() }
    @objc private func onCloseAllPins() { PinWindowManager.shared.closeAll() }

    private func repinHistory(id: UUID) {
        guard let entry = captureHistory.entries.first(where: { $0.id == id }) else { return }
        let screenFrame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let size = entry.selectionRect.size
        let origin = NSPoint(
            x: round(screenFrame.midX - size.width * 0.5),
            y: round(screenFrame.midY - size.height * 0.5)
        )
        pinImage(entry.renderedImage, screenRect: CGRect(origin: origin, size: size), sourceText: nil)
    }

    @objc private func onClearHistory() {
        captureHistory.clear()
        statusText = "状态：已清空截图历史"
        flashIcon("trash")
    }

    @objc private func onSelectChat(_ sender: NSMenuItem) {
        guard let chat = sender.representedObject as? String else { return }
        prefs.targetChat = chat
    }

    @objc private func onOpenCustomChat() {
        ensureSettingsController().showAndFocus(focusCustomChat: true)
    }

    @objc private func onOpenSettings() {
        ensureSettingsController().showAndFocus(focusCustomChat: false)
    }

    @objc private func onCheckForUpdates() {
        UpdateManager.shared.checkForUpdates(interactive: true)
    }

    @objc private func onCheckAccessibility() {
        if !AXHelper.isAccessibilityTrusted() {
            promptAccessibilityPermission()
            SystemPrivacySettings.openAccessibilitySettings()
        }
    }

    @objc private func onCheckScreenRecording() {
        if !ScreenCaptureService.hasScreenRecordingPermission() {
            ScreenCaptureService.requestScreenRecordingPermission()
            SystemPrivacySettings.openScreenRecordingSettings()
        }
    }

    @objc private func onQuit() {
        NSApplication.shared.terminate(nil)
    }

    private func promptAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - Clipboard Paste to Pin & Hide Toggle

    private func triggerPasteToPin() {
        guard let item = ClipboardPinService.readCurrentPasteboard() else {
            statusText = "剪贴板为空或无支持的内容"
            flashIcon("exclamationmark.circle")
            Notifier.shared.notify(
                title: "无法从剪贴板贴图",
                body: "剪贴板中未检测到图片、图片文件、色值或文本。"
            )
            return
        }

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let size = item.logicalSize
        var x = round(mouse.x - size.width * 0.5)
        var y = round(mouse.y - size.height * 0.5)
        if let frame = screen?.visibleFrame {
            x = min(max(frame.minX + 8, x), frame.maxX - size.width - 8)
            y = min(max(frame.minY + 8, y), frame.maxY - size.height - 8)
        }
        pinImage(item.image, screenRect: CGRect(origin: CGPoint(x: x, y: y), size: size), sourceText: item.sourceText)
        statusText = "状态：已将剪贴板内容钉在桌面"
        flashIcon("pin.fill")
    }

    private func triggerToggleHidePins() {
        guard PinWindowManager.shared.count > 0 else { return }
        PinWindowManager.shared.toggleHideAll()
        statusText = PinWindowManager.shared.areAllHidden ? "状态：已隐藏全部贴图" : "状态：已恢复显示全部贴图"
        flashIcon(PinWindowManager.shared.areAllHidden ? "eye.slash" : "eye")
    }

    private func triggerToggleClickThroughPins() {
        guard PinWindowManager.shared.count > 0 else { return }
        let enabled = PinWindowManager.shared.toggleAllClickThrough()
        statusText = enabled ? "状态：已开启全部贴图鼠标穿透" : "状态：已取消全部贴图鼠标穿透"
        flashIcon(enabled ? "hand.tap.fill" : "hand.tap")
    }

    private func triggerDelayedCapture() {
        if delayedCountdownRemaining > 0 {
            cancelDelayedCapture()
            statusText = "状态：已取消延时截屏"
            setStatusIcon("qrcode.viewfinder", tooltip: "企微登录助手")
            return
        }
        guard !isBusy, overlayController == nil else { return }
        guard ScreenCaptureService.hasScreenRecordingPermission() else {
            ScreenCaptureService.requestScreenRecordingPermission()
            statusText = "状态：需要屏幕录制权限"
            flashIcon("exclamationmark.triangle")
            return
        }
        delayedCountdownRemaining = prefs.delayedCaptureSeconds
        scheduleDelayedTick()
    }

    private func scheduleDelayedTick() {
        delayedCaptureWorkItem?.cancel()
        guard delayedCountdownRemaining > 0 else {
            triggerSmartCapture(mode: .captureOnly)
            return
        }
        statusText = "延时截屏：\(delayedCountdownRemaining)s…"
        setStatusIcon("timer", tooltip: statusText)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.delayedCountdownRemaining -= 1
            self.scheduleDelayedTick()
        }
        delayedCaptureWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func cancelDelayedCapture() {
        delayedCaptureWorkItem?.cancel()
        delayedCaptureWorkItem = nil
        delayedCountdownRemaining = 0
    }

    private func triggerRepeatLastCapture() {
        guard let last = lastCaptureSelection else {
            statusText = "还没有可重复的上次截图选区"
            flashIcon("exclamationmark.circle")
            Notifier.shared.notify(title: "无法重复上次截屏", body: "请先完成一次普通框选截图。")
            return
        }
        triggerSmartCapture(mode: .captureOnly, initialSelection: last)
    }

    private func pinImage(_ image: CGImage, screenRect: CGRect, sourceText: String?) {
        PinWindowManager.shared.pin(
            image: image,
            screenRect: screenRect,
            sourceText: sourceText,
            doubleClickActionProvider: { [weak self] in
                self?.prefs.pinDoubleClickAction ?? .close
            },
            onCopy: { [weak self] img in
                self?.copyImageToPasteboard(img)
            },
            onCopyText: { [weak self] text in
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                self?.statusText = "状态：已复制原文本"
                self?.flashIcon("checkmark.circle")
            },
            onOCR: { [weak self] img in
                self?.performOCRAndCopy(img)
            },
            onSave: { [weak self] img in
                self?.saveImageWithPanel(img)
            },
            onQuickSave: { [weak self] img in
                self?.saveImageQuick(img)
            }
        )
    }

    // MARK: - Unified Smart Capture

    private func triggerSmartCapture(
        mode: CaptureOverlayMode = .smart,
        initialSelection: (displayID: CGDirectDisplayID, rect: CGRect)? = nil
    ) {
        cancelDelayedCapture()
        guard !isBusy, overlayController == nil else { return }

        guard ScreenCaptureService.hasScreenRecordingPermission() else {
            ScreenCaptureService.requestScreenRecordingPermission()
            statusText = "状态：需要屏幕录制权限"
            flashIcon("exclamationmark.triangle")
            Notifier.shared.notify(
                title: "需要屏幕录制权限",
                body: "请在系统设置 → 隐私与安全性 → 屏幕录制中勾选「企微登录助手」，或在助手菜单中选择「备用：仅扫码登录（免录屏权限）」。"
            )
            return
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let previousFrontApp = (frontApp?.processIdentifier == ProcessInfo.processInfo.processIdentifier) ? nil : frontApp

        isRunning = true
        resetIconWorkItem?.cancel()
        loginCapsule.hide()
        setStatusIcon("hourglass", tooltip: "正在准备框选")
        Task { [weak self] in
            guard let self else { return }
            defer { self.isRunning = false }
            do {
                let displays = try await ScreenCaptureService.captureAllDisplays()
                let windowRects = WindowSnapProvider.snapshotWindowsByDisplay(displays: displays)
                let primaryHeight = WindowSnapProvider.primaryDisplayHeight()
                self.overlayController = SelectionOverlayController(
                    displays: displays,
                    windowRectsByDisplay: windowRects,
                    primaryDisplayHeight: primaryHeight,
                    enableAXElementSnap: self.prefs.enableAXElementSnap,
                    historyStore: self.captureHistory,
                    allowedHosts: self.prefs.allowedHostsSet,
                    autoLoginOnQR: self.prefs.autoLoginOnQR,
                    mode: mode,
                    initialSelection: initialSelection,
                    onComplete: { [weak self] action in
                        guard let self else { return }
                        self.overlayController = nil
                        self.setStatusIcon("qrcode.viewfinder", tooltip: "企微登录助手")
                        self.handleOverlayAction(action, previousFrontApp: previousFrontApp)
                    }
                )
                self.setStatusIcon("viewfinder", tooltip: "拖动框选 / 单击吸附窗口，按 Esc 取消")
            } catch {
                let safeMsg = URLValidator.redactSensitive(error.localizedDescription)
                self.statusText = "失败：\(String(safeMsg.prefix(40)))"
                self.flashIcon("exclamationmark.triangle")
                Notifier.shared.notify(title: "无法启动框选", body: safeMsg)
            }
        }
    }

    private func handleOverlayAction(_ action: OverlayAction, previousFrontApp: NSRunningApplication?) {
        switch action {
        case .cancel:
            break

        case .weComLogin(let url, let screenRect):
            startBackgroundWeComLogin(url: url, previousFrontApp: previousFrontApp, screenRect: screenRect)

        case .trustHostAndLogin(let url, let host, let screenRect):
            prefs.addAllowedHost(host)
            settingsController?.reloadPreferences()
            if let menu = statusItem.menu {
                rebuildMenu(menu)
            }
            startBackgroundWeComLogin(url: url, previousFrontApp: previousFrontApp, screenRect: screenRect)

        case .copyColor(let text):
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            statusText = "状态：已复制色值 \(text)"
            flashIcon("eyedropper.halffull")

        case .pin(let image, let screenRect, let historyEntry):
            if let entry = historyEntry {
                captureHistory.record(entry, isWeComQR: false)
                lastCaptureSelection = (displayID: entry.displayID, rect: entry.selectionRect)
            }
            pinImage(image, screenRect: screenRect, sourceText: nil)
            statusText = "状态：已钉在桌面"
            flashIcon("pin.fill")

        case .copyImage(let image, let historyEntry):
            if let entry = historyEntry {
                captureHistory.record(entry, isWeComQR: false)
                lastCaptureSelection = (displayID: entry.displayID, rect: entry.selectionRect)
            }
            copyImageToPasteboard(image)

        case .ocr(let image, let historyEntry):
            if let entry = historyEntry {
                captureHistory.record(entry, isWeComQR: false)
                lastCaptureSelection = (displayID: entry.displayID, rect: entry.selectionRect)
            }
            performOCRAndCopy(image)

        case .save(let image, let historyEntry):
            if let entry = historyEntry {
                captureHistory.record(entry, isWeComQR: false)
                lastCaptureSelection = (displayID: entry.displayID, rect: entry.selectionRect)
            }
            saveImageWithPanel(image)

        case .quickSave(let image, let historyEntry):
            if let entry = historyEntry {
                captureHistory.record(entry, isWeComQR: false)
                lastCaptureSelection = (displayID: entry.displayID, rect: entry.selectionRect)
            }
            saveImageQuick(image)
        }
    }

    private func startBackgroundWeComLogin(
        url: String,
        previousFrontApp: NSRunningApplication?,
        screenRect: CGRect,
        promptedConfirmHosts: Set<String> = []
    ) {
        guard !isBusy else {
            statusText = "状态：当前正在处理企微操作，请稍后再试"
            flashIcon("exclamationmark.triangle")
            Notifier.shared.notify(
                title: "暂无法启动登录",
                body: "当前正在处理企微操作，请稍后再试。"
            )
            return
        }
        guard AXHelper.isAccessibilityTrusted() else {
            promptAccessibilityPermission()
            statusText = "状态：缺少辅助功能权限"
            flashIcon("exclamationmark.triangle")
            Notifier.shared.notify(
                title: "需要辅助功能权限",
                body: "请在系统设置中为「企微登录助手」开启辅助功能权限后重试。"
            )
            return
        }
        isRunning = true
        loginCapsule.show(.loading, screenRect: screenRect)
        statusText = "状态：正在后台认证..."
        setStatusIcon("hourglass", tooltip: "正在后台完成企微认证...")
        let options = currentLoginOptions()
        let previousFrontAppPID = previousFrontApp?.processIdentifier
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.runBackgroundWeComLogin(
                rawURL: url,
                options: options,
                previousFrontAppPID: previousFrontAppPID,
                promptedConfirmHosts: promptedConfirmHosts
            )
        }
    }

    // MARK: - Legacy Interactive QR Login (Accessibility-Only Fallback)

    private func triggerLegacyQRLogin() {
        guard !isBusy, overlayController == nil else { return }

        guard AXHelper.isAccessibilityTrusted() else {
            promptAccessibilityPermission()
            statusText = "状态：缺少辅助功能权限"
            flashIcon("exclamationmark.triangle")
            Notifier.shared.notify(
                title: "需要辅助功能权限",
                body: "请在系统设置中为「企微登录助手」开启辅助功能权限后重试。"
            )
            return
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let previousFrontAppPID = (frontApp?.processIdentifier == ProcessInfo.processInfo.processIdentifier)
            ? nil
            : frontApp?.processIdentifier

        isRunning = true
        loginCapsule.hide()
        statusText = "状态：请框选登录二维码..."
        setStatusIcon("hourglass", tooltip: "正在识别二维码并后台认证...")

        let options = currentLoginOptions()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let rawURL = try QRScanner.captureAndDecodeInteractive()
                DispatchQueue.main.async {
                    self.loginCapsule.show(.loading)
                    self.statusText = "状态：正在后台认证..."
                }
                self.runBackgroundWeComLogin(
                    rawURL: rawURL,
                    options: options,
                    previousFrontAppPID: previousFrontAppPID,
                    promptedConfirmHosts: []
                )
            } catch QRScannerError.captureCancelled {
                DispatchQueue.main.async {
                    self.isRunning = false
                    self.statusText = "状态：就绪"
                    self.setStatusIcon("qrcode.viewfinder", tooltip: "企微登录助手")
                }
            } catch {
                let safeMsg = URLValidator.redactSensitive(error.localizedDescription)
                DispatchQueue.main.async {
                    self.isRunning = false
                    self.statusText = "失败：\(String(safeMsg.prefix(40)))"
                    self.flashIcon("exclamationmark.triangle")
                    self.loginCapsule.show(LoginFeedback(error: error))
                    Notifier.shared.notify(title: "未完成认证", body: safeMsg)
                }
            }
        }
    }

    private func currentLoginOptions() -> LoginOptions {
        LoginOptions(
            targetChat: prefs.targetChat,
            dryRun: false,
            autoConfirm: prefs.autoConfirm,
            closeConfirmWindow: prefs.closeConfirmWindow,
            restoreChat: prefs.restoreChat,
            stealthHideWeCom: prefs.autoConfirm,
            keepWeComHiddenAfter: prefs.autoConfirm ? prefs.keepHiddenAfter : false,
            allowedQRHosts: prefs.allowedHostsSet,
            trustedConfirmHosts: prefs.effectiveTrustedConfirmHosts
        )
    }

    private nonisolated func runBackgroundWeComLogin(
        rawURL: String,
        options: LoginOptions,
        previousFrontAppPID: pid_t?,
        promptedConfirmHosts: Set<String>
    ) {
        do {
            let report = try WeComDriver.executeBackgroundLogin(
                url: rawURL,
                options: options
            )
            let sec = String(format: "%.1fs", Double(report.confirmElapsedMs) / 1000.0)
            let feedback = LoginFeedback(report: report)
            DispatchQueue.main.async {
                self.isRunning = false
                self.statusText = "上次：\(report.systemPrompt) (\(sec))"
                self.flashIcon("checkmark.circle")
                self.loginCapsule.show(feedback)
                if feedback.shouldNotify {
                    Notifier.shared.notify(
                        title: report.confirmed ? "已提交登录确认" : "确认页已打开",
                        body: report.takeoverNotice ?? "已打开「\(report.systemPrompt)」确认页，请在企业微信窗口中手动确认。"
                    )
                }
            }
        } catch {
            let safeMsg = URLValidator.redactSensitive(error.localizedDescription)
            let untrustedHost = (error as? WeComDriverError)?.untrustedConfirmHost
            DispatchQueue.main.async {
                self.isRunning = false
                if let host = untrustedHost,
                   !promptedConfirmHosts.contains(host),
                   !self.isShowingConfirmHostPrompt,
                   !URLValidator.hostMatches(host, allowedPatterns: self.prefs.effectiveTrustedConfirmHosts) {
                    self.promptTrustConfirmHostAndRetry(
                        host: host,
                        rawURL: rawURL,
                        previousFrontAppPID: previousFrontAppPID,
                        promptedConfirmHosts: promptedConfirmHosts
                    )
                    return
                }
                self.statusText = "失败：\(String(safeMsg.prefix(40)))"
                self.flashIcon("exclamationmark.triangle")
                self.loginCapsule.show(LoginFeedback(error: error))
                Notifier.shared.notify(title: "未完成认证", body: safeMsg)
            }
        }
    }

    private func promptTrustConfirmHostAndRetry(
        host: String,
        rawURL: String,
        previousFrontAppPID: pid_t?,
        promptedConfirmHosts: Set<String>
    ) {
        let scanFrame = loginCapsule.scanScreenFrame
        loginCapsule.hide()
        isShowingConfirmHostPrompt = true
        statusText = "等待确认信任域名：\(host)"
        setStatusIcon("exclamationmark.shield", tooltip: "确认页域名未在信任列表中：\(host)")

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "是否信任此确认页域名？"
        alert.informativeText = """
        企业微信的登录确认页落在了以下域名：

        \(host)

        出于安全考虑，软件默认仅自动点击已知信任域名的确认按钮。
        如果确认这是您所在组织的企业单点登录 / 认证域名，点击「信任并重试」后会将其加入「确认页信任域名」（同时保留原有信任域名）并立即重试本次登录。
        """

        let trustButton = alert.addButton(withTitle: "信任并重试")
        trustButton.keyEquivalent = "" // Require explicit click so stray Return keypresses while typing never auto-trust
        let cancelButton = alert.addButton(withTitle: "取消")
        cancelButton.keyEquivalent = "\u{1b}"

        alert.layout()
        alert.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        isShowingConfirmHostPrompt = false

        let previousApp = previousFrontAppPID.flatMap { pid -> NSRunningApplication? in
            pid == ProcessInfo.processInfo.processIdentifier ? nil : NSRunningApplication(processIdentifier: pid)
        }
        previousApp?.activate()

        if response == .alertFirstButtonReturn {
            prefs.addTrustedConfirmHost(host)
            settingsController?.reloadPreferences()
            if let menu = statusItem.menu {
                rebuildMenu(menu)
            }
            startBackgroundWeComLogin(
                url: rawURL,
                previousFrontApp: previousApp,
                screenRect: scanFrame,
                promptedConfirmHosts: promptedConfirmHosts.union([host])
            )
        } else {
            statusText = "已取消：未信任确认页域名 \(host)"
            flashIcon("exclamationmark.triangle")
        }
    }

    // MARK: - Image / OCR / Clipboard / Save Helpers

    private func copyImageToPasteboard(_ cgImage: CGImage) {
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([nsImage])
        statusText = "状态：已复制截图到剪贴板"
        flashIcon("checkmark.circle")
    }

    private func performOCRAndCopy(_ cgImage: CGImage) {
        statusText = "状态：正在离线识别文字..."
        setStatusIcon("text.viewfinder", tooltip: "正在识别文字...")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let text = try TextRecognizer.recognizeText(from: cgImage)
                let count = text.count
                DispatchQueue.main.async {
                    guard let self else { return }
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                    self.statusText = "状态：已识别并复制 \(count) 字"
                    self.flashIcon("checkmark.circle")
                    Notifier.shared.notify(
                        title: "已识别并复制 \(count) 字",
                        body: "识别结果已写入剪贴板（为保护隐私，通知不显示正文）。"
                    )
                }
            } catch {
                let safeMsg = URLValidator.redactSensitive(error.localizedDescription)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.statusText = "OCR：\(String(safeMsg.prefix(36)))"
                    self.flashIcon("exclamationmark.triangle")
                    Notifier.shared.notify(title: "未识别到文字", body: safeMsg)
                }
            }
        }
    }

    private func encodeImage(_ cgImage: CGImage, format: CaptureImageFormat) -> Data? {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        switch format {
        case .png:
            return rep.representation(using: .png, properties: [:])
        case .jpeg:
            return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.90])
        }
    }

    private func saveImageWithPanel(_ cgImage: CGImage) {
        let format = prefs.defaultSaveFormat
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let defaultName = "截图-\(formatter.string(from: Date())).\(format.fileExtension)"

        let panel = NSSavePanel()
        panel.allowedContentTypes = format == .jpeg ? [.jpeg, .png] : [.png, .jpeg]
        panel.nameFieldStringValue = defaultName
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: prefs.quickSaveDirectoryPath)
        NSApp.activate(ignoringOtherApps: true)

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let ext = url.pathExtension.lowercased()
        let actualFormat: CaptureImageFormat = (ext == "jpg" || ext == "jpeg") ? .jpeg : .png
        guard let data = encodeImage(cgImage, format: actualFormat) else {
            Notifier.shared.notify(title: "保存失败", body: "图片编码失败。")
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            statusText = "已保存：\(url.lastPathComponent)"
            flashIcon("checkmark.circle")
        } catch {
            Notifier.shared.notify(title: "保存失败", body: error.localizedDescription)
        }
    }

    private func saveImageQuick(_ cgImage: CGImage) {
        let format = prefs.defaultSaveFormat
        let dirURL = URL(fileURLWithPath: prefs.quickSaveDirectoryPath, isDirectory: true)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        } catch {
            Notifier.shared.notify(title: "快速保存失败", body: "无法创建目录：\(error.localizedDescription)")
            return
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let baseName = "截图-\(formatter.string(from: Date()))"
        var targetURL = dirURL.appendingPathComponent("\(baseName).\(format.fileExtension)")
        var suffix = 2
        while fm.fileExists(atPath: targetURL.path) && suffix < 1000 {
            targetURL = dirURL.appendingPathComponent("\(baseName)-\(suffix).\(format.fileExtension)")
            suffix += 1
        }

        guard let data = encodeImage(cgImage, format: format) else {
            Notifier.shared.notify(title: "快速保存失败", body: "图片编码失败。")
            return
        }
        do {
            try data.write(to: targetURL, options: .atomic)
            statusText = "已快存：\(targetURL.lastPathComponent)"
            flashIcon("checkmark.circle")
            Notifier.shared.notify(
                title: "已快速保存",
                body: "\(targetURL.lastPathComponent)"
            )
        } catch {
            Notifier.shared.notify(title: "快速保存失败", body: error.localizedDescription)
        }
    }

    // MARK: - Status Icon

    private func setStatusIcon(_ symbolName: String, tooltip: String) {
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip)
            image?.isTemplate = true
            button.image = image
            button.toolTip = tooltip
        }
    }

    private func flashIcon(_ symbolName: String) {
        resetIconWorkItem?.cancel()
        setStatusIcon(symbolName, tooltip: statusText)
        let work = DispatchWorkItem { [weak self] in
            self?.setStatusIcon("qrcode.viewfinder", tooltip: "企微登录助手")
        }
        resetIconWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
