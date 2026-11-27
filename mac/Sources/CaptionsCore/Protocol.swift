import Foundation

public struct CaptionPayload: Codable, Sendable, Equatable {
    public var final: [String]
    public var partial: String

    public init(final: [String], partial: String) {
        self.final = final
        self.partial = partial
    }

    public static let empty = CaptionPayload(final: [], partial: "")
}

public struct StatePayload: Codable, Sendable, Equatable {
    public var language: SourceLanguage
    public var display: DisplayMode
    public var running: Bool
    public var paused: Bool

    public init(language: SourceLanguage, display: DisplayMode, running: Bool, paused: Bool) {
        self.language = language
        self.display = display
        self.running = running
        self.paused = paused
    }
}

public enum ServerMessage: Sendable, Equatable {
    case state(StatePayload)
    case caption(CaptionPayload)

    private struct Tagged<P: Encodable>: Encodable {
        let type: String
        let payload: P

        func encode(to encoder: Encoder) throws {
            try payload.encode(to: encoder)
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(type, forKey: Key(stringValue: "type")!)
        }

        struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
    }

    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data: Data?
        switch self {
        case .state(let p): data = try? encoder.encode(Tagged(type: "state", payload: p))
        case .caption(let p): data = try? encoder.encode(Tagged(type: "caption", payload: p))
        }
        return data ?? Data()
    }
}

public enum ClientMessage: Sendable, Equatable {
    case hello(token: String)
    case setSettings(language: SourceLanguage, display: DisplayMode)
    case setPaused(Bool)

    public static func decode(_ data: Data) -> ClientMessage? {
        guard data.count <= Tuning.maxMessageBytes,
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = obj["type"] as? String
        else { return nil }
        let keys = Set(obj.keys)
        switch type {
        case "hello":
            guard keys == ["type", "token"], let token = obj["token"] as? String else { return nil }
            return .hello(token: token)
        case "setSettings":
            guard keys == ["type", "language", "display"],
                let l = obj["language"] as? String, let language = SourceLanguage(rawValue: l),
                let d = obj["display"] as? String, let display = DisplayMode(rawValue: d)
            else { return nil }
            return .setSettings(language: language, display: display)
        case "setPaused":
            guard keys == ["type", "paused"], let paused = obj["paused"] as? Bool else { return nil }
            return .setPaused(paused)
        default:
            return nil
        }
    }
}
