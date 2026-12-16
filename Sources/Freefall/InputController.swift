#if os(macOS)
import AppKit
import FreefallCore

enum InputError: LocalizedError {
    case eventCreation
    case unknownKey(String)
    case appNotFound(String)
    case couldNotOpen(String)

    var errorDescription: String? {
        switch self {
        case .eventCreation: return "Could not create the input event. Is Accessibility permission granted?"
        case .unknownKey(let key): return "There is no key code for \"\(key)\"."
        case .appNotFound(let name): return "Could not find an app named \"\(name)\"."
        case .couldNotOpen(let url): return "Could not open \(url)."
        }
    }
}

/// Turns actions (in global screen points) into synthetic mouse and keyboard events.
final class InputController: ActionPerformer, @unchecked Sendable {
    /// Stamped on every event we post, so the Esc-Esc watcher can tell them from the user's.
    static let eventTag: Int64 = 0x4652_4545

    private let source = CGEventSource(stateID: .hidSystemState)

    func perform(_ action: Action) async throws {
        switch action {
        case let .click(point, button, count):
            let p = cg(point)
            await flash(p)
            try post(mouse(.mouseMoved, at: p, button: .left))
            try await pause(0.05)
            try await click(at: p, button: button, count: count)

        case let .move(point):
            try post(mouse(.mouseMoved, at: cg(point), button: .left))

        case let .drag(from, to):
            try await drag(from: cg(from), to: cg(to))

        case let .scroll(point, direction, amount):
            let p = cg(point)
            try post(mouse(.mouseMoved, at: p, button: .left))
            try await pause(0.03)
            try await scroll(direction: direction, notches: amount)

        case let .typeText(text):
            try await type(text)

        case let .key(combo):
            guard let mapping = KeyCodes.code(for: combo.key) else {
                throw InputError.unknownKey(combo.key)
            }
            var modifiers = combo.modifiers
            if mapping.needsShift && !modifiers.contains(.shift) { modifiers.append(.shift) }
            try await press(code: mapping.code, modifiers: modifiers)

        case let .openApp(name):
            try await openApp(named: name)

        case let .openURL(url):
            let opened = await MainActor.run { NSWorkspace.shared.open(url) }
            guard opened else { throw InputError.couldNotOpen(url.absoluteString) }
            try await pause(1.0)

        case let .wait(seconds):
            try await pause(seconds)

        case .askUser, .done:
            break
        }
    }

    // MARK: Mouse

    private func click(at point: CGPoint, button: MouseButton, count: Int) async throws {
        let (downType, upType, cgButton) = Self.eventTypes(for: button)
        for n in 1...max(count, 1) {
            let down = try mouse(downType, at: point, button: cgButton)
            let up = try mouse(upType, at: point, button: cgButton)
            down.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            post(down)
            try await pause(0.03)
            post(up)
            if n < count { try await pause(0.05) }
        }
    }

    private func drag(from start: CGPoint, to end: CGPoint) async throws {
        await flash(start)
        try post(mouse(.mouseMoved, at: start, button: .left))
        try await pause(0.05)
        let down = try mouse(.leftMouseDown, at: start, button: .left)
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        post(down)
        try await pause(0.1)
        let steps = 24
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            try post(mouse(.leftMouseDragged, at: p, button: .left))
            try await pause(0.012)
        }
        try await pause(0.05)
        let up = try mouse(.leftMouseUp, at: end, button: .left)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        post(up)
        await flash(end)
    }

    private func scroll(direction: ScrollDirection, notches: Int) async throws {
        let linesPerNotch: Int32 = 3
        var vertical: Int32 = 0
        var horizontal: Int32 = 0
        switch direction {
        case .up: vertical = linesPerNotch
        case .down: vertical = -linesPerNotch
        case .left: horizontal = linesPerNotch
        case .right: horizontal = -linesPerNotch
        }
        for _ in 0..<max(notches, 1) {
            guard let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2,
                                      wheel1: vertical, wheel2: horizontal, wheel3: 0)
            else { throw InputError.eventCreation }
            post(event)
            try await pause(0.015)
        }
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton) throws -> CGEvent {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: button)
        else { throw InputError.eventCreation }
        return event
    }

    private static func eventTypes(for button: MouseButton) -> (CGEventType, CGEventType, CGMouseButton) {
        switch button {
        case .left: return (.leftMouseDown, .leftMouseUp, .left)
        case .right: return (.rightMouseDown, .rightMouseUp, .right)
        case .middle: return (.otherMouseDown, .otherMouseUp, .center)
        }
    }

    // MARK: Keyboard

    private func type(_ text: String) async throws {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for character in normalized {
            try Task.checkCancellation()
            if character == "\n" || character == "\r" {
                try await press(code: KeyCodes.returnKey, modifiers: [])
                continue
            }
            if character == "\t" {
                try await press(code: KeyCodes.tab, modifiers: [])
                continue
            }
            var units = Array(String(character).utf16)
            let down = try key(0, down: true, flags: [])
            let up = try key(0, down: false, flags: [])
            down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            post(down)
            post(up)
            try await pause(0.006)
        }
    }

    private func press(code: CGKeyCode, modifiers: [KeyCombo.Modifier]) async throws {
        var flags: CGEventFlags = []
        for modifier in modifiers {
            flags.insert(modifier.flag)
            try post(key(modifier.keyCode, down: true, flags: flags))
        }
        var keyFlags = flags
        if KeyCodes.arrowKeys.contains(code) { keyFlags.insert([.maskNumericPad, .maskSecondaryFn]) }
        if KeyCodes.functionRowKeys.contains(code) { keyFlags.insert(.maskSecondaryFn) }
        try post(key(code, down: true, flags: keyFlags))
        try await pause(0.02)
        try post(key(code, down: false, flags: keyFlags))
        for modifier in modifiers.reversed() {
            flags.remove(modifier.flag)
            try post(key(modifier.keyCode, down: false, flags: flags))
        }
    }

    private func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) throws -> CGEvent {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else {
            throw InputError.eventCreation
        }
        event.flags = flags
        return event
    }

    // MARK: Apps

    private func openApp(named name: String) async throws {
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-a", name]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
        guard status == 0 else { throw InputError.appNotFound(name) }
        try await pause(1.0)
    }

    // MARK: Helpers

    private func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
        event.post(tap: .cghidEventTap)
    }

    private func cg(_ point: Point) -> CGPoint { CGPoint(x: point.x, y: point.y) }

    private func pause(_ seconds: Double) async throws {
        guard seconds > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func flash(_ point: CGPoint) async {
        await MainActor.run { ClickOverlay.flash(at: point) }
    }
}

extension KeyCombo.Modifier {
    var flag: CGEventFlags {
        switch self {
        case .command: return .maskCommand
        case .shift: return .maskShift
        case .option: return .maskAlternate
        case .control: return .maskControl
        case .function: return .maskSecondaryFn
        }
    }

    var keyCode: CGKeyCode {
        switch self {
        case .command: return 55
        case .shift: return 56
        case .option: return 58
        case .control: return 59
        case .function: return 63
        }
    }
}

/// Virtual key codes for an ANSI (US) layout, from HIToolbox's Events.h.
enum KeyCodes {
    static let returnKey: CGKeyCode = 36
    static let tab: CGKeyCode = 48
    static let arrowKeys: Set<CGKeyCode> = [123, 124, 125, 126]
    static let functionRowKeys: Set<CGKeyCode> = [115, 116, 117, 119, 121] // home, pgup, fwd-delete, end, pgdn

    static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
        "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
        "return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113,
        "f16": 106, "f17": 64, "f18": 79, "f19": 80, "f20": 90,
        "home": 115, "pageup": 116, "forwarddelete": 117, "end": 119, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    /// Shifted symbols, typed as shift plus their base key.
    static let shifted: [String: String] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]

    static func code(for key: String) -> (code: CGKeyCode, needsShift: Bool)? {
        if let code = codes[key] { return (code, false) }
        if let base = shifted[key], let code = codes[base] { return (code, true) }
        return nil
    }
}
#endif
