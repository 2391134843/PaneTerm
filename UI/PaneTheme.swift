import AppKit

extension Notification.Name {
    static let paneThemeDidChange = Notification.Name("PaneTerm.themeDidChange")
    static let paneHighlightingDidChange = Notification.Name("PaneTerm.highlightingDidChange")
}

private func rgb(_ value: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
            green: CGFloat((value >> 8) & 255) / 255,
            blue: CGFloat(value & 255) / 255, alpha: 1)
}

enum PaneTheme: String, CaseIterable {
    case selenizedLight
    case cursorDark

    private static let preference = "PaneTermAppearance"
    private static let highlightPreference = "PaneTermHighlightWarnings"
    private(set) static var current = UserDefaults.standard.string(forKey: preference)
        .flatMap(PaneTheme.init(rawValue:)) ?? .selenizedLight
    private(set) static var highlightingEnabled = UserDefaults.standard.object(forKey: highlightPreference) as? Bool ?? true

    static func setHighlighting(_ enabled: Bool) {
        guard highlightingEnabled != enabled else { return }
        highlightingEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: highlightPreference)
        NotificationCenter.default.post(name: .paneHighlightingDidChange, object: nil)
    }

    var title: String {
        self == .selenizedLight ? "Better Selenized Light（浅色）" : "Cursor Dark（深色）"
    }

    var appearance: NSAppearance? {
        NSAppearance(named: self == .selenizedLight ? .aqua : .darkAqua)
    }

    func select() {
        guard Self.current != self else { return }
        Self.current = self
        UserDefaults.standard.set(rawValue, forKey: Self.preference)
        NSApp.appearance = appearance
        NotificationCenter.default.post(name: .paneThemeDidChange, object: nil)
    }

    var terminalBackground: NSColor { rgb(self == .selenizedLight ? 0xFDF6E3 : 0x141414) }
    var terminalForeground: NSColor { rgb(self == .selenizedLight ? 0x333333 : 0xF0F0F0) }
    var caret: NSColor { terminalForeground }
    // Opaque equivalents avoid blending the selection twice in the terminal renderer.
    var selection: NSColor { rgb(self == .selenizedLight ? 0xDDD6C1 : 0x2E2E2E) }

    var chrome: NSColor { rgb(self == .selenizedLight ? 0xEEE8D5 : 0x141414) }
    var workspace: NSColor { rgb(self == .selenizedLight ? 0xE5DFCF : 0x0D0D0D) }
    var inactiveHeader: NSColor { rgb(self == .selenizedLight ? 0xE8E1CE : 0x141414) }
    var activeHeader: NSColor { rgb(self == .selenizedLight ? 0xFDF6E3 : 0x202020) }
    var border: NSColor { rgb(self == .selenizedLight ? 0xDDD6C1 : 0x292929) }
    var secondary: NSColor { rgb(self == .selenizedLight ? 0x586E75 : 0xAAAAAA) }
    var accent: NSColor { rgb(self == .selenizedLight ? 0x216E68 : 0x81A1C1) }
    var accentLine: NSColor { rgb(self == .selenizedLight ? 0x2AA198 : 0x81A1C1) }
    var errorInk: NSColor { rgb(self == .selenizedLight ? 0xA33740 : 0xE88B98) }
    var warningInk: NSColor { rgb(self == .selenizedLight ? 0x835B19 : 0xD8AF72) }

    var ansi: [UInt32] {
        switch self {
        case .selenizedLight:
            return [0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0xEEE8D5,
                    0x586E75, 0xCB4B16, 0x586E75, 0x657B83, 0x839496, 0x6C71C4, 0x93A1A1, 0xEEE8D5]
        case .cursorDark:
            return [0x242424, 0xFC6B83, 0x3FA266, 0xD2943E, 0x81A1C1, 0xB48EAD, 0x88C0D0, 0xF0F0F0,
                    0x989898, 0xFC6B83, 0x70B489, 0xF1B467, 0x87A6C4, 0xB48EAD, 0x88C0D0, 0xFFFFFF]
        }
    }
}
