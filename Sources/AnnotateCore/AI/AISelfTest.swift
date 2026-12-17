import Foundation

/// The "Test" button of a provider in Settings: one small call that shows that
/// the provider is there, signed in, and gives an answer in the asked shape.
///
/// The call sends one fixed sentence and no text of a session, so the click on
/// "Test", beside the name of the destination, is the yes for it.
public enum AISelfTest {
    public static let tool = "submit_check"
    /// The word that the model must give back.
    public static let word = "annotate"

    static let schema: JSONValue = [
        "type": "object", "additionalProperties": false, "required": ["ok", "word"],
        "properties": ["ok": ["type": "boolean"], "word": ["type": "string"]],
    ]

    struct Answer: Decodable, Sendable {
        var ok: Bool
        var word: String
    }

    public struct Report: Sendable, Equatable {
        public var ok: Bool
        public var milliseconds: Int
        /// The model that answered, when the provider says it.
        public var model: String?
        /// Why it failed, ready to show. Nil when it worked.
        public var problem: String?

        /// One line for Settings: "Works. 1.2 s, claude-haiku-4-5." or the problem.
        public var line: String {
            guard ok else { return problem ?? "The test failed." }
            let seconds = String(format: "%.1f", Double(milliseconds) / 1_000)
            return "Works. \(seconds) s\(model.map { ", \($0)" } ?? "")."
        }
    }

    /// The request of the test. It holds no text of the person.
    public static func request(model: String? = nil) -> AIRequest {
        var r = AIRequest(system: "You answer a connection test of the app Annotate with one call of \(tool).",
                          prompt: "Call \(tool) with ok true and the word \"\(word)\".",
                          tool: tool, toolDescription: "Answer the connection test.", schema: schema, model: model)
        r.maxOutputTokens = 200
        r.timeout = 60
        return r
    }

    /// Runs the test: one call, no retry, at most one repair turn.
    public static func run(provider: any AIProvider, model: String? = nil,
                           log: @escaping @Sendable (AICallLog) -> Void = { _ in },
                           now: @escaping @Sendable () -> Date = { Date() }) async -> Report {
        let started = now()
        func ms() -> Int { Int(now().timeIntervalSince(started) * 1_000) }
        if case .missing(let why) = await provider.availability() {
            return Report(ok: false, milliseconds: ms(), model: nil, problem: why)
        }
        let models = ModelName()
        let loop = StructuredOutput(maxRepairs: 1, retry: RetryPolicy(maxAttempts: 1), sleep: { _ in },
                                    log: { models.set($0.model); log($0) }, now: now)
        do {
            // The yes of this one call: the person clicked "Test" beside the name of the destination.
            let yes = AIConsent(provider: provider.id, destination: provider.destination)
            _ = try await loop.run(Answer.self, provider: provider, request: request(model: model), consent: .fixed(yes)) { answer in
                answer.ok && answer.word.lowercased() == word ? [] : ["word: must be \"\(word)\", and ok must be true."]
            }
            return Report(ok: true, milliseconds: ms(), model: models.get() ?? model, problem: nil)
        } catch let failure as AIFailure {
            return Report(ok: false, milliseconds: ms(), model: nil, problem: failure.description)
        } catch is CancellationError {
            return Report(ok: false, milliseconds: ms(), model: nil, problem: "The test was stopped.")
        } catch {
            return Report(ok: false, milliseconds: ms(), model: nil, problem: "The test failed: \(error)")
        }
    }

    /// The model name of the last call, from the log of the loop.
    private final class ModelName: @unchecked Sendable {
        private let lock = NSLock()
        private var name: String?
        func set(_ value: String?) { lock.withLock { if let value { name = value } } }
        func get() -> String? { lock.withLock { name } }
    }
}
