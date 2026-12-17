import Foundation

/// A hotkey chord, for example `ctrl+opt+a`.
///
/// The text form is the value of `AnnotateSettings.hotkey`. The parser
/// accepts aliases (`control`, `alt`, `⌥`, `command`) and writes one
/// canonical form, so two spellings of one chord compare equal.
public struct HotkeyChord: Sendable, Hashable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)
    }

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case empty
        case unknownModifier(String)
        case unknownKey(String)
        case needsModifier
        case reserved(String)

        public var description: String {
            switch self {
            case .empty: return "The hotkey is empty."
            case .unknownModifier(let m): return "Unknown modifier: \(m). Use ctrl, opt, shift or cmd."
            case .unknownKey(let k): return "Unknown key: \(k). Use a letter, a digit, space, or F1 to F20."
            case .needsModifier: return "Add ctrl, opt or cmd. Shift alone is not enough, except with an F key."
            case .reserved(let c): return "\(c) belongs to macOS. Choose another chord."
            }
        }
    }

    public var modifiers: Modifiers
    /// The key, lowercase: `a`, `7`, `space`, `f5`, `-`.
    public var key: String

    public static let `default` = HotkeyChord(modifiers: [.control, .option], key: "a")

    public init(modifiers: Modifiers, key: String) {
        self.modifiers = modifiers
        self.key = key.lowercased()
    }

    /// Parses and validates a chord.
    public init(parsing text: String) throws {
        let tokens = text.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .split(separator: "+", omittingEmptySubsequences: false)
            .map(String.init)
        guard let last = tokens.last, !last.isEmpty else { throw ParseError.empty }
        var modifiers: Modifiers = []
        for token in tokens.dropLast() {
            switch token {
            case "ctrl", "control", "⌃": modifiers.insert(.control)
            case "opt", "option", "alt", "⌥": modifiers.insert(.option)
            case "shift", "⇧": modifiers.insert(.shift)
            case "cmd", "command", "⌘": modifiers.insert(.command)
            default: throw ParseError.unknownModifier(token)
            }
        }
        let key = Self.keyAliases[last] ?? last
        guard Self.macKeyCodes[key] != nil else { throw ParseError.unknownKey(last) }
        let chord = HotkeyChord(modifiers: modifiers, key: key)
        try chord.validate()
        self = chord
    }

    /// Builds a chord from a key code and modifiers, as a key recorder sees them.
    public init?(macKeyCode: UInt16, modifiers: Modifiers) {
        guard let key = Self.macKeyCodes.first(where: { $0.value == macKeyCode })?.key else { return nil }
        self.init(modifiers: modifiers, key: key)
    }

    public func validate() throws {
        let isFunctionKey = key.hasPrefix("f") && key.count > 1
        if !isFunctionKey && modifiers.isDisjoint(with: [.control, .option, .command]) {
            throw ParseError.needsModifier
        }
        if Self.reserved.contains(description) { throw ParseError.reserved(displayString) }
    }

    /// Canonical text: modifiers in the order ctrl, opt, shift, cmd, then the key.
    public var description: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.option) { parts.append("opt") }
        if modifiers.contains(.shift) { parts.append("shift") }
        if modifiers.contains(.command) { parts.append("cmd") }
        return (parts + [key]).joined(separator: "+")
    }

    /// One symbol for each key cap, in macOS order: `["⌃", "⌥", "A"]`.
    public var symbols: [String] {
        var caps: [String] = []
        if modifiers.contains(.control) { caps.append("⌃") }
        if modifiers.contains(.option) { caps.append("⌥") }
        if modifiers.contains(.shift) { caps.append("⇧") }
        if modifiers.contains(.command) { caps.append("⌘") }
        return caps + [keySymbol]
    }

    /// The chord as macOS menus show it: `⌃⌥A`.
    public var displayString: String { symbols.joined() }

    public var keySymbol: String {
        switch key {
        case "space": return "Space"
        case let k where k.hasPrefix("f") && k.count > 1: return k.uppercased()
        default: return key.uppercased()
        }
    }

    /// The virtual key code on a Mac ANSI keyboard (`kVK_*`), for `RegisterEventHotKey`.
    public var macKeyCode: UInt16 { Self.macKeyCodes[key]! }

    // MARK: Tables

    static let keyAliases: [String: String] = ["spacebar": "space", "minus": "-", "equal": "=", "comma": ",",
                                               "period": ".", "slash": "/", "backslash": "\\", "semicolon": ";",
                                               "quote": "'", "grave": "`", "⎵": "space"]

    /// Chords that macOS or every app already uses.
    static let reserved: Set<String> = [
        "cmd+q", "cmd+w", "cmd+h", "cmd+m", "cmd+tab", "cmd+space", "ctrl+space", "cmd+c", "cmd+v", "cmd+x",
        "cmd+z", "cmd+a", "cmd+s", "cmd+`", "opt+cmd+space", "ctrl+cmd+q", "ctrl+cmd+space",
        "shift+cmd+3", "shift+cmd+4", "shift+cmd+5",
    ]

    static let macKeyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
        ".": 47, "`": 50, "space": 49,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
        "f10": 109, "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113, "f16": 106, "f17": 64,
        "f18": 79, "f19": 80, "f20": 90,
    ]
}
