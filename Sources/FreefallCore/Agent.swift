import Foundation

/// A capture of one display.
public struct Screenshot: Sendable {
    public var jpegData: Data
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// The display's frame in global screen points (top-left origin).
    public var displayFrame: Rect
    public var frontmostApp: String?
    /// Pointer location in global screen points.
    public var cursor: Point?

    public init(jpegData: Data, pixelWidth: Int, pixelHeight: Int, displayFrame: Rect,
                frontmostApp: String? = nil, cursor: Point? = nil)
    {
        self.jpegData = jpegData
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.displayFrame = displayFrame
        self.frontmostApp = frontmostApp
        self.cursor = cursor
    }
}

public protocol ScreenSource: Sendable {
    func capture() async throws -> Screenshot
}

/// Carries out actions whose points are already in global screen points.
public protocol ActionPerformer: Sendable {
    func perform(_ action: Action) async throws
}

public enum ConfirmDecision: Sendable, Equatable {
    case allow, skip, stop
}

public struct UsageTally: Sendable, Equatable {
    public var promptTokens = 0
    public var completionTokens = 0
    public var cost: Double = 0
    public var steps = 0
    public init() {}
}

public enum AgentEvent: Sendable, Equatable {
    case status(String)
    case narration(String)
    case action(String)
    case actionFailed(String)
    case question(String)
    case usage(UsageTally)
}

public struct AgentOutcome: Sendable, Equatable {
    public enum Reason: Sendable, Equatable { case done, maxSteps, noAction }
    public var summary: String
    public var success: Bool
    public var steps: Int
    public var reason: Reason
    public var usage: UsageTally
}

public struct AgentConfig: Sendable {
    public static let defaultModel = "anthropic/claude-sonnet-4.5"

    public var model: String
    public var coordinateMode: CoordinateMode
    public var maxSteps: Int
    /// How many of the most recent screenshots stay in the conversation; older ones become a placeholder.
    public var keepScreenshots: Int
    /// Pause after a turn's actions so the UI can settle before the next screenshot.
    public var settleDelay: Double
    public var maxTokens: Int
    public var temperature: Double?
    public var confirmActions: Bool

    public init(model: String = AgentConfig.defaultModel, coordinateMode: CoordinateMode = .pixels,
                maxSteps: Int = 40, keepScreenshots: Int = 3, settleDelay: Double = 0.6,
                maxTokens: Int = 4096, temperature: Double? = nil, confirmActions: Bool = false)
    {
        self.model = model
        self.coordinateMode = coordinateMode
        self.maxSteps = maxSteps
        self.keepScreenshots = keepScreenshots
        self.settleDelay = settleDelay
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.confirmActions = confirmActions
    }
}

public struct AgentCallbacks: Sendable {
    public var onEvent: @Sendable (AgentEvent) -> Void
    /// Returns the user's answer, or nil if they stopped the task.
    public var askUser: @Sendable (String) async -> String?
    /// Only called when `AgentConfig.confirmActions` is on. The action's points are screen points.
    public var confirm: @Sendable (Action) async -> ConfirmDecision

    public init(onEvent: @escaping @Sendable (AgentEvent) -> Void = { _ in },
                askUser: @escaping @Sendable (String) async -> String? = { _ in nil },
                confirm: @escaping @Sendable (Action) async -> ConfirmDecision = { _ in .allow })
    {
        self.onEvent = onEvent
        self.askUser = askUser
        self.confirm = confirm
    }
}

/// The see → think → act loop. Cancel the surrounding Task to stop it.
public final class Agent: Sendable {
    public let client: any ChatClient
    public let screen: any ScreenSource
    public let performer: any ActionPerformer
    public let config: AgentConfig
    public let callbacks: AgentCallbacks

    static let nudge = "You did not call a tool. Keep working on the task with the tools, or call done if it is finished."
    static let removedScreenshot = "[Earlier screenshot removed to save space.]"

    public init(client: any ChatClient, screen: any ScreenSource, performer: any ActionPerformer,
                config: AgentConfig, callbacks: AgentCallbacks = AgentCallbacks())
    {
        self.client = client
        self.screen = screen
        self.performer = performer
        self.config = config
        self.callbacks = callbacks
    }

    public func run(task: String) async throws -> AgentOutcome {
        var messages: [ChatMessage] = [
            .system(SystemPrompt.make(mode: config.coordinateMode)),
            .user("The user's task: \(task)"),
        ]
        let tools = ToolKit.definitions(mode: config.coordinateMode)
        let maxSteps = max(config.maxSteps, 1)
        var usage = UsageTally()
        var nudged = false

        for step in 1...maxSteps {
            try Task.checkCancellation()
            callbacks.onEvent(.status("Looking at the screen (step \(step))"))
            let shot = try await screen.capture()
            let mapper = CoordinateMapper(mode: config.coordinateMode, imageWidth: shot.pixelWidth,
                                          imageHeight: shot.pixelHeight, displayFrame: shot.displayFrame)
            messages.append(Self.screenshotMessage(shot, step: step, mapper: mapper))
            messages = Self.pruneImages(messages, keep: config.keepScreenshots)

            try Task.checkCancellation()
            callbacks.onEvent(.status("Thinking…"))
            let response = try await client.complete(ChatRequest(
                model: config.model, messages: messages, tools: tools,
                maxTokens: config.maxTokens, temperature: config.temperature))
            try Task.checkCancellation()

            usage.steps = step
            if let reported = response.usage {
                usage.promptTokens += reported.promptTokens ?? 0
                usage.completionTokens += reported.completionTokens ?? 0
                usage.cost += reported.cost ?? 0
            }
            callbacks.onEvent(.usage(usage))

            guard var reply = response.choices.first?.message else { throw OpenRouterError.emptyResponse }
            reply.role = .assistant
            messages.append(reply)

            let narration = reply.content?.plainText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !narration.isEmpty { callbacks.onEvent(.narration(narration)) }

            let calls = reply.toolCalls ?? []
            if calls.isEmpty {
                if !nudged {
                    nudged = true
                    messages.append(.user(Self.nudge))
                    continue
                }
                return AgentOutcome(
                    summary: narration.isEmpty ? "The model stopped without finishing the task." : narration,
                    success: false, steps: step, reason: .noAction, usage: usage)
            }
            nudged = false

            var finished: (summary: String, success: Bool)?
            for call in calls {
                if finished != nil {
                    messages.append(.tool(callID: call.id, "Skipped: the task was already marked done."))
                    continue
                }
                let (result, done) = try await handle(call, mapper: mapper)
                messages.append(.tool(callID: call.id, result))
                if let done { finished = done }
            }
            if let finished {
                return AgentOutcome(summary: finished.summary, success: finished.success,
                                    steps: step, reason: .done, usage: usage)
            }
            if config.settleDelay > 0 {
                try await Task.sleep(nanoseconds: UInt64(config.settleDelay * 1_000_000_000))
            }
        }
        return AgentOutcome(summary: "Stopped after \(maxSteps) steps without finishing.",
                            success: false, steps: maxSteps, reason: .maxSteps, usage: usage)
    }

    /// Runs one tool call. Returns the text for the tool result, and the summary if it was `done`.
    private func handle(_ call: ToolCall, mapper: CoordinateMapper) async throws
        -> (String, (summary: String, success: Bool)?)
    {
        let action: Action
        do {
            action = try Action.parse(name: call.function.name, arguments: call.function.arguments)
        } catch {
            let message = error.localizedDescription
            callbacks.onEvent(.actionFailed("Invalid \(call.function.name): \(message)"))
            return ("Error: \(message)", nil)
        }

        switch action {
        case let .done(summary, success):
            return ("OK", (summary, success))

        case let .askUser(question):
            callbacks.onEvent(.question(question))
            guard let answer = await callbacks.askUser(question) else { throw CancellationError() }
            try Task.checkCancellation()
            return ("The user answered: \(answer)", nil)

        default:
            let mapped = action.mappingPoints(mapper.toScreen)
            if config.confirmActions {
                switch await callbacks.confirm(mapped) {
                case .allow:
                    break
                case .skip:
                    callbacks.onEvent(.actionFailed("Declined: \(mapped.summary)"))
                    return ("The user declined this action. Try another approach or ask the user.", nil)
                case .stop:
                    throw CancellationError()
                }
            }
            try Task.checkCancellation()
            callbacks.onEvent(.action(mapped.summary))
            do {
                try await performer.perform(mapped)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let message = error.localizedDescription
                callbacks.onEvent(.actionFailed("\(mapped.summary) failed: \(message)"))
                return ("Error: \(message)", nil)
            }
            return ("OK", nil)
        }
    }

    static func screenshotMessage(_ shot: Screenshot, step: Int, mapper: CoordinateMapper) -> ChatMessage {
        var lines = ["Screenshot \(step): \(shot.pixelWidth)×\(shot.pixelHeight) px."]
        if mapper.mode == .normalized1000 {
            lines.append("Use 0–1000 coordinates.")
        }
        if let app = shot.frontmostApp, !app.isEmpty {
            lines.append("Frontmost app: \(app).")
        }
        if let cursor = shot.cursor, mapper.contains(screenPoint: cursor) {
            let p = mapper.toModel(cursor)
            lines.append("Pointer at (\(Int(p.x.rounded())), \(Int(p.y.rounded()))).")
        }
        let dataURL = "data:image/jpeg;base64," + shot.jpegData.base64EncodedString()
        return .user(parts: [.text(lines.joined(separator: " ")), .image(dataURL: dataURL)])
    }

    /// Replaces images in all but the newest `keep` image-bearing messages with a short placeholder.
    static func pruneImages(_ messages: [ChatMessage], keep: Int) -> [ChatMessage] {
        var result = messages
        var seen = 0
        for index in result.indices.reversed() {
            guard case .parts(let parts)? = result[index].content, parts.contains(where: \.isImage) else { continue }
            seen += 1
            if seen > max(keep, 1) {
                let kept = parts.filter { !$0.isImage } + [.text(removedScreenshot)]
                result[index].content = .parts(kept)
            }
        }
        return result
    }
}
