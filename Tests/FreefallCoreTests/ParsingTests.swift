import XCTest
@testable import FreefallCore

final class KeyComboTests: XCTestCase {
    func testShortcutWithModifiers() throws {
        XCTAssertEqual(try KeyCombo.parse("cmd+shift+t"), KeyCombo(modifiers: [.command, .shift], key: "t"))
        XCTAssertEqual(try KeyCombo.parse("Cmd + Shift + T"), KeyCombo(modifiers: [.shift, .command], key: "t"))
    }

    func testModifierOrderIsCanonical() throws {
        XCTAssertEqual(try KeyCombo.parse("shift+cmd+ctrl+z").modifiers, [.control, .shift, .command])
    }

    func testNamedKeysAndAliases() throws {
        XCTAssertEqual(try KeyCombo.parse("Return").key, "return")
        XCTAssertEqual(try KeyCombo.parse("enter").key, "return")
        XCTAssertEqual(try KeyCombo.parse("esc").key, "escape")
        XCTAssertEqual(try KeyCombo.parse("backspace").key, "delete")
        XCTAssertEqual(try KeyCombo.parse("page_down").key, "pagedown")
        XCTAssertEqual(try KeyCombo.parse("ArrowUp").key, "up")
        XCTAssertEqual(try KeyCombo.parse("F5").key, "f5")
        XCTAssertEqual(try KeyCombo.parse("cmd+space"), KeyCombo(modifiers: [.command], key: "space"))
    }

    func testPlusKeyAndDashSeparator() throws {
        XCTAssertEqual(try KeyCombo.parse("cmd++"), KeyCombo(modifiers: [.command], key: "+"))
        XCTAssertEqual(try KeyCombo.parse("+"), KeyCombo(modifiers: [], key: "+"))
        XCTAssertEqual(try KeyCombo.parse("ctrl-c"), KeyCombo(modifiers: [.control], key: "c"))
        XCTAssertEqual(try KeyCombo.parse("cmd+-"), KeyCombo(modifiers: [.command], key: "-"))
    }

    func testRejectsNonsense() {
        XCTAssertThrowsError(try KeyCombo.parse("cmd+banana"))
        XCTAssertThrowsError(try KeyCombo.parse("cmd+shift"))
        XCTAssertThrowsError(try KeyCombo.parse("a+b"))
        XCTAssertThrowsError(try KeyCombo.parse("  "))
    }
}

final class ActionParsingTests: XCTestCase {
    func testClickDefaultsAndVariants() throws {
        XCTAssertEqual(try Action.parse(name: "click", arguments: #"{"x": 10, "y": 20}"#),
                       .click(Point(x: 10, y: 20), button: .left, count: 1))
        XCTAssertEqual(try Action.parse(name: "click", arguments: #"{"x": "10", "y": 20.5, "button": "RIGHT"}"#),
                       .click(Point(x: 10, y: 20.5), button: .right, count: 1))
        XCTAssertEqual(try Action.parse(name: "click", arguments: #"{"coordinate": [3, 4], "clicks": 2}"#),
                       .click(Point(x: 3, y: 4), button: .left, count: 2))
        XCTAssertEqual(try Action.parse(name: "double_click", arguments: #"{"x": 1, "y": 2}"#),
                       .click(Point(x: 1, y: 2), button: .left, count: 2))
    }

    func testClickRejectsBadInput() {
        XCTAssertThrowsError(try Action.parse(name: "click", arguments: #"{"x": 1}"#))
        XCTAssertThrowsError(try Action.parse(name: "click", arguments: #"{"x": 1, "y": 2, "clicks": 7}"#))
        XCTAssertThrowsError(try Action.parse(name: "click", arguments: #"{"x": 1, "y": 2, "button": "fourth"}"#))
        XCTAssertThrowsError(try Action.parse(name: "click", arguments: "not json"))
    }

    func testScrollDragTypeKeys() throws {
        XCTAssertEqual(try Action.parse(name: "scroll", arguments: #"{"x": 5, "y": 6, "direction": "down"}"#),
                       .scroll(Point(x: 5, y: 6), direction: .down, amount: 5))
        XCTAssertEqual(try Action.parse(name: "scroll", arguments: #"{"x": 5, "y": 6, "direction": "up", "amount": 500}"#),
                       .scroll(Point(x: 5, y: 6), direction: .up, amount: 30))
        XCTAssertEqual(try Action.parse(name: "drag", arguments: #"{"start_x": 1, "start_y": 2, "end_x": 3, "end_y": 4}"#),
                       .drag(from: Point(x: 1, y: 2), to: Point(x: 3, y: 4)))
        XCTAssertEqual(try Action.parse(name: "type_text", arguments: #"{"text": "hi\nthere"}"#), .typeText("hi\nthere"))
        XCTAssertThrowsError(try Action.parse(name: "type_text", arguments: #"{"text": ""}"#))
        XCTAssertEqual(try Action.parse(name: "press_keys", arguments: #"{"keys": "cmd+l"}"#),
                       .key(KeyCombo(modifiers: [.command], key: "l")))
        XCTAssertEqual(try Action.parse(name: "key", arguments: #"{"key": "Return"}"#),
                       .key(KeyCombo(modifiers: [], key: "return")))
    }

    func testOpenURLOnlyAllowsWeb() throws {
        XCTAssertEqual(try Action.parse(name: "open_url", arguments: #"{"url": "example.com/a"}"#),
                       .openURL(URL(string: "https://example.com/a")!))
        XCTAssertThrowsError(try Action.parse(name: "open_url", arguments: #"{"url": "file:///etc/passwd"}"#))
        XCTAssertThrowsError(try Action.parse(name: "open_url", arguments: #"{"url": "javascript:alert(1)"}"#))
    }

    func testWaitDoneAskAndUnknown() throws {
        XCTAssertEqual(try Action.parse(name: "wait", arguments: #"{"seconds": 99}"#), .wait(10))
        XCTAssertEqual(try Action.parse(name: "done", arguments: ""), .done(summary: "Done.", success: true))
        XCTAssertEqual(try Action.parse(name: "done", arguments: #"{"summary": "nope", "success": false}"#),
                       .done(summary: "nope", success: false))
        XCTAssertEqual(try Action.parse(name: "ask_user", arguments: #"{"question": "Send it?"}"#), .askUser("Send it?"))
        XCTAssertEqual(try Action.parse(name: "open_app", arguments: #"{"name": " Notes "}"#), .openApp("Notes"))
        XCTAssertThrowsError(try Action.parse(name: "format_disk", arguments: "{}"))
    }

    func testArgumentsSentAsObjectAreAccepted() throws {
        let json = #"{"id": "c1", "function": {"name": "click", "arguments": {"x": 1, "y": 2}}}"#
        let call = try JSONDecoder().decode(ToolCall.self, from: Data(json.utf8))
        XCTAssertEqual(call.type, "function")
        XCTAssertEqual(try Action.parse(name: call.function.name, arguments: call.function.arguments),
                       .click(Point(x: 1, y: 2), button: .left, count: 1))
    }

    func testSummaries() {
        XCTAssertEqual(Action.click(Point(x: 1.4, y: 2.6), button: .left, count: 2).summary, "Double-click at (1, 3)")
        XCTAssertEqual(Action.key(KeyCombo(modifiers: [.command], key: "c")).summary, "Press command+c")
    }
}

final class CoordinateMapperTests: XCTestCase {
    let frame = Rect(x: 0, y: 0, width: 1440, height: 900)

    func testPixelsScaleToPoints() {
        let mapper = CoordinateMapper(mode: .pixels, imageWidth: 1280, imageHeight: 800, displayFrame: frame)
        XCTAssertEqual(mapper.toScreen(Point(x: 640, y: 400)), Point(x: 720, y: 450))
        XCTAssertEqual(mapper.toScreen(Point(x: 0, y: 0)), Point(x: 0, y: 0))
    }

    func testSecondaryDisplayOffset() {
        let mapper = CoordinateMapper(mode: .pixels, imageWidth: 1920, imageHeight: 1080,
                                      displayFrame: Rect(x: 1440, y: -180, width: 1920, height: 1080))
        XCTAssertEqual(mapper.toScreen(Point(x: 100, y: 100)), Point(x: 1540, y: -80))
    }

    func testNormalized() {
        let mapper = CoordinateMapper(mode: .normalized1000, imageWidth: 1280, imageHeight: 800, displayFrame: frame)
        XCTAssertEqual(mapper.toScreen(Point(x: 500, y: 500)), Point(x: 720, y: 450))
        XCTAssertEqual(mapper.toModel(Point(x: 720, y: 450)), Point(x: 500, y: 500))
    }

    func testClampsOntoDisplay() {
        let mapper = CoordinateMapper(mode: .pixels, imageWidth: 1280, imageHeight: 800, displayFrame: frame)
        XCTAssertEqual(mapper.toScreen(Point(x: 5000, y: -20)), Point(x: 1439, y: 0))
    }
}

final class WireFormatTests: XCTestCase {
    func testRequestEncoding() throws {
        let request = ChatRequest(
            model: "m", messages: [.system("s"), .user(parts: [.text("t"), .image(dataURL: "data:x")])],
            tools: ToolKit.definitions(mode: .pixels), maxTokens: 100)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let object = try JSONSerialization.jsonObject(with: encoder.encode(request)) as! [String: Any]
        XCTAssertEqual(object["tool_choice"] as? String, "auto")
        XCTAssertEqual(object["max_tokens"] as? Int, 100)
        XCTAssertNil(object["temperature"])
        XCTAssertEqual((object["usage"] as? [String: Any])?["include"] as? Bool, true)
        let messages = object["messages"] as! [[String: Any]]
        XCTAssertEqual(messages[0]["content"] as? String, "s")
        let parts = messages[1]["content"] as! [[String: Any]]
        XCTAssertEqual((parts[1]["image_url"] as? [String: Any])?["url"] as? String, "data:x")
        XCTAssertNil(parts[0]["image_url"])
        let tools = object["tools"] as! [[String: Any]]
        XCTAssertEqual(tools.count, 11)
        let click = (tools[0]["function"] as! [String: Any])
        XCTAssertEqual(click["name"] as? String, "click")
        XCTAssertEqual(((click["parameters"] as! [String: Any])["required"] as? [String]), ["x", "y"])
    }

    func testResponseDecodingKeepsReasoningDetails() throws {
        let json = """
        {"id":"gen-1","choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","content":null,
        "reasoning_details":[{"type":"reasoning.encrypted","data":"abc"}],
        "tool_calls":[{"id":"call_1","type":"function","function":{"name":"click","arguments":"{\\"x\\":1,\\"y\\":2}"}}]}}],
        "usage":{"prompt_tokens":1200,"completion_tokens":30,"total_tokens":1230,"cost":0.0042}}
        """
        let response = try JSONDecoder().decode(ChatResponse.self, from: Data(json.utf8))
        let message = try XCTUnwrap(response.choices.first?.message)
        XCTAssertNil(message.content)
        XCTAssertEqual(message.toolCalls?.first?.function.name, "click")
        XCTAssertEqual(response.usage?.cost, 0.0042)
        // Round trip: the reasoning state must be sent back unchanged.
        let reencoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(message)) as! [String: Any]
        XCTAssertNotNil(reencoded["reasoning_details"])
        XCTAssertNil(reencoded["content"])
    }

    func testModelFiltering() throws {
        let json = """
        {"id":"a/vision","architecture":{"input_modalities":["text","image"]},"supported_parameters":["tools","max_tokens"],
         "pricing":{"prompt":"0.000003","completion":"0.000015"}}
        """
        let model = try JSONDecoder().decode(ModelInfo.self, from: Data(json.utf8))
        XCTAssertTrue(model.acceptsImages)
        XCTAssertTrue(model.supportsTools)
        XCTAssertEqual(model.priceLabel, "$3.00 / $15.00 per 1M tokens")
    }

    func testPruneImagesKeepsNewest() {
        func shot(_ n: Int) -> ChatMessage { .user(parts: [.text("s\(n)"), .image(dataURL: "data:\(n)")]) }
        let messages: [ChatMessage] = [.system("x"), .user("task"), shot(1), shot(2), shot(3), shot(4)]
        let pruned = Agent.pruneImages(messages, keep: 2)
        XCTAssertEqual(pruned.map { $0.content?.imageCount ?? 0 }, [0, 0, 0, 0, 1, 1])
        XCTAssertTrue(pruned[2].content!.plainText.contains("s1"))
        XCTAssertTrue(pruned[2].content!.plainText.contains("removed"))
    }

    func testSystemPromptMentionsMode() {
        XCTAssertTrue(SystemPrompt.make(mode: .normalized1000).contains("0–1000"))
        XCTAssertTrue(SystemPrompt.make(mode: .pixels).contains("pixels"))
    }
}
