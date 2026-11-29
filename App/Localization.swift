import AppKit
import Carbon.HIToolbox
import Foundation

enum AppLanguage: String, CaseIterable {
    case system
    case zh
    case en

    var isEnglish: Bool {
        switch self {
        case .en: return true
        case .zh: return false
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return !preferred.hasPrefix("zh")
        }
    }
}

enum L10n {
    static var current: AppLanguage = {
        let d = UserDefaults.standard
        if let raw = d.string(forKey: "zhun.language") ?? d.string(forKey: "ack.language"),
           let parsed = AppLanguage(rawValue: raw) {
            return parsed
        }
        return .system
    }()

    static var isEnglish: Bool { current.isEnglish }

    static func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }
}

enum MenuBarIconLoader {
    private static var cachedTemplate: NSImage?
    private static var cachedHeader: NSImage?

    static func templateImage() -> NSImage? {
        if let cached = cachedTemplate {
            return cached
        }
        let targetSize = NSSize(width: 18, height: 18)
        let image = NSImage(size: targetSize)
        var added = false

        let candidates: [(String, String)] = [
            ("MenuBarIconTemplate", "png"),
            ("MenuBarIconTemplate@2x", "png"),
        ]
        for (name, ext) in candidates {
            if let url = Bundle.main.url(forResource: name, withExtension: ext),
               let data = try? Data(contentsOf: url),
               let rep = NSBitmapImageRep(data: data) {
                rep.size = targetSize
                image.addRepresentation(rep)
                added = true
            }
        }
        guard added else { return nil }
        image.isTemplate = true
        image.accessibilityDescription = "Zhun"
        cachedTemplate = image
        return image
    }

    static func headerImage() -> NSImage? {
        if let cached = cachedHeader {
            return cached
        }
        let targetSize = NSSize(width: 26, height: 26)
        let image = NSImage(size: targetSize)
        var added = false

        let candidates: [(String, String)] = [
            ("HeaderIcon", "png"),
            ("HeaderIcon@2x", "png"),
        ]
        for (name, ext) in candidates {
            if let url = Bundle.main.url(forResource: name, withExtension: ext),
               let data = try? Data(contentsOf: url),
               let rep = NSBitmapImageRep(data: data) {
                rep.size = targetSize
                image.addRepresentation(rep)
                added = true
            }
        }
        guard added else { return nil }
        image.isTemplate = false
        image.accessibilityDescription = "Zhun"
        cachedHeader = image
        return image
    }
}

struct HotKeyConfig: Equatable {
    var enabled: Bool
    var keyCode: UInt32
    var carbonModifiers: UInt32

    static let defaultConfig = HotKeyConfig(
        enabled: true,
        keyCode: UInt32(kVK_ANSI_Z),
        carbonModifiers: UInt32(controlKey | optionKey)
    )

    static func load() -> HotKeyConfig {
        let d = UserDefaults.standard
        let enabled = (d.object(forKey: "zhun.hotkey.enabled") as? Bool)
            ?? (d.object(forKey: "ack.hotkey.enabled") as? Bool)
            ?? true
        let keyCode = (d.object(forKey: "zhun.hotkey.keyCode") as? Int)
            ?? (d.object(forKey: "ack.hotkey.keyCode") as? Int)
        let modifiers = (d.object(forKey: "zhun.hotkey.modifiers") as? Int)
            ?? (d.object(forKey: "ack.hotkey.modifiers") as? Int)
        if let kc = keyCode, let mods = modifiers, mods != 0 {
            return HotKeyConfig(enabled: enabled, keyCode: UInt32(kc), carbonModifiers: UInt32(mods))
        }
        return HotKeyConfig(enabled: enabled, keyCode: defaultConfig.keyCode, carbonModifiers: defaultConfig.carbonModifiers)
    }

    func save() {
        let d = UserDefaults.standard
        d.set(enabled, forKey: "zhun.hotkey.enabled")
        d.set(Int(keyCode), forKey: "zhun.hotkey.keyCode")
        d.set(Int(carbonModifiers), forKey: "zhun.hotkey.modifiers")
    }

    static func from(event: NSEvent) -> HotKeyConfig? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbon: UInt32 = 0
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }

        // Require at least one primary modifier (Control, Option, or Command)
        let primaryMask = UInt32(controlKey | optionKey | cmdKey)
        guard (carbon & primaryMask) != 0 else { return nil }

        let code = UInt32(event.keyCode)
        guard keyLabel(for: code) != nil else { return nil }
        return HotKeyConfig(enabled: true, keyCode: code, carbonModifiers: carbon)
    }

    var displayString: String {
        guard enabled else { return L10n.t("已停用", "Off") }
        var out = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { out += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { out += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { out += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { out += "⌘" }
        out += HotKeyConfig.keyLabel(for: keyCode) ?? "?"
        return out
    }

    static func keyLabel(for keyCode: UInt32) -> String? {
        let map: [UInt32: String] = [
            UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C",
            UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F",
            UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_I): "I",
            UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
            UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O",
            UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R",
            UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T", UInt32(kVK_ANSI_U): "U",
            UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
            UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
            UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2",
            UInt32(kVK_ANSI_3): "3", UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5",
            UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7", UInt32(kVK_ANSI_8): "8",
            UInt32(kVK_ANSI_9): "9",
            UInt32(kVK_Space): "Space",
            UInt32(kVK_Return): "↩",
            UInt32(kVK_Tab): "⇥",
            UInt32(kVK_ANSI_Minus): "-",
            UInt32(kVK_ANSI_Equal): "=",
            UInt32(kVK_ANSI_LeftBracket): "[",
            UInt32(kVK_ANSI_RightBracket): "]",
            UInt32(kVK_ANSI_Semicolon): ";",
            UInt32(kVK_ANSI_Quote): "'",
            UInt32(kVK_ANSI_Comma): ",",
            UInt32(kVK_ANSI_Period): ".",
            UInt32(kVK_ANSI_Slash): "/",
            UInt32(kVK_ANSI_Backslash): "\\",
            UInt32(kVK_ANSI_Grave): "`",
            UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3",
            UInt32(kVK_F4): "F4", UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6",
            UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8", UInt32(kVK_F9): "F9",
            UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
        ]
        return map[keyCode]
    }
}
