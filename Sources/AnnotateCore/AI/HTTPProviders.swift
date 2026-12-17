import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An HTTP request of a provider. A test gives a transport that answers from memory.
public struct AIHTTPRequest: Sendable, Equatable {
    public var url: URL
    public var headers: [String: String]
    public var body: Data
    public var timeout: TimeInterval
}

public struct AIHTTPResponse: Sendable, Equatable {
    public var status: Int
    public var body: Data
    /// Header names in lowercase.
    public var headers: [String: String]

    public init(status: Int, body: Data, headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    /// Seconds from `Retry-After`: a number of seconds or an HTTP date. Nil when absent or not readable.
    public func retryAfter(now: Date = Date()) -> TimeInterval? {
        guard let raw = headers["retry-after"]?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if let seconds = Double(raw) { return seconds >= 0 ? seconds : nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: raw).map { max(0, $0.timeIntervalSince(now)) }
    }
}

public protocol AITransport: Sendable {
    /// Sends a POST. Throws `AIFailure.network` or `AIFailure.timeout`.
    func send(_ request: AIHTTPRequest) async throws -> AIHTTPResponse
}

/// The transport of the app: `URLSession`, with no cookies and no cache.
public struct URLSessionTransport: AITransport {
    public init() {}

    public func send(_ request: AIHTTPRequest) async throws -> AIHTTPResponse {
        var r = URLRequest(url: request.url, timeoutInterval: request.timeout)
        r.httpMethod = "POST"
        r.httpBody = request.body
        for (name, value) in request.headers { r.setValue(value, forHTTPHeaderField: name) }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: r)
            let http = response as? HTTPURLResponse
            var headers: [String: String] = [:]
            for (name, value) in http?.allHeaderFields ?? [:] { headers["\(name)"] = "\(value)" }
            return AIHTTPResponse(status: http?.statusCode ?? 0, body: data, headers: headers)
        } catch let error as URLError where error.code == .timedOut {
            throw AIFailure.timeout
        } catch {
            throw AIFailure.network(error.localizedDescription)
        }
    }
}

/// A provider with the chat completions API of OpenAI: OpenRouter, and any
/// endpoint that speaks it, for example Ollama or LM Studio on this Mac.
///
/// The answer comes as a call of one tool. The request forces that tool and
/// asks for strict arguments. When an endpoint refuses that with 400, one
/// more call goes out without the forced choice, and the checks of
/// `StructuredOutput` do the rest.
public struct OpenAICompatibleProvider: AIProvider {
    public let providerID: AIProviderID
    public var id: String { providerID.rawValue }
    public var label: String { providerID.label }
    /// For example `https://openrouter.ai/api/v1`.
    public var baseURL: URL
    public var defaultModel: String?
    /// The key, from the Keychain or the environment. Nil: no key. A local endpoint needs none.
    public var key: @Sendable () -> String?
    public var transport: any AITransport

    public static let openRouterURL = URL(string: "https://openrouter.ai/api/v1")!

    public init(_ providerID: AIProviderID = .openAICompatible, baseURL: URL, defaultModel: String? = nil,
                key: @escaping @Sendable () -> String?, transport: any AITransport = URLSessionTransport()) {
        self.providerID = providerID
        self.baseURL = baseURL
        self.defaultModel = defaultModel
        self.key = key
        self.transport = transport
    }

    /// OpenRouter with the key that `key` gives.
    public static func openRouter(model: String?, key: @escaping @Sendable () -> String?,
                                  transport: any AITransport = URLSessionTransport()) -> OpenAICompatibleProvider {
        OpenAICompatibleProvider(.openRouter, baseURL: openRouterURL, defaultModel: model, key: key, transport: transport)
    }

    /// True when the endpoint is this Mac.
    public var isLocal: Bool {
        guard let host = baseURL.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    public var leavesDevice: Bool { !isLocal }

    public var destination: String {
        if isLocal { return "this Mac" }
        return providerID == .openRouter ? "OpenRouter and the maker of the model" : (baseURL.host ?? baseURL.absoluteString)
    }

    public var privacyLine: String {
        if isLocal { return "The text of a session goes to the model on this Mac (\(baseURL.host ?? "localhost")). Nothing leaves the Mac." }
        if providerID == .openRouter {
            return "The text of a session (words, names, window titles) goes to OpenRouter and the maker of the model that you pick. "
                + "Annotate asks OpenRouter for providers that keep no data and do not train on it. No audio and no video."
        }
        return "The text of a session (words, names, window titles) goes to \(baseURL.host ?? "the endpoint"). No audio and no video."
    }

    public func availability() async -> AIAvailability {
        if !isLocal, (key() ?? "").isEmpty { return .missing("Add a key for \(label) in Settings.") }
        if (defaultModel ?? "").isEmpty { return .missing("Pick a model for \(label) in Settings.") }
        return .ready
    }

    public func complete(_ request: AIRequest) async throws -> AIResponse {
        guard let model = request.model ?? defaultModel, !model.isEmpty else {
            throw AIFailure.notAvailable("Pick a model for \(label) in Settings.")
        }
        let secret = key() ?? ""
        if secret.isEmpty, !isLocal { throw AIFailure.notAvailable("Add a key for \(label) in Settings.") }
        var headers = ["Content-Type": "application/json", "Accept": "application/json"]
        if !secret.isEmpty { headers["Authorization"] = "Bearer \(secret)" }
        let url = baseURL.appendingPathComponent("chat/completions")

        func send(forced: Bool) async throws -> AIHTTPResponse {
            let body = Self.body(request, model: model, forced: forced, openRouter: providerID == .openRouter)
            return try await transport.send(AIHTTPRequest(url: url, headers: headers, body: Data(body.text().utf8), timeout: request.timeout))
        }
        var response = try await send(forced: true)
        // Some models behind an endpoint do not take a forced tool or strict arguments.
        if response.status == 400 { response = try await send(forced: false) }
        guard (200..<300).contains(response.status) else {
            if response.status == 429 || response.status == 503, let wait = response.retryAfter() {
                throw AIFailure.busy(response.status, retryAfter: wait)
            }
            throw AIFailure.http(response.status, Self.errorText(response.body))
        }
        guard let json = JSONValue.parse(String(decoding: response.body, as: UTF8.self)) else { throw AIFailure.noAnswer }
        if case .array(let choices)? = json["choices"], choices.first?["finish_reason"]?.stringValue == "length" {
            throw AIFailure.truncated
        }
        guard let answer = Self.answer(in: json, tool: request.tool) else { throw AIFailure.noAnswer }
        return AIResponse(json: answer, model: json["model"]?.stringValue ?? model,
                          inputTokens: json["usage"]?["prompt_tokens"]?.intValue,
                          outputTokens: json["usage"]?["completion_tokens"]?.intValue)
    }

    /// The request body.
    static func body(_ request: AIRequest, model: String, forced: Bool, openRouter: Bool) -> JSONValue {
        var messages: [JSONValue] = [
            ["role": "system", "content": .string(request.system)],
            ["role": "user", "content": .string(request.prompt)],
        ]
        if let repair = request.repair { messages.append(["role": "user", "content": .string(repair.text)]) }
        var function: [String: JSONValue] = [
            "name": .string(request.tool), "description": .string(request.toolDescription), "parameters": request.schema,
        ]
        if forced { function["strict"] = true }
        var body: [String: JSONValue] = [
            "model": .string(model),
            "messages": .array(messages),
            "tools": [["type": "function", "function": .object(function)]],
            "max_tokens": .number(Double(request.maxOutputTokens)),
        ]
        if forced {
            body["tool_choice"] = ["type": "function", "function": ["name": .string(request.tool)]]
            // OpenRouter: use only upstream providers that support each parameter of this request.
            if openRouter { body["provider"] = ["require_parameters": true] }
        }
        if openRouter {
            // As in Prospector: only upstream providers that keep no data and do not train on it.
            var routing: [String: JSONValue] = [:]
            if case .object(let set)? = body["provider"] { routing = set }
            routing["data_collection"] = "deny"
            routing["zdr"] = true
            body["provider"] = .object(routing)
        }
        return .object(body)
    }

    /// The arguments of the tool call, or the JSON in the text when the model did not call the tool.
    static func answer(in json: JSONValue, tool: String) -> JSONValue? {
        guard case .array(let choices)? = json["choices"], let message = choices.first?["message"] else { return nil }
        if case .array(let calls)? = message["tool_calls"] {
            let named = calls.first { $0["function"]?["name"]?.stringValue == tool } ?? calls.first
            if let arguments = named?["function"]?["arguments"] {
                if let text = arguments.stringValue { return AIText.json(in: text) }
                if arguments.isContainer { return arguments }
            }
        }
        if let text = message["content"]?.stringValue { return AIText.json(in: text) }
        return nil
    }

    /// A short error text of the provider. It never holds the request.
    static func errorText(_ body: Data) -> String {
        let text = String(decoding: body.prefix(2_000), as: UTF8.self)
        let message = JSONValue.parse(text)?["error"]?["message"]?.stringValue ?? JSONValue.parse(text)?["error"]?.stringValue
        return String((message ?? text).prefix(200)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
