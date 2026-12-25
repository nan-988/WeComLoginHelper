import AppKit
import Carbon.HIToolbox
import Foundation

public enum DoubleTapModifier: String, CaseIterable, Codable, Equatable, Sendable {
    case command
    case option
    case control
    case shift

    public var displayString: String {
        switch self {
        case .command: return "双击 ⌘"
        case .option: return "双击 ⌥"
        case .control: return "双击 ⌃"
        case .shift: return "双击 ⇧"
        }
    }
}

public final class DoubleTapModifierDetector {
    public let maxTapDuration: TimeInterval
    public let maxDoubleTapInterval: TimeInterval

    private var activePressModifier: DoubleTapModifier?
    private var activePressTimestamp: TimeInterval = 0
    private var activePressCanceled = false
    private var lastReleasedModifier: DoubleTapModifier?
    private var lastReleaseTimestamp: TimeInterval = 0

    public init(maxTapDuration: TimeInterval = 0.35, maxDoubleTapInterval: TimeInterval = 0.38) {
        self.maxTapDuration = maxTapDuration
        self.maxDoubleTapInterval = maxDoubleTapInterval
    }

    public static func modifiers(from flags: NSEvent.ModifierFlags) -> Set<DoubleTapModifier> {
        var result: Set<DoubleTapModifier> = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.shift) { result.insert(.shift) }
        return result
    }

    public func handleFlagsChanged(
        activeModifiers: Set<DoubleTapModifier>,
        timestamp: TimeInterval
    ) -> DoubleTapModifier? {
        if activeModifiers.isEmpty {
            guard let pressing = activePressModifier else {
                return nil
            }
            let pressDuration = timestamp - activePressTimestamp
            let wasCanceled = activePressCanceled
            activePressModifier = nil
            activePressCanceled = false

            guard !wasCanceled && pressDuration >= 0 && pressDuration <= maxTapDuration else {
                lastReleasedModifier = nil
                return nil
            }

            if let previous = lastReleasedModifier,
               previous == pressing,
               (timestamp - lastReleaseTimestamp) >= 0,
               (timestamp - lastReleaseTimestamp) <= maxDoubleTapInterval {
                reset()
                return pressing
            }

            lastReleasedModifier = pressing
            lastReleaseTimestamp = timestamp
            return nil
        }

        if activeModifiers.count == 1, let single = activeModifiers.first {
            if activePressModifier == nil {
                activePressModifier = single
                activePressTimestamp = timestamp
                activePressCanceled = false
            } else if activePressModifier != single {
                activePressCanceled = true
                lastReleasedModifier = nil
            }
            return nil
        }

        // Multiple modifiers held simultaneously: cancel any tap sequence.
        activePressCanceled = true
        lastReleasedModifier = nil
        return nil
    }

    public func handleOtherKeyDown() {
        activePressCanceled = true
        lastReleasedModifier = nil
    }

    public func reset() {
        activePressModifier = nil
        activePressTimestamp = 0
        activePressCanceled = false
        lastReleasedModifier = nil
        lastReleaseTimestamp = 0
    }
}

public struct HotKeySpec: Equatable, Codable, Sendable {
    public let keyCode: UInt32
    public let carbonModifiers: UInt32
    public let doubleTapModifier: DoubleTapModifier?

    public static let defaultShortcut = HotKeySpec(
        keyCode: UInt32(kVK_ANSI_L),
        carbonModifiers: UInt32(optionKey | shiftKey)
    )

    public static let defaultCaptureOnlyShortcut = HotKeySpec(
        keyCode: UInt32(kVK_ANSI_A),
        carbonModifiers: UInt32(optionKey | shiftKey)
    )

    public static let defaultPastePinShortcut = HotKeySpec(
        keyCode: UInt32(kVK_ANSI_P),
        carbonModifiers: UInt32(optionKey | shiftKey)
    )

    public static let defaultToggleHidePinsShortcut = HotKeySpec(
        keyCode: UInt32(kVK_ANSI_H),
        carbonModifiers: UInt32(optionKey | shiftKey)
    )

    public static let functionKeyCodes: Set<UInt32> = [
        UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4),
        UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8),
        UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12),
        UInt32(kVK_F13), UInt32(kVK_F14), UInt32(kVK_F15), UInt32(kVK_F16),
        UInt32(kVK_F17), UInt32(kVK_F18), UInt32(kVK_F19), UInt32(kVK_F20)
    ]

    private static let keypadKeyCodes: Set<UInt32> = [
        UInt32(kVK_ANSI_Keypad0), UInt32(kVK_ANSI_Keypad1), UInt32(kVK_ANSI_Keypad2),
        UInt32(kVK_ANSI_Keypad3), UInt32(kVK_ANSI_Keypad4), UInt32(kVK_ANSI_Keypad5),
        UInt32(kVK_ANSI_Keypad6), UInt32(kVK_ANSI_Keypad7), UInt32(kVK_ANSI_Keypad8),
        UInt32(kVK_ANSI_Keypad9), UInt32(kVK_ANSI_KeypadDecimal), UInt32(kVK_ANSI_KeypadMultiply),
        UInt32(kVK_ANSI_KeypadPlus), UInt32(kVK_ANSI_KeypadClear), UInt32(kVK_ANSI_KeypadDivide),
        UInt32(kVK_ANSI_KeypadEnter), UInt32(kVK_ANSI_KeypadMinus), UInt32(kVK_ANSI_KeypadEquals)
    ]

    public var isFunctionKey: Bool {
        doubleTapModifier == nil && Self.functionKeyCodes.contains(keyCode)
    }

    public var isDoubleTapModifier: Bool {
        doubleTapModifier != nil
    }

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.doubleTapModifier = nil
    }

    public init(doubleTapModifier: DoubleTapModifier) {
        self.keyCode = 0
        self.carbonModifiers = 0
        self.doubleTapModifier = doubleTapModifier
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        return result
    }

    public var displayString: String {
        if let doubleTapModifier {
            return doubleTapModifier.displayString
        }
        var prefix = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { prefix += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { prefix += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { prefix += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { prefix += "⌘" }
        return prefix + Self.keyLabel(for: keyCode)
    }

    /// Snipaste-style permissive validation: only bare Esc is reserved for cancel.
    public func validationError() -> String? {
        if doubleTapModifier != nil {
            return nil
        }
        if keyCode == UInt32(kVK_Escape) && carbonModifiers == 0 {
            return "Esc 保留用于取消录制与退出截图"
        }
        return nil
    }

    /// Non-blocking UI hint when a binding overlaps common typing/system shortcuts.
    public var cautionHint: String? {
        if doubleTapModifier != nil || isFunctionKey || Self.keypadKeyCodes.contains(keyCode) {
            return nil
        }
        let hasCmd = (carbonModifiers & UInt32(cmdKey)) != 0
        let hasOpt = (carbonModifiers & UInt32(optionKey)) != 0
        let hasCtrl = (carbonModifiers & UInt32(controlKey)) != 0

        if !hasCmd && !hasOpt && !hasCtrl {
            return "提示：该按键较常用，如误触可随时清除或恢复默认"
        }

        if hasCmd && !hasOpt && !hasCtrl {
            let commonCmdKeys: Set<UInt32> = [
                UInt32(kVK_ANSI_Q), UInt32(kVK_ANSI_W), UInt32(kVK_ANSI_C),
                UInt32(kVK_ANSI_V), UInt32(kVK_ANSI_X), UInt32(kVK_ANSI_Z),
                UInt32(kVK_ANSI_S), UInt32(kVK_ANSI_A)
            ]
            if commonCmdKeys.contains(keyCode) {
                return "提示：该按键较常用，如误触可随时清除或恢复默认"
            }
        }

        return nil
    }

    public static func keyLabel(for keyCode: UInt32) -> String {
        let map: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
            kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
            kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
            kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
            kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
            kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
            kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
            kVK_ANSI_8: "8", kVK_ANSI_9: "9",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4",
            kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
            kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
            kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16",
            kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
            kVK_ANSI_Keypad0: "Num0", kVK_ANSI_Keypad1: "Num1", kVK_ANSI_Keypad2: "Num2",
            kVK_ANSI_Keypad3: "Num3", kVK_ANSI_Keypad4: "Num4", kVK_ANSI_Keypad5: "Num5",
            kVK_ANSI_Keypad6: "Num6", kVK_ANSI_Keypad7: "Num7", kVK_ANSI_Keypad8: "Num8",
            kVK_ANSI_Keypad9: "Num9", kVK_ANSI_KeypadDecimal: "Num.",
            kVK_ANSI_KeypadMultiply: "Num*", kVK_ANSI_KeypadPlus: "Num+",
            kVK_ANSI_KeypadClear: "Clear", kVK_ANSI_KeypadDivide: "Num/",
            kVK_ANSI_KeypadEnter: "Num↵", kVK_ANSI_KeypadMinus: "Num-",
            kVK_ANSI_KeypadEquals: "Num=",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_Tab: "Tab", kVK_Space: "Space", kVK_Return: "Return",
            kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "PgUp", kVK_PageDown: "PgDn",
            kVK_Escape: "Esc",
            kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=",
            kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
            kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'",
            kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".",
            kVK_ANSI_Slash: "/", kVK_ANSI_Backslash: "\\",
            kVK_ANSI_Grave: "`"
        ]
        return map[Int(keyCode)] ?? "Key(\(keyCode))"
    }

    public static func conflict(
        for candidate: HotKeySpec,
        action: HotKeyAction,
        in bindings: [HotKeyAction: HotKeySpec]
    ) -> HotKeyAction? {
        for (otherAction, spec) in bindings where otherAction != action {
            if spec == candidate {
                return otherAction
            }
        }
        return nil
    }
}

public enum HotKeyCategory: String, CaseIterable, Identifiable, Sendable {
    case capture
    case pin
    case system

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .capture: return "截屏与扫码"
        case .pin: return "贴图管理"
        case .system: return "系统控制"
        }
    }
}

public enum HotKeyAction: String, CaseIterable, Codable, Identifiable, Sendable {
    // 截屏与扫码
    case capture
    case captureOnly
    case captureAndCopy
    case captureAndPin
    case delayedCapture
    case repeatLastCapture
    // 贴图管理
    case pasteToPin
    case toggleHidePins
    case toggleClickThroughPins
    case closeAllPins
    // 系统控制
    case openPreferences

    public var id: String { rawValue }

    public var category: HotKeyCategory {
        switch self {
        case .capture, .captureOnly, .captureAndCopy, .captureAndPin, .delayedCapture, .repeatLastCapture:
            return .capture
        case .pasteToPin, .toggleHidePins, .toggleClickThroughPins, .closeAllPins:
            return .pin
        case .openPreferences:
            return .system
        }
    }

    public static func actions(in category: HotKeyCategory) -> [HotKeyAction] {
        allCases.filter { $0.category == category }
    }

    public var displayName: String {
        switch self {
        case .capture: return "框选截图 / 扫码登录"
        case .captureOnly: return "仅框选截图（不识别登录）"
        case .captureAndCopy: return "截屏并自动复制"
        case .captureAndPin: return "截屏并自动贴图"
        case .delayedCapture: return "延时截屏"
        case .repeatLastCapture: return "重复上次选区截屏"
        case .pasteToPin: return "剪贴板贴图"
        case .toggleHidePins: return "隐藏 / 显示全部贴图"
        case .toggleClickThroughPins: return "切换全部贴图鼠标穿透"
        case .closeAllPins: return "关闭全部贴图"
        case .openPreferences: return "打开偏好设置"
        }
    }

    public var defaultSpec: HotKeySpec? {
        switch self {
        case .capture: return .defaultShortcut
        case .captureOnly: return .defaultCaptureOnlyShortcut
        case .pasteToPin: return .defaultPastePinShortcut
        case .toggleHidePins: return .defaultToggleHidePinsShortcut
        case .captureAndCopy, .captureAndPin, .delayedCapture, .repeatLastCapture, .toggleClickThroughPins, .closeAllPins, .openPreferences:
            return nil
        }
    }
}
