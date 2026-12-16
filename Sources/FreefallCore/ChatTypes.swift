import Foundation

// OpenAI-compatible chat types, as accepted by OpenRouter's /chat/completions.

public enum ChatRole: String, Codable, Sendable {
    case system, user, assistant, tool
}

public struct ContentPart: Codable, Equatable, Sendable {
    public struct ImageURL: Codable, Equatable, Sendable {
        public var url: String
        public var detail: String?
    }

    public var type: String
    public var text: String?
    public var imageURL: ImageURL?

    enum CodingKeys: String, CodingKey {
        case type, text
        case imageURL = "image_url"
    }

    public static func text(_ text: String) -> ContentPart {
        ContentPart(type: "text", text: text, imageURL: nil)
    }

    public static func image(dataURL: String, detail: String? = nil) -> ContentPart {
        ContentPart(type: "image_url", text: nil, imageURL: ImageURL(url: dataURL, detail: detail))
    }

    public var isImage: Bool { type == "image_url" }
}

public enum MessageContent: Codable, Equatable, Sendable {
    case text(String)
    case parts([ContentPart])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self = .text(text)
        } else {
            self = .parts(try container.decode([ContentPart].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let text): try container.encode(text)
        case .parts(let parts): try container.encode(parts)
        }
    }

    public var plainText: String {
        switch self {
        case .text(let text): return text
        case .parts(let parts): return parts.compactMap(\.text).joined(separator: "\n")
        }
    }

    public var imageCount: Int {
        if case .parts(let parts) = self { return parts.filter(\.isImage).count }
        return 0
    }
}

public struct ToolCall: Codable, Equatable, Sendable {
    public struct Function: Codable, Equatable, Sendable {
        public var name: String
        public var arguments: String

        public init(name: String, arguments: String) {
            self.name = name
            self.arguments = arguments
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            // Some providers send arguments as an object instead of a JSON string.
            if let text = try? container.decodeIfPresent(String.self, forKey: .arguments) {
                arguments = text
            } else if let object = try? container.decodeIfPresent(JSONValue.self, forKey: .arguments) {
                arguments = String(decoding: try JSONEncoder().encode(object), as: UTF8.self)
            } else {
                arguments = "{}"
            }
        }
    }

    public var id: String
    public var type: String
    public var function: Function

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.type = "function"
        self.function = Function(name: name, arguments: arguments)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? "function"
        function = try container.decode(Function.self, forKey: .function)
    }
}

public struct ChatMessage: Codable, Equatable, Sendable {
    public var role: ChatRole
    public var content: MessageContent?
    public var toolCalls: [ToolCall]?
    public var toolCallID: String?
    /// Opaque reasoning state some models need echoed back on the next turn.
    public var reasoningDetails: JSONValue?

    enum CodingKeys: String, CodingKey {
        case role, content
        case toolCalls = "tool_calls"
        case toolCallID = "tool_call_id"
        case reasoningDetails = "reasoning_details"
    }

    public init(role: ChatRole, content: MessageContent?, toolCalls: [ToolCall]? = nil, toolCallID: String? = nil) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
    }

    public static func system(_ text: String) -> ChatMessage { ChatMessage(role: .system, content: .text(text)) }
    public static func user(_ text: String) -> ChatMessage { ChatMessage(role: .user, content: .text(text)) }
    public static func user(parts: [ContentPart]) -> ChatMessage { ChatMessage(role: .user, content: .parts(parts)) }
    public static func tool(callID: String, _ text: String) -> ChatMessage {
        ChatMessage(role: .tool, content: .text(text), toolCallID: callID)
    }
}

public struct ToolDefinition: Encodable, Equatable, Sendable {
    public struct Function: Encodable, Equatable, Sendable {
        public var name: String
        public var description: String
        public var parameters: JSONValue
    }

    public var type = "function"
    public var function: Function

    public init(name: String, description: String, parameters: JSONValue) {
        function = Function(name: name, description: description, parameters: parameters)
    }
}

public struct ChatRequest: Encodable, Sendable {
    public struct UsageOptions: Encodable, Sendable {
        public var include: Bool
    }

    public var model: String
    public var messages: [ChatMessage]
    public var tools: [ToolDefinition]?
    public var toolChoice: String?
    public var maxTokens: Int?
    public var temperature: Double?
    public var usage: UsageOptions?

    enum CodingKeys: String, CodingKey {
        case model, messages, tools, temperature, usage
        case toolChoice = "tool_choice"
        case maxTokens = "max_tokens"
    }

    public init(model: String, messages: [ChatMessage], tools: [ToolDefinition]? = nil,
                maxTokens: Int? = nil, temperature: Double? = nil)
    {
        self.model = model
        self.messages = messages
        self.tools = tools
        self.toolChoice = tools == nil ? nil : "auto"
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.usage = UsageOptions(include: true)
    }
}

public struct APIErrorBody: Decodable, Equatable, Sendable {
    public var message: String
    public var code: JSONValue?
}

public struct Usage: Decodable, Equatable, Sendable {
    public var promptTokens: Int?
    public var completionTokens: Int?
    public var totalTokens: Int?
    /// OpenRouter reports the request's cost in credits (US dollars).
    public var cost: Double?

    enum CodingKeys: String, CodingKey {
        case cost
        case promptTokens = "prompt_tokens"
        case completionTokens = "completion_tokens"
        case totalTokens = "total_tokens"
    }

    public init(promptTokens: Int? = nil, completionTokens: Int? = nil, totalTokens: Int? = nil, cost: Double? = nil) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
        self.cost = cost
    }
}

public struct ChatResponse: Decodable, Sendable {
    public struct Choice: Decodable, Sendable {
        public var message: ChatMessage?
        public var finishReason: String?
        public var error: APIErrorBody?

        enum CodingKeys: String, CodingKey {
            case message, error
            case finishReason = "finish_reason"
        }

        public init(message: ChatMessage?, finishReason: String? = nil) {
            self.message = message
            self.finishReason = finishReason
        }
    }

    public var id: String?
    public var model: String?
    public var choices: [Choice]
    public var usage: Usage?
    public var error: APIErrorBody?

    enum CodingKeys: String, CodingKey {
        case id, model, choices, usage, error
    }

    public init(choices: [Choice], usage: Usage? = nil) {
        self.choices = choices
        self.usage = usage
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        choices = try container.decodeIfPresent([Choice].self, forKey: .choices) ?? []
        usage = try container.decodeIfPresent(Usage.self, forKey: .usage)
        error = try container.decodeIfPresent(APIErrorBody.self, forKey: .error)
    }
}

/// An OpenRouter model, as listed by GET /models.
public struct ModelInfo: Decodable, Identifiable, Equatable, Sendable {
    public struct Architecture: Decodable, Equatable, Sendable {
        public var inputModalities: [String]?
        enum CodingKeys: String, CodingKey { case inputModalities = "input_modalities" }
    }

    public struct Pricing: Decodable, Equatable, Sendable {
        public var prompt: String?
        public var completion: String?
    }

    public var id: String
    public var name: String?
    public var contextLength: Int?
    public var architecture: Architecture?
    public var supportedParameters: [String]?
    public var pricing: Pricing?

    enum CodingKeys: String, CodingKey {
        case id, name, architecture, pricing
        case contextLength = "context_length"
        case supportedParameters = "supported_parameters"
    }

    public var acceptsImages: Bool { architecture?.inputModalities?.contains("image") ?? false }
    public var supportsTools: Bool { supportedParameters?.contains("tools") ?? false }

    /// "$3.00 / $15.00 per 1M tokens", or nil when pricing is missing.
    public var priceLabel: String? {
        guard let input = pricing?.prompt.flatMap(Double.init),
              let output = pricing?.completion.flatMap(Double.init) else { return nil }
        if input == 0 && output == 0 { return "free" }
        return String(format: "$%.2f / $%.2f per 1M tokens", input * 1_000_000, output * 1_000_000)
    }
}
