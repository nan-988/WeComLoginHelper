import AppKit
import ApplicationServices
import Foundation
import ServiceManagement
import SwiftUI
@preconcurrency import WeComLoginCore

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "常用设置"
    case security = "安全与权限"
    var id: String { rawValue }
}

@MainActor
private final class SettingsViewModel: ObservableObject {
    private let prefs: AppPreferences
    private let hotKeyManager: HotKeyManager
    private let onSettingsChanged: () -> Void
    private let tryBeginWeComLocate: () -> Bool
    private let endWeComLocate: () -> Void
    private var keyMonitor: Any?

    @Published var selectedTab: SettingsTab = .general
    @Published var focusCustomChatTrigger: UUID?

    @Published var chatOptions: [String] = []
    @Published var selectedChat: String = ""
    @Published var customChatInput: String = ""
    @Published var isTestingChat: Bool = false
    @Published var chatStatusMessage: String = ""
    @Published var chatStatusIsError: Bool = false

    @Published var hotKeyDisplay: String = ""
    @Published var isRecordingShortcut: Bool = false
    @Published var shortcutStatusMessage: String = ""
    @Published var shortcutStatusIsError: Bool = false

    @Published var autoLoginOnQR: Bool = true
    @Published var autoConfirm: Bool = true
    @Published var closeConfirmWindow: Bool = true
    @Published var restoreChat: Bool = true
    @Published var keepHiddenAfter: Bool = false
    @Published var interceptWeComCloseToHide: Bool = false
    @Published var launchAtLogin: Bool = false
    @Published var launchStatusMessage: String = ""

    @Published var allowedHostsInput: String = ""
    @Published var trustedConfirmHostsInput: String = ""
    @Published var hostsStatusMessage: String = ""

    @Published var isAccessibilityTrusted: Bool = false
    @Published var isScreenRecordingGranted: Bool = false

    init(
        prefs: AppPreferences,
        hotKeyManager: HotKeyManager,
        onSettingsChanged: @escaping () -> Void,
        tryBeginWeComLocate: @escaping () -> Bool,
        endWeComLocate: @escaping () -> Void
    ) {
        self.prefs = prefs
        self.hotKeyManager = hotKeyManager
        self.onSettingsChanged = onSettingsChanged
        self.tryBeginWeComLocate = tryBeginWeComLocate
        self.endWeComLocate = endWeComLocate
        refreshFromPreferences()
    }

    func refreshFromPreferences() {
        chatOptions = prefs.allChatOptions
        selectedChat = prefs.targetChat
        customChatInput = prefs.targetChat

        if !isRecordingShortcut {
            hotKeyDisplay = prefs.hotKey.displayString
        }

        autoLoginOnQR = prefs.autoLoginOnQR
        autoConfirm = prefs.autoConfirm
        closeConfirmWindow = prefs.closeConfirmWindow
        restoreChat = prefs.restoreChat
        keepHiddenAfter = prefs.keepHiddenAfter
        interceptWeComCloseToHide = prefs.interceptWeComCloseToHide
        launchAtLogin = (SMAppService.mainApp.status == .enabled)

        allowedHostsInput = prefs.allowedHostsText
        trustedConfirmHostsInput = prefs.trustedConfirmHostsText
        updateDefaultHostsSummary()

        refreshPermissions()
    }

    func refreshPermissions() {
        isAccessibilityTrusted = AXHelper.isAccessibilityTrusted()
        isScreenRecordingGranted = ScreenCaptureService.hasScreenRecordingPermission()
    }

    // MARK: - Chat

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

    // MARK: - Shortcut

    func toggleRecordShortcut() {
        if isRecordingShortcut {
            stopRecordingShortcut(restorePrevious: true)
            shortcutStatusMessage = "已取消修改"
            shortcutStatusIsError = false
            return
        }
        startRecordingShortcut()
    }

    func resetShortcut() {
        stopRecordingShortcut(restorePrevious: false)
        let spec = HotKeySpec.defaultShortcut
        if hotKeyManager.register(spec) {
            prefs.hotKey = spec
            hotKeyDisplay = spec.displayString
            shortcutStatusMessage = "已恢复默认快捷键 \(spec.displayString)"
            shortcutStatusIsError = false
            onSettingsChanged()
        } else {
            hotKeyDisplay = prefs.hotKey.displayString
            shortcutStatusMessage = "默认快捷键被占用，已保留 \(prefs.hotKey.displayString)"
            shortcutStatusIsError = true
        }
    }

    func stopRecordingShortcut(restorePrevious: Bool) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        isRecordingShortcut = false
        hotKeyDisplay = prefs.hotKey.displayString
        if restorePrevious {
            _ = hotKeyManager.register(prefs.hotKey)
        }
    }

    private func startRecordingShortcut() {
        isRecordingShortcut = true
        hotKeyManager.unregister()
        shortcutStatusMessage = "请按下你想用的组合键（需包含 ⌘ / ⌥ / ⌃，按 Esc 取消）"
        shortcutStatusIsError = false

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecordingShortcut else { return event }
            if event.keyCode == 53 { // Escape
                self.stopRecordingShortcut(restorePrevious: true)
                self.shortcutStatusMessage = "已取消修改"
                self.shortcutStatusIsError = false
                return nil
            }

            let mods = HotKeySpec.carbonModifiers(from: event.modifierFlags)
            let spec = HotKeySpec(keyCode: UInt32(event.keyCode), carbonModifiers: mods)
            if let errMsg = spec.validationError() {
                self.shortcutStatusMessage = errMsg
                self.shortcutStatusIsError = true
                return nil
            }

            if self.hotKeyManager.register(spec) {
                self.prefs.hotKey = spec
                self.stopRecordingShortcut(restorePrevious: false)
                self.hotKeyDisplay = spec.displayString
                self.shortcutStatusMessage = "已启用新快捷键：\(spec.displayString)"
                self.shortcutStatusIsError = false
                self.onSettingsChanged()
            } else {
                self.shortcutStatusMessage = "「\(spec.displayString)」已被其他软件占用，请换一个"
                self.shortcutStatusIsError = true
            }
            return nil
        }
    }

    // MARK: - Behavior Toggles

    func setAutoLoginOnQR(_ value: Bool) {
        autoLoginOnQR = value
        prefs.autoLoginOnQR = value
        onSettingsChanged()
    }

    func setAutoConfirm(_ value: Bool) {
        autoConfirm = value
        prefs.autoConfirm = value
        onSettingsChanged()
    }

    func setCloseConfirmWindow(_ value: Bool) {
        closeConfirmWindow = value
        prefs.closeConfirmWindow = value
        onSettingsChanged()
    }

    func setRestoreChat(_ value: Bool) {
        restoreChat = value
        prefs.restoreChat = value
        onSettingsChanged()
    }

    func setKeepHiddenAfter(_ value: Bool) {
        keepHiddenAfter = value
        prefs.keepHiddenAfter = value
        onSettingsChanged()
    }

    func setInterceptWeComCloseToHide(_ value: Bool) {
        interceptWeComCloseToHide = value
        prefs.interceptWeComCloseToHide = value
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

    // MARK: - Hosts & Permissions

    func saveHosts() {
        prefs.allowedHostsText = allowedHostsInput.trimmingCharacters(in: .whitespacesAndNewlines)
        prefs.trustedConfirmHostsText = trustedConfirmHostsInput.trimmingCharacters(in: .whitespacesAndNewlines)
        allowedHostsInput = prefs.allowedHostsText
        trustedConfirmHostsInput = prefs.trustedConfirmHostsText
        updateHostsSummary(prefix: "已保存")
        onSettingsChanged()
    }

    private func updateDefaultHostsSummary() {
        updateHostsSummary(prefix: "当前生效")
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
        }
        refreshPermissions()
    }

    func requestScreenRecording() {
        if !ScreenCaptureService.hasScreenRecordingPermission() {
            ScreenCaptureService.requestScreenRecordingPermission()
        }
        refreshPermissions()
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
                    GeneralSettingsTab(vm: vm)
                case .security:
                    SecuritySettingsTab(vm: vm)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 520, minHeight: 520)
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
            .frame(width: 190)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
    }
}

private struct GeneralSettingsTab: View {
    @ObservedObject var vm: SettingsViewModel
    @FocusState private var isCustomChatFocused: Bool

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    IconBadge(symbol: "keyboard", color: .blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("框选快捷键")
                        Text("按一下就能框屏幕：框到登录码秒速帮你登，框到别的弹出贴图/识字工具条，摸鱼办公两不误")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(vm.isRecordingShortcut ? "请按组合键… (Esc)" : vm.hotKeyDisplay) {
                        vm.toggleRecordShortcut()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(vm.isRecordingShortcut ? .orange : .secondary.opacity(0.25))
                    .foregroundStyle(vm.isRecordingShortcut ? .white : .primary)

                    Button("恢复默认") {
                        vm.resetShortcut()
                    }
                }

                if !vm.shortcutStatusMessage.isEmpty {
                    Text(vm.shortcutStatusMessage)
                        .font(.caption)
                        .foregroundStyle(vm.shortcutStatusIsError ? Color.orange : Color.secondary)
                }

                Toggle(isOn: Binding(
                    get: { vm.autoLoginOnQR },
                    set: { vm.setAutoLoginOnQR($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("框到登录码直接自动登录")
                        Text("开了就不墨迹，松手直接开登；关了会先弹工具条问你一句")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: Binding(
                    get: { vm.launchAtLogin },
                    set: { vm.setLaunchAtLogin($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("开机自动启动")
                        Text("电脑一开机就乖乖去菜单栏蹲点，省得你每次手动叫它")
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
                Text("快捷键与启动")
            }

            Section {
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
                Text("找谁当传话筒（中转会话）")
            } footer: {
                Text("工作方式：助手会把登录链接悄悄发到这个会话里再点开。选会话必须满足两个条件：① 只有你自己看得见（千万别填老板或公司大群，社死概不负责）；② 发进去的链接必须能用「企业微信内置浏览器」打开并认证（如果文件传输助手打不开或跳去外部浏览器，请换公司里仅本人可见的企业小助手会话）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle(isOn: Binding(
                    get: { vm.autoConfirm },
                    set: { vm.setAutoConfirm($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动点「确认登录」")
                        if vm.autoConfirm {
                            Text("打开企微确认页自动帮你点头，手机继续安心躺平")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("已关闭：帮你把确认页端到面前，最后一下你自己点")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Toggle(isOn: Binding(
                    get: { vm.closeConfirmWindow },
                    set: { vm.setCloseConfirmWindow($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("登录完自动关掉确认窗口")
                        Text("用完就顺手关门，别让企微攒出一堆网页小窗")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: Binding(
                    get: { vm.restoreChat },
                    set: { vm.setRestoreChat($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("登录完切回刚才聊天的窗口")
                        Text("仍停留在中转会话时，尝试切回原会话")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: Binding(
                    get: { vm.keepHiddenAfter },
                    set: { vm.setKeepHiddenAfter($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("登录完把企微藏在后台")
                        Text("登录后尝试隐藏企微所有窗口，即使企微正在前台使用。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: Binding(
                    get: { vm.interceptWeComCloseToHide },
                    set: { vm.setInterceptWeComCloseToHide($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("点企微红叉/黄灯时尝试隐藏")
                        Text("点主窗口红黄灯会尝试隐藏整个企微。按住 ⌥ 点击可照常关闭或最小化。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("后台隐身术（登录体验）")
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

private struct SecuritySettingsTab: View {
    @ObservedObject var vm: SettingsViewModel

    var body: some View {
        Form {
            Section {
                Text("框选合法登录码后点「加入扫码白名单并登录」即可记住，新扫码域名不自动授予确认权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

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
                    TextField("", text: $vm.trustedConfirmHostsInput, prompt: Text("留空仅信任 open.work.weixin.qq.com，自建确认页请显式填写"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }

                HStack {
                    Text(vm.hostsStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button("记住了，保存") {
                        vm.saveHosts()
                    }
                    .buttonStyle(.borderedProminent)
                }
            } header: {
                Text("放行哪些登录网址（白名单）")
            } footer: {
                Text("仅放行已知登录路径与唯一非空参数的 HTTPS 域名，新扫码域名不自动授予确认权限。多个域名用逗号隔开。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                PermissionRow(
                    symbol: "hand.raised.fill",
                    color: .blue,
                    title: "辅助功能权限",
                    subtitle: "必需：不给它这把钥匙，它就进不了后台帮你点企微确认",
                    granted: vm.isAccessibilityTrusted,
                    action: { vm.requestAccessibility() }
                )

                PermissionRow(
                    symbol: "rectangle.dashed.badge.record",
                    color: .purple,
                    title: "屏幕录制权限",
                    subtitle: "推荐：用来支持统一框选、桌面贴图和截图识字",
                    granted: vm.isScreenRecordingGranted,
                    action: { vm.requestScreenRecording() }
                )
            } header: {
                Text("给助手发通行证（系统权限）")
            }

            Section {
                HStack(spacing: 10) {
                    IconBadge(symbol: "lock.shield.fill", color: .green)
                    Text("全过程都在你这台 Mac 本地完成，绝不往外发数据，不存截图、不记登录密码；后台扫码登录不碰剪贴板（仅在你主动点击复制或识字时写入）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("隐私底线")
            }
        }
        .formStyle(.grouped)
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
        onSettingsChanged: @escaping () -> Void,
        tryBeginWeComLocate: @escaping () -> Bool,
        endWeComLocate: @escaping () -> Void
    ) {
        let vm = SettingsViewModel(
            prefs: prefs,
            hotKeyManager: hotKeyManager,
            onSettingsChanged: onSettingsChanged,
            tryBeginWeComLocate: tryBeginWeComLocate,
            endWeComLocate: endWeComLocate
        )
        self.viewModel = vm

        let hosting = NSHostingController(rootView: SettingsRootView(vm: vm))
        let window = NSWindow(contentViewController: hosting)
        window.title = "偏好设置"
        window.styleMask = [.titled, .closable, .resizable]
        window.setContentSize(NSSize(width: 540, height: 600))
        window.minSize = NSSize(width: 520, height: 520)
        window.maxSize = NSSize(width: 660, height: 740)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showAndFocus(focusCustomChat: Bool = false) {
        viewModel.refreshFromPreferences()
        if focusCustomChat {
            viewModel.selectedTab = .general
            viewModel.focusCustomChatTrigger = UUID()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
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
