import Foundation
import Security

public enum SourceLanguage: String, Codable, Sendable, CaseIterable {
    case ja, en

    public var locale: Locale {
        switch self {
        case .ja: Locale(identifier: "ja_JP")
        case .en: Locale(identifier: "en_US")
        }
    }
}

public enum DisplayMode: String, Codable, Sendable, CaseIterable {
    case translated, original
}

public enum CaptureTarget: Codable, Sendable, Equatable {
    case allAudio
    case app(bundleID: String)
}

public struct AppSettings: Codable, Sendable, Equatable {
    public var language: SourceLanguage
    public var display: DisplayMode
    public var captureTarget: CaptureTarget
    public var port: UInt16
    public var token: String
    public var launchAtLogin: Bool

    public init(
        language: SourceLanguage, display: DisplayMode, captureTarget: CaptureTarget,
        port: UInt16, token: String, launchAtLogin: Bool
    ) {
        self.language = language
        self.display = display
        self.captureTarget = captureTarget
        self.port = port
        self.token = token
        self.launchAtLogin = launchAtLogin
    }

    public static func makeDefault() -> AppSettings {
        AppSettings(
            language: .ja, display: .translated, captureTarget: .allAudio,
            port: Tuning.defaultPort, token: SettingsStore.makeToken(), launchAtLogin: false)
    }

    public var needsTranslation: Bool { language == .en && display == .translated }
}

public final class SettingsStore: @unchecked Sendable {
    static let key = "settings.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func load() -> AppSettings {
        if let data = defaults.data(forKey: Self.key),
            let s = try? JSONDecoder().decode(AppSettings.self, from: data)
        {
            return s
        }
        let s = AppSettings.makeDefault()
        save(s)
        return s
    }

    public func save(_ settings: AppSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.key)
    }

    public static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
