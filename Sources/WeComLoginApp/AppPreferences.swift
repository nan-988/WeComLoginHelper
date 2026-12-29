import Foundation
import WeComLoginCore

public final class AppPreferences {
    public static let shared = AppPreferences()

    private enum Key {
        static let targetChat = "WeComLoginHelper.targetChat"
        static let customChats = "WeComLoginHelper.customChats"
        static let hotKeyData = "WeComLoginHelper.hotKeySpec"
        static let captureOnlyHotKeyData = "WeComLoginHelper.captureOnlyHotKeySpec"
        static let captureAndCopyHotKeyData = "WeComLoginHelper.captureAndCopyHotKeySpec"
        static let captureAndPinHotKeyData = "WeComLoginHelper.captureAndPinHotKeySpec"
        static let delayedCaptureHotKeyData = "WeComLoginHelper.delayedCaptureHotKeySpec"
        static let repeatLastCaptureHotKeyData = "WeComLoginHelper.repeatLastCaptureHotKeySpec"
        static let pastePinHotKeyData = "WeComLoginHelper.pastePinHotKeySpec"
        static let toggleHidePinsHotKeyData = "WeComLoginHelper.toggleHidePinsHotKeySpec"
        static let toggleClickThroughPinsHotKeyData = "WeComLoginHelper.toggleClickThroughPinsHotKeySpec"
        static let closeAllPinsHotKeyData = "WeComLoginHelper.closeAllPinsHotKeySpec"
        static let openPreferencesHotKeyData = "WeComLoginHelper.openPreferencesHotKeySpec"
        static let legacyHotKeyPreset = "WeComLoginHelper.hotKeyPreset"
        static let delayedCaptureSeconds = "WeComLoginHelper.delayedCaptureSeconds"
        static let autoConfirm = "WeComLoginHelper.autoConfirm"
        static let autoLoginOnQR = "WeComLoginHelper.autoLoginOnQR"
        static let closeConfirmWindow = "WeComLoginHelper.closeConfirmWindow"
        static let restoreChat = "WeComLoginHelper.restoreChat"
        static let keepHiddenAfter = "WeComLoginHelper.keepHiddenAfter"
        static let interceptWeComCloseToHide = "WeComLoginHelper.interceptWeComCloseToHide"
        static let allowedHostsText = "WeComLoginHelper.allowedHostsText"
        static let trustedConfirmHostsText = "WeComLoginHelper.trustedConfirmHostsText"
        static let enableAXElementSnap = "WeComLoginHelper.enableAXElementSnap"
        static let pinDoubleClickAction = "WeComLoginHelper.pinDoubleClickAction"
        static let quickSaveDirectoryPath = "WeComLoginHelper.quickSaveDirectoryPath"
        static let defaultSaveFormat = "WeComLoginHelper.defaultSaveFormat"
        static let autoCheckUpdates = "WeComLoginHelper.autoCheckUpdates"
        static let skippedUpdateVersion = "WeComLoginHelper.skippedUpdateVersion"
        static let lastUpdateCheckTimestamp = "WeComLoginHelper.lastUpdateCheckTimestamp"
        static let hasShownWelcomeSettings = "WeComLoginHelper.hasShownWelcomeSettings"
    }

    public let presetChats = ["文件传输助手"]

    var displayMode: AppDisplayMode {
        get {
            let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
            return AppDisplayMode.load(from: .standard, domain: domain)
        }
        set { newValue.save(to: .standard) }
    }

    public var targetChat: String {
        get { UserDefaults.standard.string(forKey: Key.targetChat) ?? "文件传输助手" }
        set { UserDefaults.standard.set(newValue, forKey: Key.targetChat) }
    }

    public var customChats: [String] {
        get { UserDefaults.standard.stringArray(forKey: Key.customChats) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Key.customChats) }
    }

    public var allChatOptions: [String] {
        var result = presetChats
        for c in customChats where !c.isEmpty && !result.contains(c) {
            result.append(c)
        }
        if !targetChat.isEmpty && !result.contains(targetChat) {
            result.append(targetChat)
        }
        return result
    }

    public func addCustomChat(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = customChats
        if !presetChats.contains(trimmed) && !list.contains(trimmed) {
            list.insert(trimmed, at: 0)
            if list.count > 10 {
                list = Array(list.prefix(10))
            }
            customChats = list
        }
        targetChat = trimmed
    }

    // MARK: - Hotkeys (optional; empty Data means explicitly cleared/disabled)

    public var hotKey: HotKeySpec? {
        get { hotKey(for: .capture) }
        set { setHotKey(newValue, for: .capture) }
    }

    public var captureOnlyHotKey: HotKeySpec? {
        get { hotKey(for: .captureOnly) }
        set { setHotKey(newValue, for: .captureOnly) }
    }

    public var pastePinHotKey: HotKeySpec? {
        get { hotKey(for: .pasteToPin) }
        set { setHotKey(newValue, for: .pasteToPin) }
    }

    public var toggleHidePinsHotKey: HotKeySpec? {
        get { hotKey(for: .toggleHidePins) }
        set { setHotKey(newValue, for: .toggleHidePins) }
    }

    public func hotKey(for action: HotKeyAction) -> HotKeySpec? {
        readOptionalHotKey(
            forKey: storageKey(for: action),
            legacyCapture: action == .capture,
            defaultSpec: action.defaultSpec
        )
    }

    public func setHotKey(_ spec: HotKeySpec?, for action: HotKeyAction) {
        writeOptionalHotKey(spec, forKey: storageKey(for: action))
    }

    public var allHotKeys: [HotKeyAction: HotKeySpec] {
        var result: [HotKeyAction: HotKeySpec] = [:]
        for action in HotKeyAction.allCases {
            if let spec = hotKey(for: action) {
                result[action] = spec
            }
        }
        return result
    }

    private func storageKey(for action: HotKeyAction) -> String {
        switch action {
        case .capture: return Key.hotKeyData
        case .captureOnly: return Key.captureOnlyHotKeyData
        case .captureAndCopy: return Key.captureAndCopyHotKeyData
        case .captureAndPin: return Key.captureAndPinHotKeyData
        case .delayedCapture: return Key.delayedCaptureHotKeyData
        case .repeatLastCapture: return Key.repeatLastCaptureHotKeyData
        case .pasteToPin: return Key.pastePinHotKeyData
        case .toggleHidePins: return Key.toggleHidePinsHotKeyData
        case .toggleClickThroughPins: return Key.toggleClickThroughPinsHotKeyData
        case .closeAllPins: return Key.closeAllPinsHotKeyData
        case .openPreferences: return Key.openPreferencesHotKeyData
        }
    }

    private func readOptionalHotKey(forKey key: String, legacyCapture: Bool, defaultSpec: HotKeySpec?) -> HotKeySpec? {
        if let data = UserDefaults.standard.data(forKey: key) {
            if data.isEmpty {
                return nil
            }
            if let spec = try? JSONDecoder().decode(HotKeySpec.self, from: data) {
                return spec
            }
        }
        if legacyCapture, let legacy = UserDefaults.standard.string(forKey: Key.legacyHotKeyPreset) {
            switch legacy {
            case "controlOptionL":
                return HotKeySpec(keyCode: 37, carbonModifiers: 0x1800) // controlKey | optionKey
            case "optionShiftS":
                return HotKeySpec(keyCode: 1, carbonModifiers: 0x0A00) // optionKey | shiftKey
            default:
                return defaultSpec
            }
        }
        return defaultSpec
    }

    private func writeOptionalHotKey(_ spec: HotKeySpec?, forKey key: String) {
        guard let spec else {
            UserDefaults.standard.set(Data(), forKey: key)
            return
        }
        if let data = try? JSONEncoder().encode(spec) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // MARK: - Screenshot & Pin Preferences

    public var delayedCaptureSeconds: Int {
        get {
            guard UserDefaults.standard.object(forKey: Key.delayedCaptureSeconds) != nil else { return 3 }
            let raw = UserDefaults.standard.integer(forKey: Key.delayedCaptureSeconds)
            return min(10, max(1, raw))
        }
        set {
            UserDefaults.standard.set(min(10, max(1, newValue)), forKey: Key.delayedCaptureSeconds)
        }
    }

    public var enableAXElementSnap: Bool {
        get { boolOrDefault(Key.enableAXElementSnap, defaultValue: false) }
        set { UserDefaults.standard.set(newValue, forKey: Key.enableAXElementSnap) }
    }

    public var pinDoubleClickAction: PinDoubleClickAction {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Key.pinDoubleClickAction),
                  let action = PinDoubleClickAction(rawValue: raw) else {
                return .close
            }
            return action
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Key.pinDoubleClickAction)
        }
    }

    public var quickSaveDirectoryPath: String {
        get {
            if let stored = UserDefaults.standard.string(forKey: Key.quickSaveDirectoryPath),
               !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return stored
            }
            return Self.defaultQuickSaveDirectoryPath
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(trimmed.isEmpty ? Self.defaultQuickSaveDirectoryPath : trimmed, forKey: Key.quickSaveDirectoryPath)
        }
    }

    public static var defaultQuickSaveDirectoryPath: String {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() + "/Desktop")
    }

    public var defaultSaveFormat: CaptureImageFormat {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Key.defaultSaveFormat),
                  let format = CaptureImageFormat(rawValue: raw) else {
                return .png
            }
            return format
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Key.defaultSaveFormat)
        }
    }

    // MARK: - Updates

    public var autoCheckUpdates: Bool {
        get { boolOrDefault(Key.autoCheckUpdates, defaultValue: true) }
        set { UserDefaults.standard.set(newValue, forKey: Key.autoCheckUpdates) }
    }

    public var skippedUpdateVersion: String? {
        get { UserDefaults.standard.string(forKey: Key.skippedUpdateVersion) }
        set {
            if let value = newValue, !value.isEmpty {
                UserDefaults.standard.set(value, forKey: Key.skippedUpdateVersion)
            } else {
                UserDefaults.standard.removeObject(forKey: Key.skippedUpdateVersion)
            }
        }
    }

    public var lastUpdateCheckTimestamp: TimeInterval {
        get { UserDefaults.standard.double(forKey: Key.lastUpdateCheckTimestamp) }
        set { UserDefaults.standard.set(newValue, forKey: Key.lastUpdateCheckTimestamp) }
    }

    // MARK: - WeCom Login Preferences

    public var autoConfirm: Bool {
        get { boolOrDefault(Key.autoConfirm, defaultValue: true) }
        set { UserDefaults.standard.set(newValue, forKey: Key.autoConfirm) }
    }

    public var autoLoginOnQR: Bool {
        get { boolOrDefault(Key.autoLoginOnQR, defaultValue: true) }
        set { UserDefaults.standard.set(newValue, forKey: Key.autoLoginOnQR) }
    }

    public var closeConfirmWindow: Bool {
        get { boolOrDefault(Key.closeConfirmWindow, defaultValue: true) }
        set { UserDefaults.standard.set(newValue, forKey: Key.closeConfirmWindow) }
    }

    public var restoreChat: Bool {
        get { boolOrDefault(Key.restoreChat, defaultValue: true) }
        set { UserDefaults.standard.set(newValue, forKey: Key.restoreChat) }
    }

    public var keepHiddenAfter: Bool {
        get { boolOrDefault(Key.keepHiddenAfter, defaultValue: false) }
        set { UserDefaults.standard.set(newValue, forKey: Key.keepHiddenAfter) }
    }

    public var interceptWeComCloseToHide: Bool {
        get { boolOrDefault(Key.interceptWeComCloseToHide, defaultValue: false) }
        set { UserDefaults.standard.set(newValue, forKey: Key.interceptWeComCloseToHide) }
    }

    public var allowedHostsText: String {
        get { UserDefaults.standard.string(forKey: Key.allowedHostsText) ?? "open.work.weixin.qq.com" }
        set {
            _ = resolveConfirmHostsText(freezeIfUnset: true)
            UserDefaults.standard.set(newValue, forKey: Key.allowedHostsText)
        }
    }

    public var trustedConfirmHostsText: String {
        get { resolveConfirmHostsText() }
        set { UserDefaults.standard.set(newValue, forKey: Key.trustedConfirmHostsText) }
    }

    public var allowedHostsSet: Set<String> {
        let parsed = parseHosts(allowedHostsText)
        return parsed.isEmpty ? URLValidator.defaultAllowedHosts : parsed
    }

    public var customConfirmHostsSet: Set<String> {
        parseHosts(trustedConfirmHostsText)
    }

    public var isUsingCustomConfirmHosts: Bool {
        !customConfirmHostsSet.isEmpty
    }

    public var effectiveTrustedConfirmHosts: Set<String> {
        let custom = customConfirmHostsSet
        return custom.isEmpty ? ConfirmPageParser.defaultTrustedHosts : custom
    }

    public func addAllowedHost(_ host: String) {
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard URLValidator.isValidExactHost(normalized) else { return }

        if !allowedHostsSet.contains(normalized) {
            var updated = allowedHostsSet
            updated.insert(normalized)
            allowedHostsText = updated.sorted().joined(separator: ", ")
        }
    }

    @discardableResult
    public func addTrustedConfirmHost(_ host: String) -> Bool {
        guard let updated = ConfirmPageParser.mergingTrustedHost(
            host,
            into: effectiveTrustedConfirmHosts
        ) else {
            return false
        }
        trustedConfirmHostsText = updated.sorted().joined(separator: ", ")
        return true
    }

    private func resolveConfirmHostsText(freezeIfUnset: Bool = false) -> String {
        if UserDefaults.standard.object(forKey: Key.trustedConfirmHostsText) != nil {
            return UserDefaults.standard.string(forKey: Key.trustedConfirmHostsText) ?? ""
        }
        let snapshot = UserDefaults.standard.string(forKey: Key.allowedHostsText)
            .map { parseHosts($0).sorted().joined(separator: ", ") } ?? ""
        if freezeIfUnset {
            UserDefaults.standard.set(snapshot, forKey: Key.trustedConfirmHostsText)
        }
        return snapshot
    }

    private func parseHosts(_ text: String) -> Set<String> {
        let parsed = text
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0.isWhitespace })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return Set(parsed)
    }

    public var hasShownWelcomeSettings: Bool {
        get { UserDefaults.standard.bool(forKey: Key.hasShownWelcomeSettings) }
        set { UserDefaults.standard.set(newValue, forKey: Key.hasShownWelcomeSettings) }
    }

    private func boolOrDefault(_ key: String, defaultValue: Bool) -> Bool {
        if UserDefaults.standard.object(forKey: key) == nil {
            return defaultValue
        }
        return UserDefaults.standard.bool(forKey: key)
    }
}
