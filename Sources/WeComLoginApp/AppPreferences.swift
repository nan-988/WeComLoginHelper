import Foundation
import WeComLoginCore

public final class AppPreferences {
    public static let shared = AppPreferences()

    private enum Key {
        static let targetChat = "WeComLoginHelper.targetChat"
        static let customChats = "WeComLoginHelper.customChats"
        static let hotKeyData = "WeComLoginHelper.hotKeySpec"
        static let legacyHotKeyPreset = "WeComLoginHelper.hotKeyPreset"
        static let autoConfirm = "WeComLoginHelper.autoConfirm"
        static let autoLoginOnQR = "WeComLoginHelper.autoLoginOnQR"
        static let closeConfirmWindow = "WeComLoginHelper.closeConfirmWindow"
        static let restoreChat = "WeComLoginHelper.restoreChat"
        static let keepHiddenAfter = "WeComLoginHelper.keepHiddenAfter"
        static let interceptWeComCloseToHide = "WeComLoginHelper.interceptWeComCloseToHide"
        static let allowedHostsText = "WeComLoginHelper.allowedHostsText"
        static let trustedConfirmHostsText = "WeComLoginHelper.trustedConfirmHostsText"
    }

    public let presetChats = ["文件传输助手"]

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

    public var hotKey: HotKeySpec {
        get {
            if let data = UserDefaults.standard.data(forKey: Key.hotKeyData),
               let spec = try? JSONDecoder().decode(HotKeySpec.self, from: data) {
                return spec
            }
            if let legacy = UserDefaults.standard.string(forKey: Key.legacyHotKeyPreset) {
                switch legacy {
                case "controlOptionL":
                    return HotKeySpec(keyCode: 37, carbonModifiers: 0x1800) // controlKey | optionKey
                case "optionShiftS":
                    return HotKeySpec(keyCode: 1, carbonModifiers: 0x0A00) // optionKey | shiftKey
                default:
                    return .defaultShortcut
                }
            }
            return .defaultShortcut
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: Key.hotKeyData)
            }
        }
    }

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
        get { boolOrDefault(Key.keepHiddenAfter, defaultValue: true) }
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

    private func boolOrDefault(_ key: String, defaultValue: Bool) -> Bool {
        if UserDefaults.standard.object(forKey: key) == nil {
            return defaultValue
        }
        return UserDefaults.standard.bool(forKey: key)
    }
}
