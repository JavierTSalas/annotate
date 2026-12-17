import Foundation

/// The base URL of an OpenAI-compatible endpoint, as the person types it.
public enum AIEndpoint {
    /// An http or https URL with a host. Nil for anything else.
    public static func parse(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: t), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

extension AIProviderID {
    /// True when the provider needs a key of the person: OpenRouter, and an endpoint that is not this Mac.
    public var takesKey: Bool { self == .openRouter || self == .openAICompatible }

    /// The model when the person names none. Nil: the provider picks (Codex), or the person must name one.
    public var defaultModel: String? { self == .claudeCode ? "haiku" : nil }

    /// An example for the model field. It is a hint, not a preference.
    public var modelHint: String {
        switch self {
        case .claudeCode: return "haiku, sonnet or a full model name"
        case .codex: return "Empty: the default of Codex"
        case .openRouter: return "A model name from openrouter.ai/models"
        case .openAICompatible: return "The model name of the endpoint"
        }
    }

    /// One line under the name, in the picker. Each provider gets the same kind of line.
    public var summary: String {
        switch self {
        case .claudeCode: return "Your Claude Code sign-in, on this Mac"
        case .codex: return "Your Codex sign-in, on this Mac"
        case .openRouter: return "Many models, with your OpenRouter key"
        case .openAICompatible: return "Ollama, LM Studio or any endpoint with that API"
        }
    }

    /// The name of the Keychain item of the key.
    public var keychainAccount: String { "ai-key-\(rawValue)" }
}

/// What a change of the smart search setting did.
public enum SmartSearchChange: Equatable, Sendable {
    /// The setting changed.
    case applied
    /// Nothing changed: the choice sends text off this Mac and has no yes for this provider.
    /// The app shows the warning, and applies the choice only with the yes from its button.
    case askFirst(provider: AIProviderID, destination: String)
    /// Nothing changed: no provider is set up yet. The app opens the provider settings.
    case needsProvider
}

extension AnnotateSettings {
    /// The provider of the settings, or nil when none is picked or an endpoint is missing.
    /// - Parameter key: reads the key of the provider, for example from the Keychain. Only a call reads it.
    public func makeAIProvider(key: @escaping @Sendable () -> String? = { nil },
                               transport: any AITransport = URLSessionTransport(),
                               locate: (@Sendable (LocalAgent) -> URL?)? = nil) -> (any AIProvider)? {
        guard let id = aiProvider else { return nil }
        let model = aiModel ?? id.defaultModel
        switch id {
        case .claudeCode, .codex:
            let agent = id.agent!
            let find = locate.map { f in { @Sendable in f(agent) } }
            return LocalAgentProvider(agent, defaultModel: model, locate: find)
        case .openRouter:
            return OpenAICompatibleProvider.openRouter(model: model, key: key, transport: transport)
        case .openAICompatible:
            guard let url = aiEndpoint.flatMap(AIEndpoint.parse) else { return nil }
            return OpenAICompatibleProvider(.openAICompatible, baseURL: url, defaultModel: model, key: key, transport: transport)
        }
    }

    /// True when smart search sends the text of sessions off this Mac with these settings.
    public var smartSearchLeavesDevice: Bool {
        sessionInsightsModel == .provider && (makeAIProvider()?.leavesDevice ?? false)
    }

    /// True when smart search waits for a yes: the provider leaves this Mac and the yes does not cover it.
    public var smartSearchWaitsForYes: Bool {
        guard sessionInsightsModel == .provider, let p = makeAIProvider(), p.leavesDevice else { return false }
        return aiConsent?.covers(p) != true
    }

    /// The one way to change who writes for smart search. Every screen calls it: onboarding,
    /// the guide, Settings, the sidebar and the command line.
    ///
    /// - A choice that keeps the text on this Mac (`off`, `device`, or a provider on this Mac)
    ///   applies at once. `off` and `device` also take an old yes back.
    /// - A choice that sends text off this Mac applies only with a yes that covers its provider:
    ///   `consent`, or the yes that the settings hold. Else nothing changes and the answer is `askFirst`.
    @discardableResult
    public mutating func chooseSmartSearch(_ model: InsightsModel, consent: AIConsent? = nil) -> SmartSearchChange {
        switch model {
        case .off, .device:
            sessionInsightsModel = model
            aiConsent = nil
            return .applied
        case .provider:
            guard let id = aiProvider, let p = makeAIProvider() else { return .needsProvider }
            if p.leavesDevice {
                if let consent, consent.covers(p) {
                    aiConsent = consent
                } else if aiConsent?.covers(p) != true {
                    return .askFirst(provider: id, destination: p.destination)
                }
            }
            sessionInsightsModel = .provider
            return .applied
        }
    }

    /// Picks the provider, its model and its endpoint. This sends nothing. A yes for another
    /// provider or destination does not cover the new one, so smart search waits for a new yes.
    public mutating func setAIProvider(_ id: AIProviderID?, model: String? = nil, endpoint: String? = nil) {
        aiProvider = id
        aiModel = model.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) }
        aiEndpoint = endpoint.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) }
        if let yes = aiConsent, makeAIProvider().map({ yes.covers($0) }) != true { aiConsent = nil }
        if id == nil, sessionInsightsModel == .provider { sessionInsightsModel = .device }
    }
}

extension AnnotateSettings {
    /// The button of the onboarding step "Make it searchable".
    ///
    /// - nil keeps smart search on this Mac.
    /// - Claude Code or Codex turn on with that agent. The step shows the facts of the provider
    ///   (what goes, where, what never goes) next to the button, so `agreed` is that click: a yes
    ///   for new sessions only. Without it nothing changes.
    /// - OpenRouter and an endpoint need a key or a URL first: the provider is picked, smart search
    ///   stays on this Mac, and the answer is `needsProvider` (the app opens Settings after setup).
    @discardableResult
    public mutating func chooseInOnboarding(_ id: AIProviderID?, agreed: Bool, at: UTCStamp = .now()) -> SmartSearchChange {
        guard let id else { return chooseSmartSearch(.device) }
        if aiProvider != id { setAIProvider(id) }
        guard id.agent != nil, let p = makeAIProvider() else { return .needsProvider }
        let yes = agreed ? AIConsent(provider: p.id, destination: p.destination, scope: .newSessions, at: at) : nil
        return chooseSmartSearch(.provider, consent: yes)
    }
}
