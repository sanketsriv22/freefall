import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol ChatClient: Sendable {
    func complete(_ request: ChatRequest) async throws -> ChatResponse
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw OpenRouterError.invalidResponse }
        return (data, http)
    }
}

public enum OpenRouterError: Error, LocalizedError, Equatable {
    case missingAPIKey
    case invalidResponse
    case http(status: Int, message: String)
    case api(String)
    case decoding(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "No OpenRouter API key. Add one in Settings."
        case .invalidResponse:
            return "OpenRouter sent a response that was not HTTP."
        case .http(401, _):
            return "OpenRouter rejected the API key (401). Check it in Settings."
        case .http(402, let message):
            return "OpenRouter says the account is out of credits (402). \(message)"
        case .http(let status, let message):
            return "OpenRouter error \(status): \(message)"
        case .api(let message):
            return "OpenRouter error: \(message)"
        case .decoding(let body):
            return "Could not read OpenRouter's response: \(body)"
        case .emptyResponse:
            return "The model returned no message."
        }
    }
}

public struct OpenRouterClient: ChatClient {
    public static let defaultBaseURL = URL(string: "https://openrouter.ai/api/v1")!

    public var apiKey: String
    public var baseURL: URL
    public var transport: any HTTPTransport
    public var maxRetries: Int
    public var retryBaseDelay: Double
    public var appTitle: String

    public init(apiKey: String,
                baseURL: URL = OpenRouterClient.defaultBaseURL,
                transport: any HTTPTransport = URLSessionTransport(),
                maxRetries: Int = 2,
                retryBaseDelay: Double = 1.0,
                appTitle: String = "Freefall")
    {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseURL = baseURL
        self.transport = transport
        self.maxRetries = maxRetries
        self.retryBaseDelay = retryBaseDelay
        self.appTitle = appTitle
    }

    public func complete(_ request: ChatRequest) async throws -> ChatResponse {
        guard !apiKey.isEmpty else { throw OpenRouterError.missingAPIKey }
        var urlRequest = makeRequest(path: "chat/completions", method: "POST")
        urlRequest.httpBody = try JSONEncoder().encode(request)
        let data = try await send(urlRequest)

        let response: ChatResponse
        do {
            response = try JSONDecoder().decode(ChatResponse.self, from: data)
        } catch {
            throw OpenRouterError.decoding(String(decoding: data.prefix(400), as: UTF8.self))
        }
        if let error = response.error ?? response.choices.first?.error {
            throw OpenRouterError.api(error.message)
        }
        guard response.choices.first?.message != nil else { throw OpenRouterError.emptyResponse }
        return response
    }

    /// All models OpenRouter lists, sorted by id.
    public func listModels() async throws -> [ModelInfo] {
        struct ModelList: Decodable { var data: [ModelInfo] }
        let data = try await send(makeRequest(path: "models", method: "GET"))
        do {
            return try JSONDecoder().decode(ModelList.self, from: data).data.sorted { $0.id < $1.id }
        } catch {
            throw OpenRouterError.decoding(String(decoding: data.prefix(400), as: UTF8.self))
        }
    }

    /// Models that can both see screenshots and call tools: the ones that can drive a computer.
    public func listComputerUseModels() async throws -> [ModelInfo] {
        try await listModels().filter { $0.acceptsImages && $0.supportsTools }
    }

    func makeRequest(path: String, method: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 180
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(appTitle, forHTTPHeaderField: "X-Title")
        return request
    }

    func send(_ request: URLRequest) async throws -> Data {
        var attempt = 0
        while true {
            let (data, http) = try await transport.send(request)
            if (200..<300).contains(http.statusCode) { return data }
            let retryable = http.statusCode == 408 || http.statusCode == 429
                || [500, 502, 503, 504].contains(http.statusCode)
            if retryable && attempt < maxRetries {
                attempt += 1
                let delay = retryBaseDelay * pow(2, Double(attempt - 1))
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                continue
            }
            throw OpenRouterError.http(status: http.statusCode, message: Self.errorMessage(from: data))
        }
    }

    static func errorMessage(from data: Data) -> String {
        struct Envelope: Decodable { var error: APIErrorBody }
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data) {
            return envelope.error.message
        }
        let text = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "no details" : text
    }
}
