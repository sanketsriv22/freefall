import Foundation

/// A keyboard shortcut such as "cmd+shift+t" or "return", parsed into a canonical form.
public struct KeyCombo: Equatable, Sendable, CustomStringConvertible {
    public enum Modifier: String, CaseIterable, Sendable {
        case control, option, shift, command, function
    }

    /// Modifiers in a stable order (control, option, shift, command, function).
    public var modifiers: [Modifier]
    /// Canonical key name: a single character ("t", "1", "/", "+") or a named key ("return", "f5", "left").
    public var key: String

    public init(modifiers: [Modifier], key: String) {
        self.modifiers = Modifier.allCases.filter(modifiers.contains)
        self.key = key
    }

    public var description: String {
        (modifiers.map(\.rawValue) + [key]).joined(separator: "+")
    }

    public static let namedKeys: Set<String> = {
        var keys: Set<String> = [
            "return", "tab", "space", "delete", "forwarddelete", "escape",
            "up", "down", "left", "right", "home", "end", "pageup", "pagedown",
        ]
        for n in 1...20 { keys.insert("f\(n)") }
        return keys
    }()

    static let modifierAliases: [String: Modifier] = [
        "cmd": .command, "command": .command, "⌘": .command, "meta": .command, "super": .command, "win": .command,
        "ctrl": .control, "control": .control, "⌃": .control, "ctl": .control,
        "alt": .option, "opt": .option, "option": .option, "⌥": .option,
        "shift": .shift, "⇧": .shift,
        "fn": .function, "function": .function,
    ]

    static let keyAliases: [String: String] = [
        "enter": "return", "ret": "return", "⏎": "return", "↩": "return",
        "esc": "escape",
        "backspace": "delete", "bksp": "delete", "⌫": "delete",
        "del": "forwarddelete", "fwddelete": "forwarddelete", "forwarddel": "forwarddelete", "⌦": "forwarddelete",
        "spacebar": "space", " ": "space",
        "arrowup": "up", "uparrow": "up", "↑": "up",
        "arrowdown": "down", "downarrow": "down", "↓": "down",
        "arrowleft": "left", "leftarrow": "left", "←": "left",
        "arrowright": "right", "rightarrow": "right", "→": "right",
        "pgup": "pageup", "pgdn": "pagedown", "pgdown": "pagedown",
        "plus": "+", "minus": "-", "comma": ",", "period": ".", "slash": "/",
    ]

    public struct ParseError: Error, LocalizedError, Equatable {
        public var message: String
        public var errorDescription: String? { message }
    }

    public static func parse(_ raw: String) throws -> KeyCombo {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ParseError(message: "No keys given.") }

        var tokens: [String]
        if trimmed == "+" {
            tokens = ["+"]
        } else if trimmed.hasSuffix("++") {
            // "cmd++" means command and the plus key.
            tokens = String(trimmed.dropLast(2)).split(separator: "+").map(String.init) + ["+"]
        } else {
            tokens = trimmed.split(separator: "+", omittingEmptySubsequences: true).map(String.init)
        }
        // Accept "ctrl-c" style when the part before the dash is a modifier.
        if tokens.count == 1, trimmed.count > 2, trimmed.contains("-") {
            let parts = trimmed.split(separator: "-").map(String.init)
            if parts.count > 1, parts.dropLast().allSatisfy({ modifierAliases[$0.lowercased()] != nil }) {
                tokens = parts
            }
        }

        var modifiers: [Modifier] = []
        var key: String?
        for token in tokens {
            let lowered = token.trimmingCharacters(in: .whitespaces).lowercased()
            if let modifier = modifierAliases[lowered] {
                modifiers.append(modifier)
                continue
            }
            guard key == nil else {
                throw ParseError(message: "\"\(raw)\" names more than one non-modifier key; press them separately.")
            }
            key = try canonicalKey(token)
        }
        guard let key else {
            throw ParseError(message: "\"\(raw)\" has only modifiers; add the key to press with them.")
        }
        return KeyCombo(modifiers: modifiers, key: key)
    }

    static func canonicalKey(_ token: String) throws -> String {
        if token == " " { return "space" }
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        if trimmed.count == 1 {
            let lowered = trimmed.lowercased()
            if let alias = keyAliases[lowered] { return alias }
            return lowered
        }
        let squashed = trimmed.lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
        let name = keyAliases[squashed] ?? squashed
        guard name.count == 1 || namedKeys.contains(name) else {
            throw ParseError(message: "Unknown key \"\(token)\". Use names like return, tab, escape, space, delete, up, f5, or a single character.")
        }
        return name
    }
}
