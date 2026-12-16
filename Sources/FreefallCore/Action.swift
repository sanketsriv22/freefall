import Foundation

public struct Point: Equatable, Sendable, Codable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

public struct Rect: Equatable, Sendable, Codable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

public enum MouseButton: String, Sendable, CaseIterable {
    case left, right, middle
}

public enum ScrollDirection: String, Sendable, CaseIterable {
    case up, down, left, right
}

/// One thing the model asked to do. Points are in whatever space the caller is
/// working in: model space when parsed, global screen points after `mappingPoints`.
public enum Action: Equatable, Sendable {
    case click(Point, button: MouseButton, count: Int)
    case move(Point)
    case drag(from: Point, to: Point)
    case scroll(Point, direction: ScrollDirection, amount: Int)
    case typeText(String)
    case key(KeyCombo)
    case openApp(String)
    case openURL(URL)
    case wait(Double)
    case askUser(String)
    case done(summary: String, success: Bool)

    public func mappingPoints(_ transform: (Point) -> Point) -> Action {
        switch self {
        case let .click(point, button, count): return .click(transform(point), button: button, count: count)
        case let .move(point): return .move(transform(point))
        case let .drag(from, to): return .drag(from: transform(from), to: transform(to))
        case let .scroll(point, direction, amount): return .scroll(transform(point), direction: direction, amount: amount)
        default: return self
        }
    }

    /// A short line for the activity log.
    public var summary: String {
        func fmt(_ p: Point) -> String { "(\(Int(p.x.rounded())), \(Int(p.y.rounded())))" }
        switch self {
        case let .click(point, button, count):
            let kind: String
            switch (button, count) {
            case (.left, 1): kind = "Click"
            case (.left, 2): kind = "Double-click"
            case (.left, _): kind = "Triple-click"
            case (.right, _): kind = "Right-click"
            case (.middle, _): kind = "Middle-click"
            }
            return "\(kind) at \(fmt(point))"
        case let .move(point): return "Move pointer to \(fmt(point))"
        case let .drag(from, to): return "Drag \(fmt(from)) → \(fmt(to))"
        case let .scroll(point, direction, amount): return "Scroll \(direction.rawValue) ×\(amount) at \(fmt(point))"
        case let .typeText(text):
            let shown = text.count > 60 ? String(text.prefix(57)) + "…" : text
            return "Type “\(shown.replacingOccurrences(of: "\n", with: "⏎"))”"
        case let .key(combo): return "Press \(combo)"
        case let .openApp(name): return "Open \(name)"
        case let .openURL(url): return "Open \(url.absoluteString)"
        case let .wait(seconds): return "Wait \(String(format: "%.1f", seconds))s"
        case let .askUser(question): return "Ask: \(question)"
        case let .done(summary, _): return "Done: \(summary)"
        }
    }
}

public struct ActionParseError: Error, LocalizedError, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension Action {
    static let nameAliases: [String: String] = [
        "left_click": "click", "mouse_click": "click",
        "double_click": "click", "right_click": "click",
        "mouse_move": "move_mouse", "move": "move_mouse", "hover": "move_mouse",
        "left_click_drag": "drag",
        "type": "type_text", "input_text": "type_text", "write": "type_text",
        "key": "press_keys", "keys": "press_keys", "hotkey": "press_keys", "press_key": "press_keys", "keypress": "press_keys",
        "launch_app": "open_app", "open_application": "open_app",
        "open_link": "open_url", "navigate": "open_url",
        "sleep": "wait", "finish": "done", "task_complete": "done", "complete": "done",
        "ask": "ask_user",
    ]

    /// Parse a tool call into an action. Coordinates stay in model space.
    public static func parse(name rawName: String, arguments: String) throws -> Action {
        let args: JSONValue
        let trimmedArgs = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedArgs.isEmpty {
            args = .object([:])
        } else {
            do {
                args = try JSONDecoder().decode(JSONValue.self, from: Data(trimmedArgs.utf8))
            } catch {
                throw ActionParseError("Arguments for \(rawName) are not valid JSON.")
            }
        }
        let lowered = rawName.lowercased()
        let name = nameAliases[lowered] ?? lowered

        switch name {
        case "click":
            let point = try requirePoint(args, tool: name)
            var button = MouseButton.left
            if let raw = args["button"]?.stringValue?.lowercased() {
                guard let parsed = MouseButton(rawValue: raw) else {
                    throw ActionParseError("button must be left, right or middle.")
                }
                button = parsed
            }
            if lowered == "right_click" { button = .right }
            var count = Int(args["clicks"]?.doubleValue ?? args["count"]?.doubleValue ?? 1)
            if lowered == "double_click" { count = 2 }
            guard (1...3).contains(count) else { throw ActionParseError("clicks must be 1, 2 or 3.") }
            return .click(point, button: button, count: count)

        case "move_mouse":
            return .move(try requirePoint(args, tool: name))

        case "drag":
            guard let sx = args["start_x"]?.doubleValue, let sy = args["start_y"]?.doubleValue,
                  let ex = args["end_x"]?.doubleValue, let ey = args["end_y"]?.doubleValue
            else {
                throw ActionParseError("drag needs start_x, start_y, end_x and end_y.")
            }
            try checkFinite([sx, sy, ex, ey])
            return .drag(from: Point(x: sx, y: sy), to: Point(x: ex, y: ey))

        case "scroll":
            let point = try requirePoint(args, tool: name)
            guard let raw = args["direction"]?.stringValue?.lowercased(),
                  let direction = ScrollDirection(rawValue: raw)
            else {
                throw ActionParseError("scroll needs direction: up, down, left or right.")
            }
            let amount = Int(args["amount"]?.doubleValue ?? 5)
            return .scroll(point, direction: direction, amount: min(max(amount, 1), 30))

        case "type_text":
            guard let text = args["text"]?.stringValue, !text.isEmpty else {
                throw ActionParseError("type_text needs non-empty text.")
            }
            return .typeText(text)

        case "press_keys":
            guard let keys = args["keys"]?.stringValue ?? args["key"]?.stringValue ?? args["combo"]?.stringValue else {
                throw ActionParseError("press_keys needs keys, for example \"cmd+c\" or \"return\".")
            }
            do {
                return .key(try KeyCombo.parse(keys))
            } catch let error as KeyCombo.ParseError {
                throw ActionParseError(error.message)
            }

        case "open_app":
            guard let app = (args["name"] ?? args["app"])?.stringValue?.trimmingCharacters(in: .whitespaces),
                  !app.isEmpty
            else {
                throw ActionParseError("open_app needs the app's name.")
            }
            return .openApp(app)

        case "open_url":
            guard var text = args["url"]?.stringValue?.trimmingCharacters(in: .whitespaces), !text.isEmpty else {
                throw ActionParseError("open_url needs a url.")
            }
            if !text.contains("://") { text = "https://" + text }
            guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", url.host != nil
            else {
                throw ActionParseError("open_url only opens http and https web addresses.")
            }
            return .openURL(url)

        case "wait":
            let seconds = args["seconds"]?.doubleValue ?? args["duration"]?.doubleValue ?? 1
            guard seconds.isFinite else { throw ActionParseError("seconds must be a number.") }
            return .wait(min(max(seconds, 0), 10))

        case "ask_user":
            guard let question = (args["question"] ?? args["text"])?.stringValue, !question.isEmpty else {
                throw ActionParseError("ask_user needs a question.")
            }
            return .askUser(question)

        case "done":
            let summary = (args["summary"] ?? args["result"] ?? args["text"])?.stringValue ?? ""
            let success = args["success"]?.boolValue ?? true
            return .done(summary: summary.isEmpty ? "Done." : summary, success: success)

        default:
            throw ActionParseError("Unknown tool \"\(rawName)\".")
        }
    }

    static func requirePoint(_ args: JSONValue, tool: String) throws -> Point {
        if let x = args["x"]?.doubleValue, let y = args["y"]?.doubleValue {
            try checkFinite([x, y])
            return Point(x: x, y: y)
        }
        // Accept the [x, y] array form some computer-use models are trained on.
        if let pair = args["coordinate"]?.arrayValue ?? args["coordinates"]?.arrayValue, pair.count == 2,
           let x = pair[0].doubleValue, let y = pair[1].doubleValue
        {
            try checkFinite([x, y])
            return Point(x: x, y: y)
        }
        throw ActionParseError("\(tool) needs numeric x and y.")
    }

    static func checkFinite(_ values: [Double]) throws {
        guard values.allSatisfy(\.isFinite) else { throw ActionParseError("Coordinates must be finite numbers.") }
    }
}
