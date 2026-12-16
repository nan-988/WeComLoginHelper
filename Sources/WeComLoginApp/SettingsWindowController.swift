import AppKit
import ApplicationServices
import Foundation
import ServiceManagement
import WeComLoginCore

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let prefs: AppPreferences
    private let hotKeyManager: HotKeyManager
    private let onSettingsChanged: () -> Void

    private var chatPopup: NSPopUpButton!
    private var customChatField: NSTextField!
    private var chatStatusLabel: NSTextField!

    private var shortcutButton: NSButton!
    private var shortcutStatusLabel: NSTextField!
    private var isRecordingShortcut = false
    private var keyMonitor: Any?

    private var autoConfirmCheck: NSButton!
    private var autoConfirmHintLabel: NSTextField!
    private var closeWindowCheck: NSButton!
    private var restoreChatCheck: NSButton!
    private var keepHiddenCheck: NSButton!
    private var launchAtLoginCheck: NSButton!
    private var launchStatusLabel: NSTextField!

    private var hostsField: NSTextField!
    private var confirmHostsField: NSTextField!
    private var hostsStatusLabel: NSTextField!
    private var axStatusLabel: NSTextField!

    init(
        prefs: AppPreferences,
        hotKeyManager: HotKeyManager,
        onSettingsChanged: @escaping () -> Void
    ) {
        self.prefs = prefs
        self.hotKeyManager = hotKeyManager
        self.onSettingsChanged = onSettingsChanged

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 640),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "企微登录助手 · 偏好设置"
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self
        setupUI()
        fitWindowToContent()
        refreshUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showAndFocus(focusCustomChat: Bool = false) {
        refreshUI()
        fitWindowToContent()
        NSApp.activate()
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if focusCustomChat {
            window?.makeFirstResponder(customChatField)
        }
    }

    func windowWillClose(_ notification: Notification) {
        stopRecordingShortcut(restorePrevious: true)
    }

    // MARK: - UI Setup

    private func setupUI() {
        guard let contentView = window?.contentView else { return }

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            root.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -18)
        ])

        // 1. Target Chat
        root.addArrangedSubview(makeSectionLabel("1. 目标会话（仅建议使用「文件传输助手」等本人可见会话）"))

        chatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        chatPopup.target = self
        chatPopup.action = #selector(onChatPopupChanged)
        chatPopup.widthAnchor.constraint(equalToConstant: 250).isActive = true

        let testBtn = makeButton("测试定位", action: #selector(onTestChat))
        let chatRow1 = makeRow([makeFieldLabel("当前会话:"), chatPopup, testBtn])
        root.addArrangedSubview(chatRow1)

        customChatField = NSTextField()
        customChatField.placeholderString = "输入本人可见会话名（勿填同事或群聊）"
        customChatField.widthAnchor.constraint(equalToConstant: 270).isActive = true
        let applyChatBtn = makeButton("应用会话", action: #selector(onApplyCustomChat))
        let chatRow2 = makeRow([makeFieldLabel("自定义:"), customChatField, applyChatBtn])
        root.addArrangedSubview(chatRow2)

        chatStatusLabel = makeHintLabel("")
        root.addArrangedSubview(chatStatusLabel)

        root.addArrangedSubview(makeSeparator())

        // 2. Global Hotkey
        root.addArrangedSubview(makeSectionLabel("2. 全局快捷键"))
        shortcutButton = NSButton(title: prefs.hotKey.displayString, target: self, action: #selector(onToggleRecordShortcut))
        shortcutButton.bezelStyle = .rounded
        shortcutButton.widthAnchor.constraint(equalToConstant: 200).isActive = true
        let resetHkBtn = makeButton("恢复默认 (⌥⇧L)", action: #selector(onResetShortcut))
        root.addArrangedSubview(makeRow([makeFieldLabel("触发热键:"), shortcutButton, resetHkBtn]))

        shortcutStatusLabel = makeHintLabel("点击按钮后按下任意组合键（需含 ⌘ / ⌥ / ⌃）")
        root.addArrangedSubview(shortcutStatusLabel)

        root.addArrangedSubview(makeSeparator())

        // 3. Behavior Switches
        root.addArrangedSubview(makeSectionLabel("3. 行为与自动化"))
        autoConfirmCheck = makeCheckbox("自动点击确认登录（无感提交）", action: #selector(onToggleOption(_:)))
        autoConfirmHintLabel = makeHintLabel("关闭后仍会向目标会话发送完整链接并打开确认页，交由您手动确认。")
        closeWindowCheck = makeCheckbox("认证提交后自动关闭企微确认窗口", action: #selector(onToggleOption(_:)))
        restoreChatCheck = makeCheckbox("完成后恢复企微原聊天会话", action: #selector(onToggleOption(_:)))
        keepHiddenCheck = makeCheckbox("完成后保持企微隐藏（减少切屏干扰）", action: #selector(onToggleOption(_:)))
        launchAtLoginCheck = makeCheckbox("开机自动启动", action: #selector(onToggleLaunchAtLogin))
        launchStatusLabel = makeHintLabel("")

        root.addArrangedSubview(autoConfirmCheck)
        root.addArrangedSubview(autoConfirmHintLabel)
        root.addArrangedSubview(closeWindowCheck)
        root.addArrangedSubview(restoreChatCheck)
        root.addArrangedSubview(keepHiddenCheck)
        root.addArrangedSubview(makeRow([launchAtLoginCheck, launchStatusLabel]))

        root.addArrangedSubview(makeSeparator())

        // 4. Allowed Hosts
        root.addArrangedSubview(makeSectionLabel("4. 域名白名单（逗号分隔，支持 *.example.com）"))
        hostsField = NSTextField()
        hostsField.placeholderString = "open.work.weixin.qq.com, sso.example.com"
        hostsField.widthAnchor.constraint(equalToConstant: 290).isActive = true
        let saveHostsBtn = makeButton("保存域名", action: #selector(onSaveHosts))
        root.addArrangedSubview(makeRow([makeFieldLabel("扫码域名:"), hostsField, saveHostsBtn]))

        confirmHostsField = NSTextField()
        confirmHostsField.placeholderString = "留空则与扫码域名一致（跳转子域可填 *.example.com）"
        confirmHostsField.widthAnchor.constraint(equalToConstant: 360).isActive = true
        root.addArrangedSubview(makeRow([makeFieldLabel("确认页域名:"), confirmHostsField]))

        hostsStatusLabel = makeHintLabel("")
        root.addArrangedSubview(hostsStatusLabel)

        root.addArrangedSubview(makeSeparator())

        // 5. Accessibility Permission
        axStatusLabel = makeFieldLabel("")
        axStatusLabel.widthAnchor.constraint(equalToConstant: 300).isActive = true
        let checkAxBtn = makeButton("检查 / 授权", action: #selector(onCheckAX))
        root.addArrangedSubview(makeRow([axStatusLabel, checkAxBtn]))
    }

    private func fitWindowToContent() {
        guard let window, let contentView = window.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let fitted = contentView.fittingSize
        let targetHeight = max(620, ceil(fitted.height) + 12)
        window.setContentSize(NSSize(width: 500, height: targetHeight))
    }

    private func refreshUI() {
        chatPopup.removeAllItems()
        for option in prefs.allChatOptions {
            chatPopup.addItem(withTitle: option)
        }
        chatPopup.selectItem(withTitle: prefs.targetChat)
        customChatField.stringValue = prefs.targetChat

        if !isRecordingShortcut {
            shortcutButton.title = prefs.hotKey.displayString
        }

        autoConfirmCheck.state = prefs.autoConfirm ? .on : .off
        autoConfirmHintLabel.textColor = prefs.autoConfirm ? .secondaryLabelColor : .systemOrange
        closeWindowCheck.state = prefs.closeConfirmWindow ? .on : .off
        restoreChatCheck.state = prefs.restoreChat ? .on : .off
        keepHiddenCheck.state = prefs.keepHiddenAfter ? .on : .off
        launchAtLoginCheck.state = (SMAppService.mainApp.status == .enabled) ? .on : .off

        hostsField.stringValue = prefs.allowedHostsText
        confirmHostsField.stringValue = prefs.trustedConfirmHostsText
        let trusted = AXHelper.isAccessibilityTrusted()
        axStatusLabel.stringValue = trusted ? "辅助功能权限：✅ 已授权" : "辅助功能权限：⚠️ 未授权"
    }

    // MARK: - Actions

    @objc private func onChatPopupChanged() {
        guard let title = chatPopup.selectedItem?.title else { return }
        prefs.targetChat = title
        customChatField.stringValue = title
        chatStatusLabel.stringValue = ""
        onSettingsChanged()
    }

    @objc private func onApplyCustomChat() {
        let raw = customChatField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            chatStatusLabel.stringValue = "⚠️ 会话名不能为空"
            return
        }
        prefs.addCustomChat(raw)
        refreshUI()
        chatStatusLabel.stringValue = "✅ 已切换目标会话为「\(raw)」"
        onSettingsChanged()
    }

    @objc private func onTestChat() {
        let name = customChatField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = name.isEmpty ? prefs.targetChat : name
        chatStatusLabel.stringValue = "正在检测「\(target)」..."
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let msg = WeComDriver.testLocateChat(named: target)
            DispatchQueue.main.async {
                self?.chatStatusLabel.stringValue = msg
            }
        }
    }

    @objc private func onToggleRecordShortcut() {
        if isRecordingShortcut {
            stopRecordingShortcut(restorePrevious: true)
            return
        }
        startRecordingShortcut()
    }

    @objc private func onResetShortcut() {
        stopRecordingShortcut(restorePrevious: false)
        let spec = HotKeySpec.defaultShortcut
        if hotKeyManager.register(spec) {
            prefs.hotKey = spec
            shortcutButton.title = spec.displayString
            shortcutStatusLabel.stringValue = "✅ 已恢复默认快捷键 \(spec.displayString)"
            onSettingsChanged()
        } else {
            shortcutButton.title = prefs.hotKey.displayString
            shortcutStatusLabel.stringValue = "⚠️ 默认快捷键被占用，已保留原快捷键 \(prefs.hotKey.displayString)"
        }
    }

    private func startRecordingShortcut() {
        isRecordingShortcut = true
        hotKeyManager.unregister()
        shortcutButton.title = "请按下快捷键… (Esc 取消)"
        shortcutStatusLabel.stringValue = "正在监听键盘组合键..."

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecordingShortcut else { return event }
            if event.keyCode == 53 { // Escape
                self.stopRecordingShortcut(restorePrevious: true)
                self.shortcutStatusLabel.stringValue = "已取消修改"
                return nil
            }

            let mods = HotKeySpec.carbonModifiers(from: event.modifierFlags)
            let spec = HotKeySpec(keyCode: UInt32(event.keyCode), carbonModifiers: mods)
            if let errMsg = spec.validationError() {
                self.shortcutStatusLabel.stringValue = "⚠️ \(errMsg)"
                return nil
            }

            if self.hotKeyManager.register(spec) {
                self.prefs.hotKey = spec
                self.stopRecordingShortcut(restorePrevious: false)
                self.shortcutButton.title = spec.displayString
                self.shortcutStatusLabel.stringValue = "✅ 已启用新快捷键：\(spec.displayString)"
                self.onSettingsChanged()
            } else {
                self.shortcutStatusLabel.stringValue = "⚠️「\(spec.displayString)」已被其他应用占用，请换一个"
            }
            return nil
        }
    }

    private func stopRecordingShortcut(restorePrevious: Bool) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        isRecordingShortcut = false
        shortcutButton.title = prefs.hotKey.displayString
        if restorePrevious {
            _ = hotKeyManager.register(prefs.hotKey)
        }
    }

    @objc private func onToggleOption(_ sender: NSButton) {
        prefs.autoConfirm = (autoConfirmCheck.state == .on)
        prefs.closeConfirmWindow = (closeWindowCheck.state == .on)
        prefs.restoreChat = (restoreChatCheck.state == .on)
        prefs.keepHiddenAfter = (keepHiddenCheck.state == .on)
        autoConfirmHintLabel.textColor = prefs.autoConfirm ? .secondaryLabelColor : .systemOrange
        onSettingsChanged()
    }

    @objc private func onToggleLaunchAtLogin() {
        let wantEnable = (launchAtLoginCheck.state == .on)
        do {
            if wantEnable {
                try SMAppService.mainApp.register()
                launchStatusLabel.stringValue = "✅ 已开启"
            } else {
                try SMAppService.mainApp.unregister()
                launchStatusLabel.stringValue = "已关闭"
            }
        } catch {
            launchAtLoginCheck.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
            launchStatusLabel.stringValue = "⚠️ 需在系统设置「登录项」中允许（建议先移入应用程序文件夹）"
        }
    }

    @objc private func onSaveHosts() {
        prefs.allowedHostsText = hostsField.stringValue
        prefs.trustedConfirmHostsText = confirmHostsField.stringValue
        let qrHosts = prefs.allowedHostsSet.sorted().joined(separator: ", ")
        let confirmHosts = prefs.effectiveTrustedConfirmHosts.sorted().joined(separator: ", ")
        hostsStatusLabel.stringValue = "✅ 已保存｜扫码: \(qrHosts)｜确认页: \(confirmHosts)"
        onSettingsChanged()
    }

    @objc private func onCheckAX() {
        if !AXHelper.isAccessibilityTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        refreshUI()
    }

    // MARK: - Helpers

    private func makeSectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.boldSystemFont(ofSize: 12.5)
        return label
    }

    private func makeFieldLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 12)
        return label
    }

    private func makeHintLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    private func makeButton(_ title: String, action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.bezelStyle = .rounded
        return btn
    }

    private func makeCheckbox(_ title: String, action: Selector) -> NSButton {
        let btn = NSButton(checkboxWithTitle: title, target: self, action: action)
        btn.font = NSFont.systemFont(ofSize: 12)
        return btn
    }

    private func makeRow(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func makeSeparator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.widthAnchor.constraint(equalToConstant: 460).isActive = true
        return box
    }
}
