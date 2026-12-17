import Foundation

/// Settings > Notifications and Settings > Sounds.
///
/// A key that is absent takes its default, so old JSON stays valid.
public struct NoticeSettings: Codable, Sendable, Equatable {
    /// The switch of each kind, by `NoticeKind.rawValue`. A missing key means the default.
    public var kinds: [String: Bool]
    /// The main switch of the cues.
    public var sounds: Bool
    /// The volume of the cues, 0 to 1, as a part of the system volume.
    public var volume: Double
    /// The switch of each cue, by `Cue.rawValue`. A missing key means `CueSynth.onByDefault`.
    public var cues: [String: Bool]

    enum CodingKeys: String, CodingKey {
        case kinds, sounds, volume, cues
    }

    public init() {
        kinds = [:]
        sounds = true
        volume = 0.5
        cues = [:]
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NoticeSettings()
        let kinds = try c.decodeIfPresent([String: Bool].self, forKey: .kinds) ?? d.kinds
        let cues = try c.decodeIfPresent([String: Bool].self, forKey: .cues) ?? d.cues
        self.kinds = Self.snakeKeys(kinds)
        self.cues = Self.snakeKeys(cues)
        sounds = try c.decodeIfPresent(Bool.self, forKey: .sounds) ?? d.sounds
        let volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? d.volume
        self.volume = min(1, max(0, volume))
    }

    /// A banner or a toast of this kind is wanted. All kinds are on by default, but not "sync done".
    public func allows(_ kind: NoticeKind) -> Bool {
        kinds[kind.rawValue] ?? Self.onByDefault(kind)
    }

    /// The cue is wanted: the sounds are on and the switch of the cue is on.
    public func plays(_ cue: Cue) -> Bool {
        sounds && (cues[cue.rawValue] ?? CueSynth.onByDefault(cue))
    }

    public static func onByDefault(_ kind: NoticeKind) -> Bool {
        kind != .syncDone
    }

    /// The keys as snake_case. A decoder that converts keys from snake_case gives
    /// "recordingStarted" for "recording_started". This brings the raw value back.
    static func snakeKeys(_ values: [String: Bool]) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for (key, value) in values {
            var snake = ""
            for character in key {
                if character.isUppercase {
                    snake += "_" + character.lowercased()
                } else {
                    snake.append(character)
                }
            }
            out[snake] = value
        }
        return out
    }
}

/// How a notice reaches the person.
public enum NoticeDelivery: Sendable, Equatable {
    /// A banner of the system.
    case banner
    /// A toast in the window of the app, with the same words.
    case toast
    /// Nothing.
    case none
}

/// The rule of one banner for each event. The app keeps one gate.
public struct NoticeGate: Sendable {
    /// The gate remembers this many events. Then it forgets the oldest.
    public static let memory = 200

    private var seen: Set<String> = []
    private var order: [String] = []

    public init() {}

    /// One banner or toast for each event. A second notice with the same eventID gives `.none`.
    /// The window in front gets a toast, else a banner. A kind that the settings switch off gives `.none`.
    ///
    /// A notice with an empty eventID is an event with no name. The gate cannot tell
    /// two of them apart, so it lets each one through.
    public mutating func deliver(_ notice: Notice, settings: NoticeSettings, windowInFront: Bool) -> NoticeDelivery {
        guard settings.allows(notice.kind) else { return .none }
        let id = notice.eventID
        if !id.isEmpty {
            guard !seen.contains(id) else { return .none }
            seen.insert(id)
            order.append(id)
            if order.count > Self.memory {
                let oldest = order.removeFirst()
                seen.remove(oldest)
            }
        }
        return windowInFront ? .toast : .banner
    }
}
