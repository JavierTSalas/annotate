import Foundation

/// When a failed call runs again, and how long it waits first.
public struct RetryPolicy: Sendable {
    /// Calls at most, the first one counted.
    public var maxAttempts: Int
    /// Seconds before the second call. Each later wait is twice as long, up to `cap`.
    public var base: TimeInterval
    public var cap: TimeInterval
    /// Seconds for all calls and waits of one job. A wait that would pass it is not started.
    public var budget: TimeInterval
    /// A number from 0.5 to 1 that scales each wait, so that many jobs do not call at the same moment.
    public var jitter: @Sendable () -> Double

    public init(maxAttempts: Int = 4, base: TimeInterval = 1, cap: TimeInterval = 20, budget: TimeInterval = 90,
                jitter: @escaping @Sendable () -> Double = { Double.random(in: 0.5...1) }) {
        self.maxAttempts = maxAttempts
        self.base = base
        self.cap = cap
        self.budget = budget
        self.jitter = jitter
    }

    /// The wait after failed call number `attempt`, counted from 1.
    public func delay(afterAttempt attempt: Int) -> TimeInterval {
        min(cap, base * pow(2, Double(max(0, attempt - 1)))) * min(1, max(0.5, jitter()))
    }
}

/// One line of the log for each call of a model.
public struct AICallLog: Sendable, Equatable {
    public enum Outcome: String, Sendable { case ok, repair, retry, failed }
    public var provider: String
    public var tool: String
    public var model: String?
    public var milliseconds: Int
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var outcome: Outcome
    /// The failure or the first validation errors. No text of a session.
    public var detail: String?

    public var line: String {
        var parts = ["ai", provider, tool, model ?? "-", "\(milliseconds) ms", outcome.rawValue]
        if let inputTokens, let outputTokens { parts.append("\(inputTokens)+\(outputTokens) tokens") }
        if let detail { parts.append(detail) }
        return parts.joined(separator: " · ")
    }
}

/// Gets an answer of a fixed shape from any provider, or a typed failure.
/// Nothing half-valid comes out.
///
/// 1. The call names one tool with a strict schema. The provider forces that tool.
/// 2. The answer passes three checks: it is JSON, it matches the schema
///    (an unknown field is an error), and it obeys the rules of the job
///    (`validate`: for example, a line number exists).
/// 3. A failed check goes back to the model with the errors: two repair turns
///    at most, then `AIFailure.invalid`.
/// 4. Too many requests, a server error or a lost connection run again after a
///    wait that grows, inside a time budget. The failure that comes out then
///    is `isRetryable`, so the job can go back to its queue.
public struct StructuredOutput: Sendable {
    public var maxRepairs: Int
    public var retry: RetryPolicy
    public var sleep: @Sendable (TimeInterval) async -> Void
    public var log: @Sendable (AICallLog) -> Void
    public var now: @Sendable () -> Date

    public init(maxRepairs: Int = 2, retry: RetryPolicy = RetryPolicy(),
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
                log: @escaping @Sendable (AICallLog) -> Void = { _ in },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.maxRepairs = maxRepairs
        self.retry = retry
        self.sleep = sleep
        self.log = log
        self.now = now
    }

    /// Runs the job and returns the decoded answer.
    /// - Parameters:
    ///   - consent: the yes of the person as it is now. The loop reads the gate before each call, so a
    ///     switch to another provider or to off stops the calls that follow. A provider that
    ///     stays on this Mac needs none.
    ///   - validate: the rules of the job. Each returned text is an error that the model can correct.
    public func run<T: Decodable & Sendable>(_ type: T.Type = T.self, provider: any AIProvider, request: AIRequest,
                                             consent: AIConsentGate = .none,
                                             validate: @Sendable (T) -> [String] = { _ in [] }) async throws -> T {
        let problems = JSONSchemaCheck.strictProblems(request.schema)
        precondition(problems.isEmpty, "The schema of \(request.tool) is not strict: \(problems.joined(separator: "; "))")

        var request = request
        var repairs = 0
        let started = now()
        while true {
            let response = try await call(provider, request, consent: consent, started: started)
            var errors = JSONSchemaCheck.validate(response.json, against: request.schema)
            var value: T?
            if errors.isEmpty {
                do {
                    value = try AnnotateJSON.decoder().decode(T.self, from: Data(response.json.text().utf8))
                } catch {
                    errors = ["The answer does not decode: \(Self.short(error))"]
                }
            }
            if let value {
                errors = validate(value)
                if errors.isEmpty { return value }
            }
            guard repairs < maxRepairs else {
                log(AICallLog(provider: provider.id, tool: request.tool, model: response.model ?? request.model, milliseconds: 0,
                              outcome: .failed, detail: Self.place(errors)))
                throw AIFailure.invalid(errors)
            }
            repairs += 1
            log(AICallLog(provider: provider.id, tool: request.tool, model: response.model ?? request.model, milliseconds: 0,
                          outcome: .repair, detail: Self.place(errors)))
            request.repair = AIRequest.Repair(answer: response.json.text(), errors: errors)
        }
    }

    /// Runs a job on the text of one session. It adds the two rules of a session to `run`:
    /// a session that the person keeps away from AI services goes to no provider that leaves the Mac,
    /// and a yes for new sessions only does not cover a session that started before the yes.
    public func run<T: Decodable & Sendable>(_ type: T.Type = T.self, session folder: URL, startedAt: UTCStamp,
                                             provider: any AIProvider, request: AIRequest, consent: AIConsentGate = .none,
                                             validate: @Sendable (T) -> [String] = { _ in [] }) async throws -> T {
        if provider.leavesDevice {
            func refuse(_ failure: AIFailure, _ why: String) -> AIFailure {
                log(AICallLog(provider: provider.id, tool: request.tool, model: request.model, milliseconds: 0, outcome: .failed, detail: why))
                return failure
            }
            if SessionPrivacy.isMarked(folder: folder) { throw refuse(.kept, "kept from AI services") }
            guard let yes = consent.read(), yes.covers(provider), yes.covers(sessionStartedAt: startedAt) else {
                throw refuse(.noConsent(provider.destination), "no consent for this session")
            }
        }
        return try await run(type, provider: provider, request: request, consent: consent, validate: validate)
    }

    /// The most output tokens that a call asks for after an answer stopped at the limit.
    static let maxOutputTokensCap = 8_000

    /// One call with its retries. An answer that stopped at the limit of output tokens
    /// is asked again at once with twice the room, up to `maxOutputTokensCap`.
    private func call(_ provider: any AIProvider, _ request: AIRequest, consent: AIConsentGate,
                      started: Date) async throws -> AIResponse {
        var request = request
        var attempt = 0
        while true {
            attempt += 1
            try Task.checkCancellation()
            // No text leaves the Mac without the yes of the person, for this provider, as it is now.
            if provider.leavesDevice, consent.read()?.covers(provider) != true {
                log(AICallLog(provider: provider.id, tool: request.tool, model: request.model, milliseconds: 0, outcome: .failed,
                              detail: "no consent"))
                throw AIFailure.noConsent(provider.destination)
            }
            let begin = now()
            func ms() -> Int { Int(now().timeIntervalSince(begin) * 1000) }
            do {
                let response = try await provider.complete(request)
                log(AICallLog(provider: provider.id, tool: request.tool, model: response.model ?? request.model, milliseconds: ms(),
                              inputTokens: response.inputTokens, outputTokens: response.outputTokens, outcome: .ok))
                return response
            } catch AIFailure.truncated where request.maxOutputTokens < Self.maxOutputTokensCap {
                log(AICallLog(provider: provider.id, tool: request.tool, model: request.model, milliseconds: ms(), outcome: .retry,
                              detail: "the answer stopped at \(request.maxOutputTokens) tokens"))
                request.maxOutputTokens = min(Self.maxOutputTokensCap, request.maxOutputTokens * 2)
                attempt -= 1
            } catch let failure as AIFailure {
                // A provider that says how long to wait is believed, inside the cap and the budget.
                var wait = retry.delay(afterAttempt: attempt)
                if case .busy(_, let asked) = failure { wait = max(wait, min(asked, retry.cap)) }
                let inBudget = now().timeIntervalSince(started) + wait < retry.budget
                guard failure.isRetryable, attempt < retry.maxAttempts, inBudget else {
                    log(AICallLog(provider: provider.id, tool: request.tool, model: request.model, milliseconds: ms(), outcome: .failed,
                                  detail: Self.short(failure)))
                    throw failure
                }
                log(AICallLog(provider: provider.id, tool: request.tool, model: request.model, milliseconds: ms(), outcome: .retry,
                              detail: Self.short(failure)))
                await sleep(wait)
            }
        }
    }

    /// How many errors, and where the first one is. An error text can quote the answer,
    /// and the answer can quote the session, so the log line gets the place only.
    static func place(_ errors: [String]) -> String {
        let first = errors.first.map { String($0.prefix { $0 != ":" }.prefix(60)) } ?? ""
        return "\(errors.count) \(errors.count == 1 ? "error" : "errors"), first at \(first)"
    }

    private static func short(_ error: Error) -> String {
        String(String(describing: error).prefix(160))
    }
}

/// The JSON in the text of a model: the text itself, a fenced block, or the first object in it.
public enum AIText {
    public static func json(in text: String) -> JSONValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let v = JSONValue.parse(trimmed), v.isContainer { return v }
        if let open = trimmed.range(of: "```"), let close = trimmed.range(of: "```", options: .backwards), open.upperBound <= close.lowerBound {
            var inner = String(trimmed[open.upperBound..<close.lowerBound])
            if let newline = inner.firstIndex(of: "\n"), inner[..<newline].allSatisfy({ $0.isLetter }) { inner = String(inner[newline...]) }
            if let v = JSONValue.parse(inner.trimmingCharacters(in: .whitespacesAndNewlines)), v.isContainer { return v }
        }
        if let open = trimmed.firstIndex(of: "{"), let close = trimmed.lastIndex(of: "}"), open < close,
           let v = JSONValue.parse(String(trimmed[open...close])) {
            return v
        }
        return nil
    }
}

extension JSONValue {
    /// True for an object or an array.
    var isContainer: Bool {
        switch self {
        case .object, .array: return true
        default: return false
        }
    }
}
