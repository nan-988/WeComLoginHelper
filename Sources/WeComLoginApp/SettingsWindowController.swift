import AppKit
import ApplicationServices
import Foundation
import ServiceManagement
import SwiftUI
@preconcurrency import WeComLoginCore

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "通用与快捷键"
    case capture = "截图与贴图"
    case wecom = "企微登录"
    var id: String { rawValue }
}

@MainActor
private final class SettingsViewModel: ObservableObject {
    private let prefs: AppPreferences
    private let hotKeyManager: HotKeyManager
    private let historyCountProvider: () -> Int
    private let onClearHistory: () -> Void
    private let onDisplayModeChange: (AppDisplayMode) -> Bool
    private let onSettingsChanged: () -> Void
    private let tryBeginWeComLocate: () -> Bool
    private let endWeComLocate: () -> Void
    private var keyMonitor: Any?
    private var flagsMonitor: Any?
    private let recorderDoubleTap = DoubleTapModifierDetector()

    @Published var selectedTab: SettingsTab = .general
    @Published var focusCustomChatTrigger: UUID?

    // Hotkeys
    @Published var hotKeyDisplays: [HotKeyAction: String] = [:]
    @Published var recordingAction: HotKeyAction?
    @Published var shortcutStatusMessage: String = ""
    @Published var shortcutStatusIsError: Bool = false

    // General
    @Published var displayMode: AppDisplayMode = .menuBarAndDock
    @Published var displayModeChangeFailed = false
    @Published var autoLoginOnQR: Bool = true
    @Published var launchAtLogin: Bool = false
    @Published var launchStatusMessage: String = ""
    @Published var autoCheckUpdates: Bool = true
    @Published var appVersionSummary: String = ""

    // Capture & Pin
    @Published var enableAXElementSnap: Bool = false
    @Published var delayedCaptureSeconds: Int = 3
    @Published var pinDoubleClickAction: PinDoubleClickAction = .close
    @Published var quickSaveDirectoryPath: String = ""
    @Published var defaultSaveFormat: CaptureImageFormat = .png
    @Published var historyCount: Int = 0

    // WeCom Chat
    @Published var chatOptions: [String] = []
    @Published var selectedChat: String = ""
    @Published var customChatInput: String = ""
    @Published var isTestingChat: Bool = false
    @Published var chatStatusMessage: String = ""
    @Published var chatStatusIsError: Bool = false

    // WeCom Behavior
    @Published var autoConfirm: Bool = true
    @Published var closeConfirmWindow: Bool = true
    @Published var restoreChat: Bool = true
    @Published var keepHiddenAfter: Bool = false
    @Published var interceptWeComCloseToHide: Bool = false

    // Hosts & Permissions
    @Published var allowedHostsInput: String = ""
    @Published var trustedConfirmHostsInput: String = ""
    @Published var hostsStatusMessage: String = ""
    @Published var isAccessibilityTrusted: Bool = false
    @Published var isScreenRecordingGranted: Bool = false

    init(
        prefs: AppPreferences,
        hotKeyManager: HotKeyManager,
        historyCountProvider: @escaping () -> Int,
        onClearHistory: @escaping () -> Void,
        onDisplayModeChange: @escaping (AppDisplayMode) -> Bool,
        onSettingsChanged: @escaping () -> Void,
        tryBeginWeComLocate: @escaping () -> Bool,
        endWeComLocate: @escaping () -> Void
    ) {
        self.prefs = prefs
        self.hotKeyManager = hotKeyManager
        self.historyCountProvider = historyCountProvider
        self.onClearHistory = onClearHistory
        self.onDisplayModeChange = onDisplayModeChange
        self.onSettingsChanged = onSettingsChanged
        self.tryBeginWeComLocate = tryBeginWeComLocate
        self.endWeComLocate = endWeComLocate
        refreshFromPreferences()
    }

    func refreshFromPreferences() {
        chatOptions = prefs.allChatOptions
        selectedChat = prefs.targetChat
        customChatInput = prefs.targetChat

        for action in HotKeyAction.allCases {
            if recordingAction != action {
                hotKeyDisplays[action] = prefs.hotKey(for: action)?.displayString ?? "未设置"
            }
        }

        displayMode = prefs.displayMode
        displayModeChangeFailed = false
        autoLoginOnQR = prefs.autoLoginOnQR
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        autoCheckUpdates = prefs.autoCheckUpdates
        appVersionSummary = "v\(UpdateManager.shared.currentVersionString) (Build \(UpdateManager.shared.currentBuildString))"

        enableAXElementSnap = prefs.enableAXElementSnap
        delayedCaptureSeconds = prefs.delayedCaptureSeconds
        pinDoubleClickAction = prefs.pinDoubleClickAction
        quickSaveDirectoryPath = prefs.quickSaveDirectoryPath
        defaultSaveFormat = prefs.defaultSaveFormat
        historyCount = historyCountProvider()

        autoConfirm = prefs.autoConfirm
        closeConfirmWindow = prefs.closeConfirmWindow
        restoreChat = prefs.restoreChat
        keepHiddenAfter = prefs.keepHiddenAfter
        interceptWeComCloseToHide = prefs.interceptWeComCloseToHide

        allowedHostsInput = prefs.allowedHostsText
        trustedConfirmHostsInput = prefs.trustedConfirmHostsText
        updateHostsSummary(prefix: "当前生效")

        refreshPermissions()
    }

    func refreshPermissions() {
        isAccessibilityTrusted = AXHelper.isAccessibilityTrusted()
        isScreenRecordingGranted = ScreenCaptureService.hasScreenRecordingPermission()
    }

    // MARK: - Shortcuts (4 optional slots, Snipaste-style permissive)

    func display(for action: HotKeyAction) -> String {
        hotKeyDisplays[action] ?? prefs.hotKey(for: action)?.displayString ?? "未设置"
    }

    func isBound(_ action: HotKeyAction) -> Bool {
        prefs.hotKey(for: action) != nil
    }

    func toggleRecordShortcut(for action: HotKeyAction) {
        if recordingAction == action {
            stopRecordingShortcut(restorePrevious: true)
            shortcutStatusMessage = "已取消修改"
            shortcutStatusIsError = false
            return
        }
        if recordingAction != nil {
            stopRecordingShortcut(restorePrevious: true)
        }
        startRecordingShortcut(for: action)
    }

    func clearShortcut(for action: HotKeyAction) {
        if recordingAction != nil {
            stopRecordingShortcut(restorePrevious: true)
        }
        hotKeyManager.unregister(action: action)
        prefs.setHotKey(nil, for: action)
        hotKeyDisplays[action] = "未设置"
        shortcutStatusMessage = "已清除「\(action.displayName)」快捷键"
        shortcutStatusIsError = false
        onSettingsChanged()
    }

    func resetShortcut(for action: HotKeyAction) {
        if recordingAction != nil {
            stopRecordingShortcut(restorePrevious: true)
        }
        guard let spec = action.defaultSpec else {
            hotKeyManager.unregister(action: action)
            prefs.setHotKey(nil, for: action)
            hotKeyDisplays[action] = "未设置"
            shortcutStatusMessage = "已恢复「\(action.displayName)」默认状态（未设置）"
            shortcutStatusIsError = false
            onSettingsChanged()
            return
        }
        if let conflict = HotKeySpec.conflict(for: spec, action: action, in: prefs.allHotKeys) {
            shortcutStatusMessage = "默认键 \(spec.displayString) 与「\(conflict.displayName)」冲突"
            shortcutStatusIsError = true
            return
        }
        if hotKeyManager.register(spec, for: action) {
            prefs.setHotKey(spec, for: action)
            hotKeyDisplays[action] = spec.displayString
            shortcutStatusMessage = "已恢复「\(action.displayName)」默认快捷键 \(spec.displayString)"
            shortcutStatusIsError = false
            onSettingsChanged()
        } else {
            hotKeyDisplays[action] = prefs.hotKey(for: action)?.displayString ?? "未设置"
            shortcutStatusMessage = "默认快捷键 \(spec.displayString) 被其他软件占用"
            shortcutStatusIsError = true
        }
    }

    func resetAllShortcuts() {
        if recordingAction != nil {
            stopRecordingShortcut(restorePrevious: false)
        }
        hotKeyManager.unregisterAll()
        var failed: [String] = []
        for action in HotKeyAction.allCases {
            if let spec = action.defaultSpec {
                if hotKeyManager.register(spec, for: action) {
                    prefs.setHotKey(spec, for: action)
                    hotKeyDisplays[action] = spec.displayString
                } else {
                    prefs.setHotKey(nil, for: action)
                    hotKeyDisplays[action] = "未设置"
                    failed.append("\(action.displayName)(\(spec.displayString))")
                }
            } else {
                prefs.setHotKey(nil, for: action)
                hotKeyDisplays[action] = "未设置"
            }
        }
        if failed.isEmpty {
            shortcutStatusMessage = "已恢复全部默认快捷键"
            shortcutStatusIsError = false
        } else {
            shortcutStatusMessage = "已恢复默认；以下被占用未启用：\(failed.joined(separator: "、"))"
            shortcutStatusIsError = true
        }
        onSettingsChanged()
    }

    func stopRecordingShortcut(restorePrevious: Bool) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = flagsMonitor {
            NSEvent.removeMonitor(monitor)
            flagsMonitor = nil
        }
        recorderDoubleTap.reset()
        hotKeyManager.isPausedForRecording = false

        let prevAction = recordingAction
        recordingAction = nil
        if let prevAction {
            let saved = prefs.hotKey(for: prevAction)
            hotKeyDisplays[prevAction] = saved?.displayString ?? "未设置"
            if restorePrevious, let saved {
                _ = hotKeyManager.register(saved, for: prevAction)
            }
        }
    }

    private func startRecordingShortcut(for action: HotKeyAction) {
        recordingAction = action
        hotKeyManager.unregister(action: action)
        hotKeyManager.isPausedForRecording = true
        recorderDoubleTap.reset()
        shortcutStatusMessage = "请按下「\(action.displayName)」的新快捷键（任意组合键、单键、F1–F20 或双击修饰键；Esc 取消）"
        shortcutStatusIsError = false

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recordingAction == action else { return event }
            self.recorderDoubleTap.handleOtherKeyDown()

            let mods = HotKeySpec.carbonModifiers(from: event.modifierFlags)
            if event.keyCode == 53 && mods == 0 { // Bare Escape cancels recording
                self.stopRecordingShortcut(restorePrevious: true)
                self.shortcutStatusMessage = "已取消修改"
                self.shortcutStatusIsError = false
                return nil
            }

            let spec = HotKeySpec(keyCode: UInt32(event.keyCode), carbonModifiers: mods)
            self.applyRecordedSpec(spec, for: action)
            return nil
        }

        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self, self.recordingAction == action else { return event }
            let active = DoubleTapModifierDetector.modifiers(from: event.modifierFlags)
            if let doubleTap = self.recorderDoubleTap.handleFlagsChanged(
                activeModifiers: active,
                timestamp: event.timestamp
            ) {
                self.applyRecordedSpec(HotKeySpec(doubleTapModifier: doubleTap), for: action)
            }
            return event
        }
    }

    private func applyRecordedSpec(_ spec: HotKeySpec, for action: HotKeyAction) {
        if let errMsg = spec.validationError() {
            shortcutStatusMessage = errMsg
            shortcutStatusIsError = true
            return
        }

        if let conflict = HotKeySpec.conflict(for: spec, action: action, in: prefs.allHotKeys) {
            shortcutStatusMessage = "「\(spec.displayString)」已分配给「\(conflict.displayName)」，请换一个"
            shortcutStatusIsError = true
            return
        }

        if hotKeyManager.register(spec, for: action) {
            prefs.setHotKey(spec, for: action)
            stopRecordingShortcut(restorePrevious: false)
            hotKeyDisplays[action] = spec.displayString
            if let hint = spec.cautionHint {
                shortcutStatusMessage = "已启用「\(action.displayName)」：\(spec.displayString)（\(hint)）"
            } else {
                shortcutStatusMessage = "已启用「\(action.displayName)」：\(spec.displayString)"
            }
            shortcutStatusIsError = false
            onSettingsChanged()
        } else {
            shortcutStatusMessage = "「\(spec.displayString)」已被其他软件或系统占用，请换一个"
            shortcutStatusIsError = true
        }
    }

    // MARK: - General Toggles

    func setDisplayMode(_ mode: AppDisplayMode) {
        guard onDisplayModeChange(mode) else {
            displayModeChangeFailed = true
            return
        }
        prefs.displayMode = mode
        displayMode = mode
        displayModeChangeFailed = false
    }

    func setAutoLoginOnQR(_ value: Bool) {
        autoLoginOnQR = value
        prefs.autoLoginOnQR = value
        onSettingsChanged()
    }

    func setLaunchAtLogin(_ wantEnable: Bool) {
        do {
            if wantEnable {
                try SMAppService.mainApp.register()
                launchAtLogin = true
                launchStatusMessage = "已开启开机自动启动"
            } else {
                try SMAppService.mainApp.unregister()
                launchAtLogin = false
                launchStatusMessage = "已关闭开机自动启动"
            }
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            launchStatusMessage = "请先将软件拖入「应用程序」文件夹，或在系统设置「登录项」中允许"
        }
    }

    func setAutoCheckUpdates(_ value: Bool) {
        autoCheckUpdates = value
        prefs.autoCheckUpdates = value
        onSettingsChanged()
    }

    func checkForUpdatesNow() {
        UpdateManager.shared.checkForUpdates(interactive: true)
    }

    // MARK: - Capture & Pin

    func setEnableAXElementSnap(_ value: Bool) {
        enableAXElementSnap = value
        prefs.enableAXElementSnap = value
        onSettingsChanged()
    }

    func setDelayedCaptureSeconds(_ value: Int) {
        let clamped = min(10, max(1, value))
        delayedCaptureSeconds = clamped
        prefs.delayedCaptureSeconds = clamped
        onSettingsChanged()
    }

    func setPinDoubleClickAction(_ action: PinDoubleClickAction) {
        pinDoubleClickAction = action
        prefs.pinDoubleClickAction = action
        onSettingsChanged()
    }

    func setDefaultSaveFormat(_ format: CaptureImageFormat) {
        defaultSaveFormat = format
        prefs.defaultSaveFormat = format
        onSettingsChanged()
    }

    func chooseQuickSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: quickSaveDirectoryPath)
        panel.prompt = "选择目录"
        if panel.runModal() == .OK, let url = panel.url {
            quickSaveDirectoryPath = url.path
            prefs.quickSaveDirectoryPath = url.path
            onSettingsChanged()
        }
    }

    func clearHistory() {
        onClearHistory()
        historyCount = historyCountProvider()
    }

    // MARK: - WeCom Chat & Behavior

    func selectChat(_ chat: String) {
        prefs.targetChat = chat
        selectedChat = chat
        customChatInput = chat
        chatStatusMessage = ""
        chatStatusIsError = false
        onSettingsChanged()
    }

    func applyCustomChat() {
        let raw = customChatInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            chatStatusMessage = "会话名不能为空"
            chatStatusIsError = true
            return
        }
        prefs.addCustomChat(raw)
        chatOptions = prefs.allChatOptions
        selectedChat = prefs.targetChat
        customChatInput = prefs.targetChat
        chatStatusMessage = "已保存中转会话为「\(raw)」"
        chatStatusIsError = false
        onSettingsChanged()
    }

    func testLocateChat() {
        guard !isTestingChat else { return }
        guard tryBeginWeComLocate() else {
            chatStatusMessage = "⚠️ 当前正在后台处理登录，请稍后再试"
            chatStatusIsError = true
            return
        }
        let raw = customChatInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = raw.isEmpty ? prefs.targetChat : raw
        isTestingChat = true
        chatStatusMessage = "正在企微里找「\(target)」…"
        chatStatusIsError = false

        let releaseLocate = self.endWeComLocate
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let msg = WeComDriver.testLocateChat(named: target)
            DispatchQueue.main.async {
                self?.isTestingChat = false
                releaseLocate()
                guard let self else { return }
                self.chatStatusMessage = msg
                self.chatStatusIsError = msg.contains("⚠️")
            }
        }
    }

    func setAutoConfirm(_ value: Bool) { autoConfirm = value; prefs.autoConfirm = value; onSettingsChanged() }
    func setCloseConfirmWindow(_ value: Bool) { closeConfirmWindow = value; prefs.closeConfirmWindow = value; onSettingsChanged() }
    func setRestoreChat(_ value: Bool) { restoreChat = value; prefs.restoreChat = value; onSettingsChanged() }
    func setKeepHiddenAfter(_ value: Bool) { keepHiddenAfter = value; prefs.keepHiddenAfter = value; onSettingsChanged() }
    func setInterceptWeComCloseToHide(_ value: Bool) { interceptWeComCloseToHide = value; prefs.interceptWeComCloseToHide = value; onSettingsChanged() }

    func saveHosts() {
        prefs.allowedHostsText = allowedHostsInput.trimmingCharacters(in: .whitespacesAndNewlines)
        prefs.trustedConfirmHostsText = trustedConfirmHostsInput.trimmingCharacters(in: .whitespacesAndNewlines)
        allowedHostsInput = prefs.allowedHostsText
        trustedConfirmHostsInput = prefs.trustedConfirmHostsText
        updateHostsSummary(prefix: "已保存")
        onSettingsChanged()
    }

    private func updateHostsSummary(prefix: String) {
        let qrHosts = prefs.allowedHostsSet.sorted().joined(separator: ", ")
        let confirmHosts = prefs.effectiveTrustedConfirmHosts.sorted().joined(separator: ", ")
        let suffix = prefs.isUsingCustomConfirmHosts ? "" : "（默认）"
        hostsStatusMessage = "\(prefix)｜扫码: \(qrHosts)｜确认页\(suffix): \(confirmHosts)"
    }

    func requestAccessibility() {
        if !AXHelper.isAccessibilityTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            SystemPrivacySettings.openAccessibilitySettings()
        }
        refreshPermissions()
    }

    func requestScreenRecording() {
        if !ScreenCaptureService.hasScreenRecordingPermission() {
            ScreenCaptureService.requestScreenRecordingPermission()
            SystemPrivacySettings.openScreenRecordingSettings()
        }
        refreshPermissions()
    }
}

enum SystemPrivacySettings {
    static func openAccessibilitySettings() {
        openPrivacyAnchor("Privacy_Accessibility")
    }

    static func openScreenRecordingSettings() {
        openPrivacyAnchor("Privacy_ScreenCapture")
    }

    private static func openPrivacyAnchor(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)"),
           NSWorkspace.shared.open(url) {
            return
        }
        if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(fallback)
        }
    }
}

// MARK: - SwiftUI Views

private struct SettingsRootView: View {
    @ObservedObject var vm: SettingsViewModel

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            Group {
                switch vm.selectedTab {
                case .general:
                    GeneralHotKeysTab(vm: vm)
                case .capture:
                    CaptureAndPinTab(vm: vm)
                case .wecom:
                    WeComSettingsTab(vm: vm)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 540, minHeight: 540)
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            Text("企微登录助手")
                .font(.headline)

            Spacer()

            Picker("", selection: $vm.selectedTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
    }
}

private struct GeneralHotKeysTab: View {
    @ObservedObject var vm: SettingsViewModel

    var body: some View {
        Form {
            Section {
                Picker("显示模式", selection: Binding(
                    get: { vm.displayMode },
                    set: { vm.setDisplayMode($0) }
                )) {
                    Text("仅菜单栏").tag(AppDisplayMode.menuBarOnly)
                    Text("菜单栏和 Dock 栏").tag(AppDisplayMode.menuBarAndDock)
                    Text("仅 Dock 栏").tag(AppDisplayMode.dockOnly)
                }
                .pickerStyle(.segmented)

                if vm.displayModeChangeFailed {
                    Text("未能切换显示模式，已保留原设置。请重试。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text(vm.displayMode.showsDock
                        ? "点按 Dock 图标打开偏好设置，右键点按可截图、扫码或贴图。"
                        : "找不到菜单栏图标时，在「应用程序」中再次打开助手即可进入偏好设置。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(HotKeyCategory.allCases) { category in
                Section {
                    ForEach(HotKeyAction.actions(in: category)) { action in
                        HStack(spacing: 8) {
                            IconBadge(symbol: symbol(for: action), color: color(for: action))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.displayName)
                                Text(subtitle(for: action))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(vm.recordingAction == action ? "请按键… (Esc)" : vm.display(for: action)) {
                                vm.toggleRecordShortcut(for: action)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(vm.recordingAction == action ? .orange : .secondary.opacity(0.25))
                            .foregroundStyle(vm.recordingAction == action ? .white : .primary)

                            Button("清除") {
                                vm.clearShortcut(for: action)
                            }
                            .disabled(!vm.isBound(action))

                            if action.defaultSpec != nil {
                                Button("默认") {
                                    vm.resetShortcut(for: action)
                                }
                            }
                        }
                    }
                } header: {
                    Text(category.displayName)
                }
            }

            Section {
                HStack {
                    Text(vm.shortcutStatusMessage.isEmpty ? "支持任意组合键、单键、F1–F20 或双击 ⌘/⌥/⌃/⇧（留空即禁用）" : vm.shortcutStatusMessage)
                        .font(.caption)
                        .foregroundStyle(vm.shortcutStatusIsError ? Color.orange : Color.secondary)
                    Spacer()
                    Button("全部恢复默认") {
                        vm.resetAllShortcuts()
                    }
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { vm.launchAtLogin },
                    set: { vm.setLaunchAtLogin($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("开机自动启动")
                        Text("登录 Mac 后自动启动助手，沿用所选的显示模式。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !vm.launchStatusMessage.isEmpty {
                    Text(vm.launchStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("启动")
            }

            Section {
                Toggle(isOn: Binding(
                    get: { vm.autoCheckUpdates },
                    set: { vm.setAutoCheckUpdates($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动检查新版本")
                        Text("每天自动查询一次 GitHub Releases；当前版本 \(vm.appVersionSummary)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Text("发现新版本时自动弹窗展示更新日志，并支持校验 SHA-256 后一键替换重启。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("立即检查更新") {
                        vm.checkForUpdatesNow()
                    }
                }
            } header: {
                Text("软件更新")
            }

            Section {
                PermissionRow(
                    symbol: "hand.raised.fill",
                    color: .blue,
                    title: "辅助功能权限",
                    subtitle: "必需：后台企微登录与可选子控件吸附",
                    granted: vm.isAccessibilityTrusted,
                    action: { vm.requestAccessibility() }
                )

                PermissionRow(
                    symbol: "rectangle.dashed.badge.record",
                    color: .purple,
                    title: "屏幕录制权限",
                    subtitle: "必需：截图、放大镜吸色、窗口吸附、贴图与 OCR",
                    granted: vm.isScreenRecordingGranted,
                    action: { vm.requestScreenRecording() }
                )

                if !vm.isAccessibilityTrusted || !vm.isScreenRecordingGranted {
                    Text("若系统设置列表中已勾选但仍显示未开启（如重装或重签名后），请选中本软件点「-」移除后重新添加。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("系统权限")
            }
        }
        .formStyle(.grouped)
    }

    private func symbol(for action: HotKeyAction) -> String {
        switch action {
        case .capture: return "viewfinder"
        case .captureOnly: return "crop"
        case .captureAndCopy: return "doc.on.clipboard"
        case .captureAndPin: return "pin.circle"
        case .delayedCapture: return "timer"
        case .repeatLastCapture: return "arrow.counterclockwise.square"
        case .pasteToPin: return "pin.fill"
        case .toggleHidePins: return "eye.slash"
        case .toggleClickThroughPins: return "hand.tap"
        case .closeAllPins: return "xmark.rectangle.portrait"
        case .openPreferences: return "gearshape"
        }
    }

    private func color(for action: HotKeyAction) -> Color {
        switch action {
        case .capture: return .blue
        case .captureOnly: return .purple
        case .captureAndCopy: return .green
        case .captureAndPin: return .yellow
        case .delayedCapture: return .indigo
        case .repeatLastCapture: return .cyan
        case .pasteToPin: return .orange
        case .toggleHidePins: return .teal
        case .toggleClickThroughPins: return .mint
        case .closeAllPins: return .pink
        case .openPreferences: return .gray
        }
    }

    private func subtitle(for action: HotKeyAction) -> String {
        switch action {
        case .capture: return "框选截图/标注，识别到白名单登录码可直接后台登录"
        case .captureOnly: return "纯截图/标注/贴图，完全跳过企微二维码登录识别"
        case .captureAndCopy: return "拖选或单击吸附窗口后，松手即复制到剪贴板并退出"
        case .captureAndPin: return "拖选或单击吸附窗口后，松手直接钉在桌面并退出"
        case .delayedCapture: return "倒计时后冻结屏幕，适合截取下拉菜单和悬停提示"
        case .repeatLastCapture: return "按上次普通截图选区直接再次进入工具栏"
        case .pasteToPin: return "把剪贴板里的图片、图片文件、色值或文本钉在桌面"
        case .toggleHidePins: return "一键隐藏或恢复桌面上的所有贴图窗口"
        case .toggleClickThroughPins: return "一键开启或关闭全部贴图的鼠标穿透"
        case .closeAllPins: return "立即关闭桌面上所有贴图窗口"
        case .openPreferences: return "随时唤起偏好设置窗口"
        }
    }
}

private struct CaptureAndPinTab: View {
    @ObservedObject var vm: SettingsViewModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { vm.enableAXElementSnap },
                    set: { vm.setEnableAXElementSnap($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("启用窗口内子控件深层吸附（AX）")
                        Text("关闭时仅吸附整窗（极速零卡顿）；开启后悬停可进一步识别按钮/输入框等区域")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Stepper(
                    "延时截屏倒计时：\(vm.delayedCaptureSeconds) 秒",
                    value: Binding(
                        get: { vm.delayedCaptureSeconds },
                        set: { vm.setDelayedCaptureSeconds($0) }
                    ),
                    in: 1...10
                )

                Picker("双击贴图窗口", selection: Binding(
                    get: { vm.pinDoubleClickAction },
                    set: { vm.setPinDoubleClickAction($0) }
                )) {
                    ForEach(PinDoubleClickAction.allCases, id: \.self) { action in
                        Text(action.displayName).tag(action)
                    }
                }
            } header: {
                Text("交互习惯")
            }

            Section {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("快速保存目录（⌘⇧S）")
                        Text(vm.quickSaveDirectoryPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("选择目录…") {
                        vm.chooseQuickSaveDirectory()
                    }
                }

                Picker("默认图片格式", selection: Binding(
                    get: { vm.defaultSaveFormat },
                    set: { vm.setDefaultSaveFormat($0) }
                )) {
                    ForEach(CaptureImageFormat.allCases, id: \.self) { format in
                        Text(format.displayName).tag(format)
                    }
                }
            } header: {
                Text("保存设置")
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("内存截图历史（最多 20 条）")
                        Text("当前已记录 \(vm.historyCount) 条 · 仅驻留内存，退出即清，自动排除企微登录码")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("清空历史") {
                        vm.clearHistory()
                    }
                    .disabled(vm.historyCount == 0)
                }
            } header: {
                Text("隐私安全历史")
            }

            Section {
                VStack(alignment: .leading, spacing: 5) {
                    cheatRow("截图时悬停", "C 复制色值 · Shift 切换 HEX/RGB · , / . 回放历史")
                    cheatRow("截图选区后", "方向键微调 1px（⇧ 10px）· 双击复制 · 右键先清选区")
                    cheatRow("手动框到码", "按住 ⌥ 松手可临时跳过自动登录，单纯截二维码")
                    cheatRow("标注工具中", "1–8 切工具 · ⌘Z/⌘⇧Z 撤销重做 · ⌘Return 确认文字 · Delete 删除选中")
                    cheatRow("输出动作", "P / T / ⌘T 贴图 · O 识字 · ⌘S 保存 · ⌘⇧S 快存")
                    cheatRow("贴图窗口上", "滚轮缩放 · ⌘+滚轮透明度 · 1/2 旋转 · 3/4 翻转 · 0 重置 · ⇧+双击缩略图")
                }
                .font(.caption)
            } header: {
                Text("快捷键速查")
            }
        }
        .formStyle(.grouped)
    }

    private func cheatRow(_ key: String, _ desc: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key)
                .fontWeight(.semibold)
                .frame(width: 78, alignment: .leading)
                .foregroundStyle(.primary)
            Text(desc)
                .foregroundStyle(.secondary)
        }
    }
}

private struct WeComSettingsTab: View {
    @ObservedObject var vm: SettingsViewModel
    @FocusState private var isCustomChatFocused: Bool

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { vm.autoLoginOnQR },
                    set: { vm.setAutoLoginOnQR($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("手动框到登录码直接自动登录")
                        Text("单击吸附窗口或拖选时按住 ⌥ 会停留在工具栏，方便继续标注或截图")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 10) {
                    IconBadge(symbol: "bubble.left.and.bubble.right.fill", color: .teal)
                    Picker("当前会话", selection: Binding(
                        get: { vm.selectedChat },
                        set: { vm.selectChat($0) }
                    )) {
                        ForEach(vm.chatOptions, id: \.self) { chat in
                            Text(chat).tag(chat)
                        }
                    }
                    Button(vm.isTestingChat ? "查找中…" : "点我找找看") {
                        vm.testLocateChat()
                    }
                    .disabled(vm.isTestingChat)
                }

                HStack(spacing: 8) {
                    Text("填其他会话")
                        .frame(width: 72, alignment: .leading)
                    TextField("", text: $vm.customChatInput, prompt: Text("输入企微里的会话名，例如 文件传输助手 或仅本人可见的小助手"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .focused($isCustomChatFocused)
                        .onSubmit {
                            vm.applyCustomChat()
                        }
                    Button("就它了") {
                        vm.applyCustomChat()
                    }
                }

                if !vm.chatStatusMessage.isEmpty {
                    Text(vm.chatStatusMessage)
                        .font(.caption)
                        .foregroundStyle(vm.chatStatusIsError ? Color.orange : Color.green)
                }
            } header: {
                Text("中转会话与扫码行为")
            }

            Section {
                Toggle("自动点「确认登录」", isOn: Binding(get: { vm.autoConfirm }, set: { vm.setAutoConfirm($0) }))
                Toggle("登录完自动关掉确认窗口", isOn: Binding(get: { vm.closeConfirmWindow }, set: { vm.setCloseConfirmWindow($0) }))
                Toggle("登录完切回刚才聊天的窗口", isOn: Binding(get: { vm.restoreChat }, set: { vm.setRestoreChat($0) }))
                Toggle(isOn: Binding(
                    get: { vm.keepHiddenAfter },
                    set: { vm.setKeepHiddenAfter($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("登录完强制把企微藏到后台")
                        Text("关闭（推荐）：按扫码前原样恢复显示或隐藏；开启：即使扫码前企微在屏幕上，结束后也会隐藏")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("点企微红叉/黄灯时尝试隐藏（按住 ⌥ 照常关闭）", isOn: Binding(get: { vm.interceptWeComCloseToHide }, set: { vm.setInterceptWeComCloseToHide($0) }))
            } header: {
                Text("后台隐身术（登录体验）")
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("二维码网址白名单")
                        .font(.subheadline.weight(.medium))
                    TextField("", text: $vm.allowedHostsInput, prompt: Text("open.work.weixin.qq.com, sso.example.com"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("确认页信任域名")
                        .font(.subheadline.weight(.medium))
                    TextField("", text: $vm.trustedConfirmHostsInput, prompt: Text("留空仅信任 open.work.weixin.qq.com"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }

                HStack {
                    Text(vm.hostsStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button("保存白名单") {
                        vm.saveHosts()
                    }
                    .buttonStyle(.borderedProminent)
                }
            } header: {
                Text("域名白名单")
            } footer: {
                Text("所有截图历史与保存均自动排除企微登录码；本地处理，绝不上传。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: vm.focusCustomChatTrigger) { _, newValue in
            if newValue != nil {
                isCustomChatFocused = true
            }
        }
    }
}

private struct IconBadge: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct PermissionRow: View {
    let symbol: String
    let color: Color
    let title: String
    let subtitle: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            IconBadge(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Label(granted ? "已开启" : "未开启", systemImage: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(granted ? Color.green : Color.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background((granted ? Color.green : Color.orange).opacity(0.14), in: Capsule())

            Button(granted ? "刷新" : "去开启", action: action)
        }
    }
}

// MARK: - Window Controller

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let viewModel: SettingsViewModel

    init(
        prefs: AppPreferences,
        hotKeyManager: HotKeyManager,
        historyCountProvider: @escaping () -> Int,
        onClearHistory: @escaping () -> Void,
        onDisplayModeChange: @escaping (AppDisplayMode) -> Bool,
        onSettingsChanged: @escaping () -> Void,
        tryBeginWeComLocate: @escaping () -> Bool,
        endWeComLocate: @escaping () -> Void
    ) {
        let vm = SettingsViewModel(
            prefs: prefs,
            hotKeyManager: hotKeyManager,
            historyCountProvider: historyCountProvider,
            onClearHistory: onClearHistory,
            onDisplayModeChange: onDisplayModeChange,
            onSettingsChanged: onSettingsChanged,
            tryBeginWeComLocate: tryBeginWeComLocate,
            endWeComLocate: endWeComLocate
        )
        self.viewModel = vm

        let hosting = NSHostingController(rootView: SettingsRootView(vm: vm))
        let window = NSWindow(contentViewController: hosting)
        window.title = "偏好设置"
        window.styleMask = [.titled, .closable, .resizable]
        window.setContentSize(NSSize(width: 560, height: 620))
        window.minSize = NSSize(width: 540, height: 540)
        window.maxSize = NSSize(width: 700, height: 780)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func reloadPreferences() {
        viewModel.refreshFromPreferences()
    }

    func showAndFocus(focusCustomChat: Bool = false) {
        if window?.isVisible != true {
            viewModel.refreshFromPreferences()
            window?.center()
        }
        if focusCustomChat {
            viewModel.selectedTab = .wecom
            viewModel.focusCustomChatTrigger = UUID()
        }
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        viewModel.refreshPermissions()
    }

    func windowWillClose(_ notification: Notification) {
        viewModel.stopRecordingShortcut(restorePrevious: true)
    }
}
