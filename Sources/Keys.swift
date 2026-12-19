import Cocoa
import ApplicationServices

/// Which key "next slide" presses. Previous always uses the matching back key.
enum NextKey: String, CaseIterable {
    case rightArrow, enter, space, pageDown

    var title: String {
        switch self {
        case .rightArrow: return "Right Arrow  →  (works almost everywhere)"
        case .enter: return "Return / Enter"
        case .space: return "Space"
        case .pageDown: return "Page Down"
        }
    }

    var nextCode: CGKeyCode {
        switch self {
        case .rightArrow: return 124
        case .enter: return 36
        case .space: return 49
        case .pageDown: return 121
        }
    }

    var previousCode: CGKeyCode {
        switch self {
        case .pageDown: return 116 // Page Up
        default: return 123        // Left Arrow
        }
    }

    static var current: NextKey {
        get { NextKey(rawValue: UserDefaults.standard.string(forKey: "nextKey") ?? "") ?? .rightArrow }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "nextKey") }
    }
}

enum KeySender {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func promptForTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Posts a key press to whatever app is frontmost (the widget never takes focus).
    static func send(_ command: SlideCommand) {
        let key = NextKey.current
        let code = command == .next ? key.nextCode : key.previousCode
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return }
        // Arrow / paging keys carry these flags when typed on a real keyboard.
        let flags: CGEventFlags
        switch code {
        case 123, 124: flags = [.maskNumericPad, .maskSecondaryFn]
        case 116, 121: flags = [.maskSecondaryFn]
        default: flags = []
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
