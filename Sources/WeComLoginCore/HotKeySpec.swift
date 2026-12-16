import AppKit
import Carbon.HIToolbox
import Foundation

public struct HotKeySpec: Equatable, Codable {
    public let keyCode: UInt32
    public let carbonModifiers: UInt32

    public static let defaultShortcut = HotKeySpec(
        keyCode: UInt32(kVK_ANSI_L),
        carbonModifiers: UInt32(optionKey | shiftKey)
    )

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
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
        var prefix = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { prefix += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { prefix += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { prefix += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { prefix += "⌘" }
        return prefix + Self.keyLabel(for: keyCode)
    }

    public func validationError() -> String? {
        let primaryMask = UInt32(cmdKey | optionKey | controlKey)
        if (carbonModifiers & primaryMask) == 0 {
            return "请至少包含 ⌘、⌥ 或 ⌃ 中的一个修饰键"
        }

        let hasCmd = (carbonModifiers & UInt32(cmdKey)) != 0
        let hasOpt = (carbonModifiers & UInt32(optionKey)) != 0
        let hasCtrl = (carbonModifiers & UInt32(controlKey)) != 0
        let hasShift = (carbonModifiers & UInt32(shiftKey)) != 0

        if hasCmd && !hasOpt && !hasCtrl {
            if !hasShift {
                let reservedCmdKeys: Set<UInt32> = [
                    UInt32(kVK_ANSI_Q),
                    UInt32(kVK_ANSI_W),
                    UInt32(kVK_ANSI_H),
                    UInt32(kVK_Tab),
                    UInt32(kVK_Space),
                    UInt32(kVK_ANSI_C),
                    UInt32(kVK_ANSI_V),
                    UInt32(kVK_ANSI_X),
                    UInt32(kVK_ANSI_A),
                    UInt32(kVK_ANSI_Z),
                    UInt32(kVK_ANSI_S)
                ]
                if reservedCmdKeys.contains(keyCode) {
                    return "「\(displayString)」为系统常用快捷键，请换一个组合"
                }
            } else if keyCode == UInt32(kVK_ANSI_Q) {
                return "「⌘⇧Q」为系统退出登录快捷键，请换一个组合"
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
            kVK_Space: "Space", kVK_Return: "Return",
            kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=",
            kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
            kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'",
            kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".",
            kVK_ANSI_Slash: "/", kVK_ANSI_Backslash: "\\",
            kVK_ANSI_Grave: "`"
        ]
        return map[Int(keyCode)] ?? "Key(\(keyCode))"
    }
}
