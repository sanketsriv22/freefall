#if os(macOS)
import AppKit
import FreefallCore

/// User preferences (UserDefaults), shared by the settings window and the agent.
enum Prefs {
    enum Key {
        static let model = "model"
        static let coordinateMode = "coordinateMode"
        static let maxSteps = "maxSteps"
        static let maxDimension = "maxDimension"
        static let keepScreenshots = "keepScreenshots"
        static let confirmActions = "confirmActions"
    }

    private static var defaults: UserDefaults { .standard }

    static var model: String {
        let value = defaults.string(forKey: Key.model)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? AgentConfig.defaultModel : value
    }

    static var coordinateMode: CoordinateMode {
        CoordinateMode(rawValue: defaults.string(forKey: Key.coordinateMode) ?? "") ?? .pixels
    }

    static var maxSteps: Int { positive(Key.maxSteps, or: 40) }
    static var maxDimension: Int { positive(Key.maxDimension, or: 1280) }
    static var keepScreenshots: Int { positive(Key.keepScreenshots, or: 3) }
    static var confirmActions: Bool { defaults.bool(forKey: Key.confirmActions) }

    private static func positive(_ key: String, or fallback: Int) -> Int {
        let value = defaults.integer(forKey: key)
        return value > 0 ? value : fallback
    }
}

@MainActor
final class AppState: ObservableObject {
    struct Entry: Identifiable, Equatable {
        enum Kind { case user, narration, action, failure, question, result, error }
        let id = UUID()
        let kind: Kind
        let text: String
    }

    @Published var input = ""
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var status = "Ready"
    @Published private(set) var isRunning = false
    @Published private(set) var pendingQuestion: String?
    @Published var answer = ""
    @Published private(set) var pendingConfirmation: String?
    @Published private(set) var usage = UsageTally()
    /// Bumped to ask the panel to focus its text field.
    @Published var focusRequest = 0

    /// The app the user was in when they summoned Freefall; it gets focus back when a task starts.
    var previousApp: NSRunningApplication?
    var onRunningChanged: ((Bool) -> Void)?
    var onNeedsAttention: ((Bool) -> Void)?
    var openSettings: (() -> Void)?

    private let capturer = ScreenCapturer()
    private let performer = InputController()
    private var runTask: Task<Void, Never>?
    private var questionContinuation: CheckedContinuation<String?, Never>?
    private var confirmContinuation: CheckedContinuation<ConfirmDecision, Never>?

    var modelName: String { Prefs.model }

    func submit() {
        let task = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty, !isRunning else { return }

        guard let apiKey = Keychain.apiKey else {
            entries = [Entry(kind: .error, text: "Add your OpenRouter API key in Settings first.")]
            openSettings?()
            return
        }
        guard Permissions.screenRecording else {
            entries = [Entry(kind: .error, text: "Freefall needs Screen Recording permission to see the screen. Grant it, then quit and reopen Freefall.")]
            Permissions.requestScreenRecording()
            return
        }
        guard Permissions.accessibility else {
            entries = [Entry(kind: .error, text: "Freefall needs Accessibility permission to click and type. Grant it, then try again.")]
            Permissions.requestAccessibility()
            return
        }

        input = ""
        entries = [Entry(kind: .user, text: task)]
        usage = UsageTally()
        status = "Starting…"
        isRunning = true

        capturer.targetDisplayUnderPointer()
        capturer.maxDimension = Prefs.maxDimension
        let config = AgentConfig(
            model: Prefs.model,
            coordinateMode: Prefs.coordinateMode,
            maxSteps: Prefs.maxSteps,
            keepScreenshots: Prefs.keepScreenshots,
            confirmActions: Prefs.confirmActions)
        let callbacks = AgentCallbacks(
            onEvent: { [weak self] event in
                // DispatchQueue.main keeps events in order.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event) } }
            },
            askUser: { [weak self] question in await self?.ask(question) ?? nil },
            confirm: { [weak self] action in await self?.confirm(action) ?? .stop })
        let agent = Agent(client: OpenRouterClient(apiKey: apiKey), screen: capturer, performer: performer,
                          config: config, callbacks: callbacks)

        onRunningChanged?(true)
        runTask = Task { [weak self] in
            let result: Result<AgentOutcome, Error>
            do {
                result = .success(try await agent.run(task: task))
            } catch {
                result = .failure(error)
            }
            let cancelled = Task.isCancelled
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.finish(result, cancelled: cancelled) } }
        }
    }

    func stop() {
        guard isRunning else { return }
        status = "Stopping…"
        runTask?.cancel()
        resolvePrompts()
    }

    func answerQuestion() {
        guard let continuation = questionContinuation else { return }
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        questionContinuation = nil
        pendingQuestion = nil
        answer = ""
        append(.user, text.isEmpty ? "(no answer)" : text)
        onNeedsAttention?(false)
        continuation.resume(returning: text.isEmpty ? "(no answer)" : text)
    }

    func decide(_ decision: ConfirmDecision) {
        guard let continuation = confirmContinuation else { return }
        confirmContinuation = nil
        pendingConfirmation = nil
        onNeedsAttention?(false)
        continuation.resume(returning: decision)
        if decision == .stop { stop() }
    }

    func clear() {
        guard !isRunning else { return }
        entries = []
        status = "Ready"
    }

    // MARK: Agent callbacks

    private func handle(_ event: AgentEvent) {
        guard isRunning else { return }
        switch event {
        case .status(let text): status = text
        case .narration(let text): append(.narration, text)
        case .action(let text):
            append(.action, text)
            status = text
        case .actionFailed(let text): append(.failure, text)
        case .question: break // shown by ask(_:)
        case .usage(let tally): usage = tally
        }
    }

    private func ask(_ question: String) async -> String? {
        // Runs inside runTask, so a Stop that already landed shows up as cancellation here.
        guard isRunning, !Task.isCancelled else { return nil }
        append(.question, question)
        status = "Waiting for your answer"
        pendingQuestion = question
        answer = ""
        onNeedsAttention?(true)
        return await withCheckedContinuation { questionContinuation = $0 }
    }

    private func confirm(_ action: Action) async -> ConfirmDecision {
        guard isRunning, !Task.isCancelled else { return .stop }
        status = "Waiting for approval"
        pendingConfirmation = action.summary
        onNeedsAttention?(true)
        return await withCheckedContinuation { confirmContinuation = $0 }
    }

    private func finish(_ result: Result<AgentOutcome, Error>, cancelled: Bool) {
        resolvePrompts()
        runTask = nil
        isRunning = false
        switch result {
        case .success(let outcome):
            append(outcome.success ? .result : .failure, outcome.summary)
            switch outcome.reason {
            case .done: status = outcome.success ? "Done" : "Could not finish"
            case .maxSteps: status = "Step limit reached"
            case .noAction: status = "Stopped"
            }
        case .failure(let error):
            if cancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                append(.error, "Stopped.")
                status = "Stopped"
            } else {
                append(.error, error.localizedDescription)
                status = "Error"
            }
        }
        onRunningChanged?(false)
    }

    private func resolvePrompts() {
        let question = questionContinuation
        let confirmation = confirmContinuation
        questionContinuation = nil
        confirmContinuation = nil
        let hadPrompt = pendingQuestion != nil || pendingConfirmation != nil
        pendingQuestion = nil
        pendingConfirmation = nil
        question?.resume(returning: nil)
        confirmation?.resume(returning: .stop)
        if hadPrompt { onNeedsAttention?(false) }
    }

    private func append(_ kind: Entry.Kind, _ text: String) {
        entries.append(Entry(kind: kind, text: text))
        if entries.count > 200 { entries.removeFirst(entries.count - 200) }
    }
}
#endif
