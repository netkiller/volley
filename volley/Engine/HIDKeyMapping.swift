//
//  HIDKeyMapping.swift
//  volley
//
//  Maps USB HID Keyboard/Keypad usage codes (Page 0x07) to macOS virtual key codes (kVK_*),
//  and provides structured icon/text tokens for control keys (Command, Option, Control, Shift, etc.).
//

import AppKit
import Carbon.HIToolbox
import Foundation

/// A single visual keycap token for rendering scanned keys & macro shortcuts.
/// Control/modifier/navigation keys carry an SF Symbol (`sfSymbol`) so the UI renders crisp system icons.
struct KeyCapToken: Identifiable, Equatable, Hashable {
    let id: String
    let sfSymbol: String?
    let label: String?
    let tooltip: String

    init(sfSymbol: String? = nil, label: String? = nil, tooltip: String) {
        self.id = "\(sfSymbol ?? "")|\(label ?? "")|\(tooltip)"
        self.sfSymbol = sfSymbol
        self.label = label
        self.tooltip = tooltip
    }
}

enum HIDKeyMapping {
    /// Relevant modifier mask preserved for macro trigger combinations.
    static let macroModifierMask: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    /// USB HID Keyboard/Keypad modifier usages (Left/Right Control, Shift, Alt, GUI).
    static func isModifierHIDUsage(_ usage: UInt32) -> Bool {
        return usage >= 0xE0 && usage <= 0xE7
    }

    /// Maps a USB HID modifier usage (0xE0..0xE7) to its corresponding NSEvent.ModifierFlags bit.
    static func modifierFlag(forHIDUsage usage: UInt32) -> NSEvent.ModifierFlags? {
        switch usage {
        case 0xE0, 0xE4: return .control
        case 0xE1, 0xE5: return .shift
        case 0xE2, 0xE6: return .option
        case 0xE3, 0xE7: return .command
        default: return nil
        }
    }

    /// macOS virtual key codes for standalone modifier keys (including Caps Lock & Fn).
    static func isModifierKeyCode(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_Command, kVK_RightCommand,
             kVK_Shift, kVK_RightShift,
             kVK_Option, kVK_RightOption,
             kVK_Control, kVK_RightControl,
             kVK_CapsLock, kVK_Function:
            return true
        default:
            return false
        }
    }

    /// Maps a standalone modifier virtual keyCode to its NSEvent.ModifierFlags bit (if applicable).
    static func modifierFlag(forKeyCode keyCode: UInt16) -> NSEvent.ModifierFlags? {
        switch Int(keyCode) {
        case kVK_Command, kVK_RightCommand: return .command
        case kVK_Shift, kVK_RightShift: return .shift
        case kVK_Option, kVK_RightOption: return .option
        case kVK_Control, kVK_RightControl: return .control
        case kVK_CapsLock: return .capsLock
        case kVK_Function: return .function
        default: return nil
        }
    }

    /// USB HID Usage (Page 0x07) -> macOS virtual keyCode.
    static let hidUsageToMacKeyCode: [UInt32: UInt16] = [
        // Letters A-Z
        0x04: UInt16(kVK_ANSI_A),
        0x05: UInt16(kVK_ANSI_B),
        0x06: UInt16(kVK_ANSI_C),
        0x07: UInt16(kVK_ANSI_D),
        0x08: UInt16(kVK_ANSI_E),
        0x09: UInt16(kVK_ANSI_F),
        0x0A: UInt16(kVK_ANSI_G),
        0x0B: UInt16(kVK_ANSI_H),
        0x0C: UInt16(kVK_ANSI_I),
        0x0D: UInt16(kVK_ANSI_J),
        0x0E: UInt16(kVK_ANSI_K),
        0x0F: UInt16(kVK_ANSI_L),
        0x10: UInt16(kVK_ANSI_M),
        0x11: UInt16(kVK_ANSI_N),
        0x12: UInt16(kVK_ANSI_O),
        0x13: UInt16(kVK_ANSI_P),
        0x14: UInt16(kVK_ANSI_Q),
        0x15: UInt16(kVK_ANSI_R),
        0x16: UInt16(kVK_ANSI_S),
        0x17: UInt16(kVK_ANSI_T),
        0x18: UInt16(kVK_ANSI_U),
        0x19: UInt16(kVK_ANSI_V),
        0x1A: UInt16(kVK_ANSI_W),
        0x1B: UInt16(kVK_ANSI_X),
        0x1C: UInt16(kVK_ANSI_Y),
        0x1D: UInt16(kVK_ANSI_Z),

        // Top-row numbers 1-0
        0x1E: UInt16(kVK_ANSI_1),
        0x1F: UInt16(kVK_ANSI_2),
        0x20: UInt16(kVK_ANSI_3),
        0x21: UInt16(kVK_ANSI_4),
        0x22: UInt16(kVK_ANSI_5),
        0x23: UInt16(kVK_ANSI_6),
        0x24: UInt16(kVK_ANSI_7),
        0x25: UInt16(kVK_ANSI_8),
        0x26: UInt16(kVK_ANSI_9),
        0x27: UInt16(kVK_ANSI_0),

        // Editing & Punctuation
        0x28: UInt16(kVK_Return),
        0x29: UInt16(kVK_Escape),
        0x2A: UInt16(kVK_Delete),
        0x2B: UInt16(kVK_Tab),
        0x2C: UInt16(kVK_Space),
        0x2D: UInt16(kVK_ANSI_Minus),
        0x2E: UInt16(kVK_ANSI_Equal),
        0x2F: UInt16(kVK_ANSI_LeftBracket),
        0x30: UInt16(kVK_ANSI_RightBracket),
        0x31: UInt16(kVK_ANSI_Backslash),
        0x32: UInt16(kVK_ANSI_Backslash),
        0x33: UInt16(kVK_ANSI_Semicolon),
        0x34: UInt16(kVK_ANSI_Quote),
        0x35: UInt16(kVK_ANSI_Grave),
        0x36: UInt16(kVK_ANSI_Comma),
        0x37: UInt16(kVK_ANSI_Period),
        0x38: UInt16(kVK_ANSI_Slash),
        0x39: UInt16(kVK_CapsLock),

        // Function keys F1-F20
        0x3A: UInt16(kVK_F1),
        0x3B: UInt16(kVK_F2),
        0x3C: UInt16(kVK_F3),
        0x3D: UInt16(kVK_F4),
        0x3E: UInt16(kVK_F5),
        0x3F: UInt16(kVK_F6),
        0x40: UInt16(kVK_F7),
        0x41: UInt16(kVK_F8),
        0x42: UInt16(kVK_F9),
        0x43: UInt16(kVK_F10),
        0x44: UInt16(kVK_F11),
        0x45: UInt16(kVK_F12),
        0x68: UInt16(kVK_F13),
        0x69: UInt16(kVK_F14),
        0x6A: UInt16(kVK_F15),
        0x6B: UInt16(kVK_F16),
        0x6C: UInt16(kVK_F17),
        0x6D: UInt16(kVK_F18),
        0x6E: UInt16(kVK_F19),
        0x6F: UInt16(kVK_F20),

        // PrintScreen / ScrollLock / Pause (macOS maps these to F13/F14/F15 & Brightness Down/Up)
        0x46: UInt16(kVK_F13),
        0x47: UInt16(kVK_F14),
        0x48: UInt16(kVK_F15),

        // Navigation
        0x49: UInt16(kVK_Help),
        0x4A: UInt16(kVK_Home),
        0x4B: UInt16(kVK_PageUp),
        0x4C: UInt16(kVK_ForwardDelete),
        0x4D: UInt16(kVK_End),
        0x4E: UInt16(kVK_PageDown),
        0x4F: UInt16(kVK_RightArrow),
        0x50: UInt16(kVK_LeftArrow),
        0x51: UInt16(kVK_DownArrow),
        0x52: UInt16(kVK_UpArrow),

        // Numeric Keypad
        0x53: UInt16(kVK_ANSI_KeypadClear),
        0x54: UInt16(kVK_ANSI_KeypadDivide),
        0x55: UInt16(kVK_ANSI_KeypadMultiply),
        0x56: UInt16(kVK_ANSI_KeypadMinus),
        0x57: UInt16(kVK_ANSI_KeypadPlus),
        0x58: UInt16(kVK_ANSI_KeypadEnter),
        0x59: UInt16(kVK_ANSI_Keypad1),
        0x5A: UInt16(kVK_ANSI_Keypad2),
        0x5B: UInt16(kVK_ANSI_Keypad3),
        0x5C: UInt16(kVK_ANSI_Keypad4),
        0x5D: UInt16(kVK_ANSI_Keypad5),
        0x5E: UInt16(kVK_ANSI_Keypad6),
        0x5F: UInt16(kVK_ANSI_Keypad7),
        0x60: UInt16(kVK_ANSI_Keypad8),
        0x61: UInt16(kVK_ANSI_Keypad9),
        0x62: UInt16(kVK_ANSI_Keypad0),
        0x63: UInt16(kVK_ANSI_KeypadDecimal),
        0x64: UInt16(kVK_ISO_Section),
        0x67: UInt16(kVK_ANSI_KeypadEquals),
        0xBB: UInt16(kVK_Delete),
        0xD8: UInt16(kVK_ANSI_KeypadClear),

        // Modifiers (Left/Right Control, Shift, Option, Command)
        0xE0: UInt16(kVK_Control),
        0xE1: UInt16(kVK_Shift),
        0xE2: UInt16(kVK_Option),
        0xE3: UInt16(kVK_Command),
        0xE4: UInt16(kVK_RightControl),
        0xE5: UInt16(kVK_RightShift),
        0xE6: UInt16(kVK_RightOption),
        0xE7: UInt16(kVK_RightCommand),
    ]

    /// Reverse lookup: macOS virtual keyCode -> USB HID Usage (Page 0x07).
    static let macKeyCodeToHIDUsage: [UInt16: UInt32] = {
        var reverse: [UInt16: UInt32] = [:]
        for (usage, keyCode) in hidUsageToMacKeyCode {
            if reverse[keyCode] == nil || usage < reverse[keyCode]! {
                reverse[keyCode] = usage
            }
        }
        return reverse
    }()

    static func macKeyCode(forHIDUsage usage: UInt32) -> UInt16? {
        hidUsageToMacKeyCode[usage]
    }

    static func hidUsage(forMacKeyCode keyCode: UInt16) -> UInt32 {
        macKeyCodeToHIDUsage[keyCode] ?? 0
    }

    static func keyName(forKeyCode keyCode: UInt16, hidUsage: UInt32 = 0) -> String {
        switch hidUsage {
        case 0x46: return "PrtSc"
        case 0x47: return "ScrLk"
        case 0x48: return "Pause"
        default: break
        }
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"

        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"

        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ISO_Section: return "§"

        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Space: return "Space"
        case kVK_Delete: return "Delete"
        case kVK_ForwardDelete: return "Forward Delete"
        case kVK_Escape: return "Esc"

        case kVK_Command: return "⌘"
        case kVK_RightCommand: return "右⌘"
        case kVK_Option: return "⌥"
        case kVK_RightOption: return "右⌥"
        case kVK_Control: return "⌃"
        case kVK_RightControl: return "右⌃"
        case kVK_Shift: return "⇧"
        case kVK_RightShift: return "右⇧"
        case kVK_CapsLock: return "⇪"
        case kVK_Function: return "Fn"

        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"

        case kVK_Help: return "Insert"
        case kVK_Home: return "Home"
        case kVK_End: return "End"
        case kVK_PageUp: return "PageUp"
        case kVK_PageDown: return "PageDown"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"

        case kVK_ANSI_Keypad0: return "小键盘 0"
        case kVK_ANSI_Keypad1: return "小键盘 1"
        case kVK_ANSI_Keypad2: return "小键盘 2"
        case kVK_ANSI_Keypad3: return "小键盘 3"
        case kVK_ANSI_Keypad4: return "小键盘 4"
        case kVK_ANSI_Keypad5: return "小键盘 5"
        case kVK_ANSI_Keypad6: return "小键盘 6"
        case kVK_ANSI_Keypad7: return "小键盘 7"
        case kVK_ANSI_Keypad8: return "小键盘 8"
        case kVK_ANSI_Keypad9: return "小键盘 9"
        case kVK_ANSI_KeypadDecimal: return "小键盘 ."
        case kVK_ANSI_KeypadPlus: return "小键盘 +"
        case kVK_ANSI_KeypadMinus: return "小键盘 -"
        case kVK_ANSI_KeypadMultiply: return "小键盘 *"
        case kVK_ANSI_KeypadDivide: return "小键盘 /"
        case kVK_ANSI_KeypadEnter: return "小键盘 Enter"
        case kVK_ANSI_KeypadEquals: return "小键盘 ="
        case kVK_ANSI_KeypadClear: return "NumLock"

        default:
            return "Key(\(keyCode))"
        }
    }

    /// Returns visual keycap tokens for modifier flags alone (used for live scanning preview).
    static func modifierTokens(for modifiers: NSEvent.ModifierFlags) -> [KeyCapToken] {
        let masked = modifiers.intersection(macroModifierMask)
        var tokens: [KeyCapToken] = []
        if masked.contains(.control) {
            tokens.append(KeyCapToken(sfSymbol: "control", tooltip: "Control"))
        }
        if masked.contains(.option) {
            tokens.append(KeyCapToken(sfSymbol: "option", tooltip: "Option"))
        }
        if masked.contains(.shift) {
            tokens.append(KeyCapToken(sfSymbol: "shift", tooltip: "Shift"))
        }
        if masked.contains(.command) {
            tokens.append(KeyCapToken(sfSymbol: "command", tooltip: "Command"))
        }
        return tokens
    }

    /// Returns the visual keycap token for a single virtual keyCode, using SF Symbols for control/special keys.
    static func keyToken(forKeyCode keyCode: UInt16, hidUsage: UInt32 = 0) -> KeyCapToken {
        switch hidUsage {
        case 0x46:
            return KeyCapToken(label: "PrtSc", tooltip: "Print Screen (F13)")
        case 0x47:
            return KeyCapToken(label: "ScrLk", tooltip: "Scroll Lock (F14)")
        case 0x48:
            return KeyCapToken(label: "Pause", tooltip: "Pause / Break (F15)")
        default:
            break
        }
        switch Int(keyCode) {
        case kVK_Command:
            return KeyCapToken(sfSymbol: "command", tooltip: "左 Command")
        case kVK_RightCommand:
            return KeyCapToken(sfSymbol: "command", label: "R", tooltip: "右 Command")
        case kVK_Option:
            return KeyCapToken(sfSymbol: "option", tooltip: "左 Option")
        case kVK_RightOption:
            return KeyCapToken(sfSymbol: "option", label: "R", tooltip: "右 Option")
        case kVK_Control:
            return KeyCapToken(sfSymbol: "control", tooltip: "左 Control")
        case kVK_RightControl:
            return KeyCapToken(sfSymbol: "control", label: "R", tooltip: "右 Control")
        case kVK_Shift:
            return KeyCapToken(sfSymbol: "shift", tooltip: "左 Shift")
        case kVK_RightShift:
            return KeyCapToken(sfSymbol: "shift", label: "R", tooltip: "右 Shift")
        case kVK_CapsLock:
            return KeyCapToken(sfSymbol: "capslock", tooltip: "Caps Lock")
        case kVK_Function:
            return KeyCapToken(sfSymbol: "globe", tooltip: "Fn")
        case kVK_Return:
            return KeyCapToken(sfSymbol: "return", tooltip: "Return")
        case kVK_ANSI_KeypadEnter:
            return KeyCapToken(sfSymbol: "return", label: "Num", tooltip: "小键盘 Enter")
        case kVK_Delete:
            return KeyCapToken(sfSymbol: "delete.left", tooltip: "Backspace / Delete")
        case kVK_ForwardDelete:
            return KeyCapToken(sfSymbol: "delete.right", tooltip: "Forward Delete")
        case kVK_Escape:
            return KeyCapToken(sfSymbol: "escape", tooltip: "Escape (⎋)")
        case kVK_Tab:
            return KeyCapToken(sfSymbol: "arrow.right.to.line", tooltip: "Tab (⇥)")
        case kVK_Space:
            return KeyCapToken(sfSymbol: "space", tooltip: "Space")
        case kVK_LeftArrow:
            return KeyCapToken(sfSymbol: "arrow.left", tooltip: "左方向键")
        case kVK_RightArrow:
            return KeyCapToken(sfSymbol: "arrow.right", tooltip: "右方向键")
        case kVK_UpArrow:
            return KeyCapToken(sfSymbol: "arrow.up", tooltip: "上方向键")
        case kVK_DownArrow:
            return KeyCapToken(sfSymbol: "arrow.down", tooltip: "下方向键")
        case kVK_Home:
            return KeyCapToken(sfSymbol: "arrow.up.left", tooltip: "Home (↖)")
        case kVK_End:
            return KeyCapToken(sfSymbol: "arrow.down.right", tooltip: "End (↘)")
        default:
            let name = keyName(forKeyCode: keyCode)
            return KeyCapToken(label: name, tooltip: name)
        }
    }

    /// Returns the full sequence of visual keycap tokens for a shortcut (e.g. [⌘ icon, O]).
    static func shortcutTokens(keyCode: UInt16, modifierRawValue: UInt, hidUsage: UInt32 = 0) -> [KeyCapToken] {
        let mods = NSEvent.ModifierFlags(rawValue: modifierRawValue).intersection(macroModifierMask)
        var tokens = modifierTokens(for: mods)
        tokens.append(keyToken(forKeyCode: keyCode, hidUsage: hidUsage))
        return tokens
    }

    static func formatShortcut(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, hidUsage: UInt32 = 0) -> String {
        let masked = modifiers.intersection(macroModifierMask)
        var prefix = ""
        if masked.contains(.control) { prefix += "⌃" }
        if masked.contains(.option) { prefix += "⌥" }
        if masked.contains(.shift) { prefix += "⇧" }
        if masked.contains(.command) { prefix += "⌘" }
        return prefix + keyName(forKeyCode: keyCode, hidUsage: hidUsage)
    }

    /// Plain text key name displayed beside icon keycaps (e.g. "Home", "Esc", "Command + O") so icons are never duplicated as symbols.
    static func readableKeyName(forKeyCode keyCode: UInt16, hidUsage: UInt32 = 0) -> String {
        switch Int(keyCode) {
        case kVK_Command: return "Command"
        case kVK_RightCommand: return "Right Command"
        case kVK_Option: return "Option"
        case kVK_RightOption: return "Right Option"
        case kVK_Control: return "Control"
        case kVK_RightControl: return "Right Control"
        case kVK_Shift: return "Shift"
        case kVK_RightShift: return "Right Shift"
        case kVK_CapsLock: return "Caps Lock"
        case kVK_Function: return "Fn"
        case kVK_LeftArrow: return "Left"
        case kVK_RightArrow: return "Right"
        case kVK_UpArrow: return "Up"
        case kVK_DownArrow: return "Down"
        default:
            return keyName(forKeyCode: keyCode, hidUsage: hidUsage)
        }
    }

    static func formatReadableShortcut(keyCode: UInt16, modifierRawValue: UInt, hidUsage: UInt32 = 0) -> String {
        let masked = NSEvent.ModifierFlags(rawValue: modifierRawValue).intersection(macroModifierMask)
        var parts: [String] = []
        if masked.contains(.control) { parts.append("Control") }
        if masked.contains(.option) { parts.append("Option") }
        if masked.contains(.shift) { parts.append("Shift") }
        if masked.contains(.command) { parts.append("Command") }
        parts.append(readableKeyName(forKeyCode: keyCode, hidUsage: hidUsage))
        return parts.joined(separator: " + ")
    }

    static func normalizedModifierRawValue(_ modifiers: NSEvent.ModifierFlags) -> UInt {
        modifiers.intersection(macroModifierMask).rawValue
    }
}
