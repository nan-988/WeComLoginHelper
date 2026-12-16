import AppKit
import ApplicationServices
import Foundation
import WeComLoginCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let prefs = AppPreferences.shared
    private var statusItem: NSStatusItem!
    private var hotKeyManager: HotKeyManager!
    private var settingsController: SettingsWindowController?
    private var isRunning = false
    private var statusText = "状态：就绪"
    private var resetIconWorkItem: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Notifier.shared.requestAuthorization()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setStatusIcon("qrcode.viewfinder", tooltip: "企微登录助手")

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        hotKeyManager = HotKeyManager { [weak self] in
            self?.triggerLogin()
        }
        if !hotKeyManager.register(prefs.hotKey) {
            statusText = "⚠️ 快捷键 \(prefs.hotKey.displayString) 冲突，请在偏好设置修改"
            Notifier.shared.notify(
                title: "快捷键注册冲突",
                body: "「\(prefs.hotKey.displayString)」已被其他应用占用，请在偏好设置中更换。"
            )
        }
        rebuildMenu(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu(menu)
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let statusMenuItem = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        let loginTitle = isRunning ? "正在后台认证..." : "框选二维码登录（\(prefs.hotKey.displayString)）"
        let loginItem = NSMenuItem(title: loginTitle, action: #selector(onSelectLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.isEnabled = !isRunning
        menu.addItem(loginItem)

        menu.addItem(.separator())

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

        let chatRoot = NSMenuItem(title: "发送会话（\(prefs.targetChat)）", action: nil, keyEquivalent: "")
        chatRoot.submenu = chatMenu
        menu.addItem(chatRoot)

        let prefsItem = NSMenuItem(title: "偏好设置…（快捷键/会话/行为）", action: #selector(onOpenSettings), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)

        let trusted = AXHelper.isAccessibilityTrusted()
        let axTitle = trusted ? "辅助功能权限：✅ 已授权" : "辅助功能权限：⚠️ 未授权（点击授权）"
        let axItem = NSMenuItem(title: axTitle, action: #selector(onCheckAccessibility), keyEquivalent: "")
        axItem.target = self
        menu.addItem(axItem)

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
            onSettingsChanged: { [weak self] in
                guard let self, let menu = self.statusItem.menu else { return }
                self.rebuildMenu(menu)
            }
        )
        settingsController = controller
        return controller
    }

    @objc private func onSelectLogin() {
        triggerLogin()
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

    @objc private func onCheckAccessibility() {
        if !AXHelper.isAccessibilityTrusted() {
            promptAccessibilityPermission()
        }
    }

    @objc private func onQuit() {
        NSApplication.shared.terminate(nil)
    }

    private func promptAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func triggerLogin() {
        guard !isRunning else { return }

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
        statusText = "状态：请框选登录二维码..."
        setStatusIcon("hourglass", tooltip: "正在识别二维码并后台认证...")

        let options = LoginOptions(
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

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let rawURL = try QRScanner.captureAndDecodeInteractive()
                DispatchQueue.main.async {
                    self.statusText = "状态：正在后台认证..."
                }
                let report = try WeComDriver.executeBackgroundLogin(
                    url: rawURL,
                    options: options
                )
                let sec = String(format: "%.1fs", Double(report.confirmElapsedMs) / 1000.0)
                let title = report.confirmed ? "已提交登录确认" : "确认页已打开"
                let body = report.confirmed
                    ? "已提交「\(report.systemPrompt)」确认（耗时 \(sec)），请在原浏览器查看登录结果。"
                    : "已打开「\(report.systemPrompt)」确认页，请在企业微信窗口中手动确认。"
                DispatchQueue.main.async {
                    self.isRunning = false
                    self.statusText = "上次：\(report.systemPrompt) (\(sec))"
                    self.flashIcon("checkmark.circle")
                    Notifier.shared.notify(title: title, body: body)
                }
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
                    Notifier.shared.notify(title: "未完成认证", body: safeMsg)
                }
            }
        }
    }

    private func setStatusIcon(_ symbolName: String, tooltip: String) {
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip)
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

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
