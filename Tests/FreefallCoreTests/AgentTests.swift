import XCTest
@testable import FreefallCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Fakes

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func with<R>(_ body: (inout Value) -> R) -> R {
        lock.lock(); defer { lock.unlock() }
        return body(&value)
    }
    var current: Value { with { $0 } }
}

struct ScriptedClient: ChatClient {
    let replies: Locked<[ChatMessage]>
    let requests = Locked<[ChatRequest]>([])

    init(_ replies: [ChatMessage]) { self.replies = Locked(replies) }

    func complete(_ request: ChatRequest) async throws -> ChatResponse {
        requests.with { $0.append(request) }
        let next = replies.with { $0.isEmpty ? nil : $0.removeFirst() }
        guard let next else { throw OpenRouterError.api("script exhausted") }
        return ChatResponse(choices: [.init(message: next)],
                            usage: Usage(promptTokens: 100, completionTokens: 10, cost: 0.001))
    }
}

struct FakeScreen: ScreenSource {
    let captures = Locked(0)
    func capture() async throws -> Screenshot {
        captures.with { $0 += 1 }
        return Screenshot(jpegData: Data([0xFF, 0xD8]), pixelWidth: 1280, pixelHeight: 800,
                          displayFrame: Rect(x: 0, y: 0, width: 1440, height: 900),
                          frontmostApp: "Finder", cursor: Point(x: 720, y: 450))
    }
}

struct FakePerformer: ActionPerformer {
    let performed = Locked<[Action]>([])
    var failWith: String?
    func perform(_ action: Action) async throws {
        performed.with { $0.append(action) }
        if let failWith { throw ActionParseError(failWith) }
    }
}

func assistant(_ text: String? = nil, calls: [(String, String)] = []) -> ChatMessage {
    let toolCalls = calls.enumerated().map { ToolCall(id: "call_\($0.offset)_\(UUID().uuidString.prefix(4))", name: $0.element.0, arguments: $0.element.1) }
    return ChatMessage(role: .assistant, content: text.map(MessageContent.text), toolCalls: toolCalls.isEmpty ? nil : toolCalls)
}

func config(_ change: (inout AgentConfig) -> Void = { _ in }) -> AgentConfig {
    var config = AgentConfig(model: "test/model", settleDelay: 0)
    change(&config)
    return config
}

// MARK: - Agent loop

final class AgentTests: XCTestCase {
    func testClickThenDone() async throws {
        let client = ScriptedClient([
            assistant("Opening the menu.", calls: [("click", #"{"x": 640, "y": 400}"#)]),
            assistant(calls: [("done", #"{"summary": "Menu opened."}"#)]),
        ])
        let screen = FakeScreen()
        let performer = FakePerformer()
        let events = Locked<[AgentEvent]>([])
        let agent = Agent(client: client, screen: screen, performer: performer, config: config(),
                          callbacks: AgentCallbacks(onEvent: { event in events.with { $0.append(event) } }))

        let outcome = try await agent.run(task: "open the menu")

        XCTAssertEqual(outcome.reason, .done)
        XCTAssertEqual(outcome.summary, "Menu opened.")
        XCTAssertTrue(outcome.success)
        XCTAssertEqual(outcome.steps, 2)
        XCTAssertEqual(outcome.usage.promptTokens, 200)
        XCTAssertEqual(outcome.usage.cost, 0.002, accuracy: 1e-9)
        // Model pixel (640, 400) on a 1280×800 shot of a 1440×900-point display → (720, 450).
        XCTAssertEqual(performer.performed.current, [.click(Point(x: 720, y: 450), button: .left, count: 1)])
        XCTAssertEqual(screen.captures.current, 2)
        XCTAssertTrue(events.current.contains(.narration("Opening the menu.")))
        XCTAssertTrue(events.current.contains(.action("Click at (720, 450)")))

        // The second request carries the tool result for the first call, matched by id.
        let second = client.requests.current[1]
        let firstCallID = second.messages.first { $0.role == .assistant }?.toolCalls?.first?.id
        let toolMessage = second.messages.first { $0.role == .tool }
        XCTAssertEqual(toolMessage?.toolCallID, firstCallID)
        XCTAssertEqual(toolMessage?.content?.plainText, "OK")
        XCTAssertEqual(second.model, "test/model")
        XCTAssertEqual(second.tools?.count, 11)
        // The screenshot message reports size, app and pointer in model space.
        let screenshotText = second.messages.last { $0.role == .user }?.content?.plainText ?? ""
        XCTAssertTrue(screenshotText.contains("1280×800"), screenshotText)
        XCTAssertTrue(screenshotText.contains("Frontmost app: Finder"), screenshotText)
        XCTAssertTrue(screenshotText.contains("Pointer at (640, 400)"), screenshotText)
    }

    func testEveryToolCallGetsAResultEvenAfterDone() async throws {
        let client = ScriptedClient([
            assistant(calls: [("done", #"{"summary": "ok"}"#), ("click", #"{"x": 1, "y": 1}"#)]),
        ])
        let performer = FakePerformer()
        let agent = Agent(client: client, screen: FakeScreen(), performer: performer, config: config())
        let outcome = try await agent.run(task: "t")
        XCTAssertEqual(outcome.reason, .done)
        XCTAssertTrue(performer.performed.current.isEmpty)
    }

    func testInvalidArgumentsAreReportedToTheModel() async throws {
        let client = ScriptedClient([
            assistant(calls: [("click", #"{"x": 1}"#)]),
            assistant(calls: [("done", #"{"summary": "gave up", "success": false}"#)]),
        ])
        let agent = Agent(client: client, screen: FakeScreen(), performer: FakePerformer(), config: config())
        let outcome = try await agent.run(task: "t")
        XCTAssertFalse(outcome.success)
        let toolText = client.requests.current[1].messages.first { $0.role == .tool }?.content?.plainText ?? ""
        XCTAssertTrue(toolText.hasPrefix("Error:"), toolText)
    }

    func testPerformerFailureIsReportedNotThrown() async throws {
        let client = ScriptedClient([
            assistant(calls: [("open_app", #"{"name": "Nope"}"#)]),
            assistant(calls: [("done", #"{"summary": "x"}"#)]),
        ])
        var performer = FakePerformer()
        performer.failWith = "No app named Nope"
        let agent = Agent(client: client, screen: FakeScreen(), performer: performer, config: config())
        _ = try await agent.run(task: "t")
        let toolText = client.requests.current[1].messages.first { $0.role == .tool }?.content?.plainText ?? ""
        XCTAssertEqual(toolText, "Error: No app named Nope")
    }

    func testNudgesOnceThenStops() async throws {
        let client = ScriptedClient([assistant("I think it's done."), assistant("Really done.")])
        let agent = Agent(client: client, screen: FakeScreen(), performer: FakePerformer(), config: config())
        let outcome = try await agent.run(task: "t")
        XCTAssertEqual(outcome.reason, .noAction)
        XCTAssertEqual(outcome.summary, "Really done.")
        XCTAssertTrue(client.requests.current[1].messages.contains { $0.content?.plainText == Agent.nudge })
    }

    func testAskUserPassesAnswerBack() async throws {
        let client = ScriptedClient([
            assistant(calls: [("ask_user", #"{"question": "Send the email?"}"#)]),
            assistant(calls: [("done", #"{"summary": "sent"}"#)]),
        ])
        let agent = Agent(client: client, screen: FakeScreen(), performer: FakePerformer(), config: config(),
                          callbacks: AgentCallbacks(askUser: { _ in "yes, send it" }))
        _ = try await agent.run(task: "t")
        let toolText = client.requests.current[1].messages.first { $0.role == .tool }?.content?.plainText
        XCTAssertEqual(toolText, "The user answered: yes, send it")
    }

    func testAskUserNilStopsTheRun() async throws {
        let client = ScriptedClient([assistant(calls: [("ask_user", #"{"question": "?"}"#)])])
        let agent = Agent(client: client, screen: FakeScreen(), performer: FakePerformer(), config: config())
        do {
            _ = try await agent.run(task: "t")
            XCTFail("expected cancellation")
        } catch is CancellationError {}
    }

    func testConfirmSkipAndStop() async throws {
        let client = ScriptedClient([
            assistant(calls: [("click", #"{"x": 1, "y": 1}"#)]),
            assistant(calls: [("press_keys", #"{"keys": "return"}"#)]),
        ])
        let performer = FakePerformer()
        let decisions = Locked<[ConfirmDecision]>([.skip, .stop])
        let agent = Agent(client: client, screen: FakeScreen(), performer: performer,
                          config: config { $0.confirmActions = true },
                          callbacks: AgentCallbacks(confirm: { _ in decisions.with { $0.removeFirst() } }))
        do {
            _ = try await agent.run(task: "t")
            XCTFail("expected cancellation")
        } catch is CancellationError {}
        XCTAssertTrue(performer.performed.current.isEmpty)
        let toolText = client.requests.current[1].messages.first { $0.role == .tool }?.content?.plainText ?? ""
        XCTAssertTrue(toolText.contains("declined"), toolText)
    }

    func testMaxSteps() async throws {
        let client = ScriptedClient(Array(repeating: assistant(calls: [("wait", #"{"seconds": 0}"#)]), count: 3))
        let agent = Agent(client: client, screen: FakeScreen(), performer: FakePerformer(),
                          config: config { $0.maxSteps = 3 })
        let outcome = try await agent.run(task: "t")
        XCTAssertEqual(outcome.reason, .maxSteps)
        XCTAssertEqual(outcome.steps, 3)
    }

    func testOnlyRecentScreenshotsAreSent() async throws {
        let client = ScriptedClient(
            Array(repeating: assistant(calls: [("wait", #"{"seconds": 0}"#)]), count: 5)
                + [assistant(calls: [("done", "{}")])])
        let agent = Agent(client: client, screen: FakeScreen(), performer: FakePerformer(),
                          config: config { $0.keepScreenshots = 2 })
        _ = try await agent.run(task: "t")
        let last = try XCTUnwrap(client.requests.current.last)
        XCTAssertEqual(last.messages.reduce(0) { $0 + ($1.content?.imageCount ?? 0) }, 2)
    }

    func testCancellation() async throws {
        let client = ScriptedClient(Array(repeating: assistant(calls: [("wait", #"{"seconds": 0}"#)]), count: 100))
        let agent = Agent(client: client, screen: FakeScreen(), performer: FakePerformer(),
                          config: config { $0.settleDelay = 0.05; $0.maxSteps = 100 })
        let task = Task { try await agent.run(task: "t") }
        try await Task.sleep(nanoseconds: 120_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {}
        XCTAssertLessThan(client.requests.current.count, 100)
    }
}

// MARK: - HTTP client

struct FakeTransport: HTTPTransport {
    let responses: Locked<[(Int, String)]>
    let seen = Locked<[URLRequest]>([])
    init(_ responses: [(Int, String)]) { self.responses = Locked(responses) }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        seen.with { $0.append(request) }
        let (status, body) = responses.with { $0.removeFirst() }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

final class OpenRouterClientTests: XCTestCase {
    let ok = #"{"choices":[{"message":{"role":"assistant","content":"hi"}}]}"#

    func testHeadersAndEndpoint() async throws {
        let transport = FakeTransport([(200, ok)])
        let client = OpenRouterClient(apiKey: " sk-or-test \n", transport: transport)
        let response = try await client.complete(ChatRequest(model: "m", messages: [.user("x")]))
        XCTAssertEqual(response.choices.first?.message?.content?.plainText, "hi")
        let request = try XCTUnwrap(transport.seen.current.first)
        XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-or-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Title"), "Freefall")
    }

    func testRetriesRateLimitThenSucceeds() async throws {
        let transport = FakeTransport([(429, #"{"error":{"message":"slow down"}}"#), (200, ok)])
        let client = OpenRouterClient(apiKey: "k", transport: transport, retryBaseDelay: 0.01)
        _ = try await client.complete(ChatRequest(model: "m", messages: [.user("x")]))
        XCTAssertEqual(transport.seen.current.count, 2)
    }

    func testSurfacesErrors() async {
        let client = OpenRouterClient(apiKey: "k", transport: FakeTransport([(401, #"{"error":{"message":"No auth"}}"#)]))
        do {
            _ = try await client.complete(ChatRequest(model: "m", messages: [.user("x")]))
            XCTFail("expected error")
        } catch let error as OpenRouterError {
            XCTAssertEqual(error, .http(status: 401, message: "No auth"))
            XCTAssertTrue(error.localizedDescription.contains("API key"))
        } catch {
            XCTFail("unexpected \(error)")
        }

        let inBody = OpenRouterClient(apiKey: "k", transport: FakeTransport([(200, #"{"error":{"message":"model not found","code":400}}"#)]))
        do {
            _ = try await inBody.complete(ChatRequest(model: "m", messages: [.user("x")]))
            XCTFail("expected error")
        } catch let error as OpenRouterError {
            XCTAssertEqual(error, .api("model not found"))
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testMissingKey() async {
        do {
            _ = try await OpenRouterClient(apiKey: "  ").complete(ChatRequest(model: "m", messages: []))
            XCTFail("expected error")
        } catch let error as OpenRouterError {
            XCTAssertEqual(error, .missingAPIKey)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testListComputerUseModels() async throws {
        let body = """
        {"data":[
         {"id":"b/text-only","architecture":{"input_modalities":["text"]},"supported_parameters":["tools"]},
         {"id":"a/vision-tools","architecture":{"input_modalities":["text","image"]},"supported_parameters":["tools"]},
         {"id":"c/vision-no-tools","architecture":{"input_modalities":["image"]},"supported_parameters":["max_tokens"]}]}
        """
        let transport = FakeTransport([(200, body)])
        let models = try await OpenRouterClient(apiKey: "", transport: transport).listComputerUseModels()
        XCTAssertEqual(models.map(\.id), ["a/vision-tools"])
        XCTAssertEqual(transport.seen.current.first?.url?.absoluteString, "https://openrouter.ai/api/v1/models")
        XCTAssertNil(transport.seen.current.first?.value(forHTTPHeaderField: "Authorization"))
    }
}
