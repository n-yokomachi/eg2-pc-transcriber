/// 字幕づくりを動かすかどうか。認証済みの接続があり、一時停止も手動の停止もしていないときだけ動かす。
public struct RunPolicy: Sendable, Equatable {
    public var connections: Int
    public var paused: Bool
    public var manualStop: Bool

    public init(connections: Int, paused: Bool, manualStop: Bool) {
        self.connections = connections
        self.paused = paused
        self.manualStop = manualStop
    }

    public var shouldRun: Bool { connections > 0 && !paused && !manualStop }
}

/// 変わったら字幕づくりを始め直す設定。
public struct RunKey: Sendable, Equatable {
    public let language: SourceLanguage
    public let display: DisplayMode
    public let captureTarget: CaptureTarget

    public init(language: SourceLanguage, display: DisplayMode, captureTarget: CaptureTarget) {
        self.language = language
        self.display = display
        self.captureTarget = captureTarget
    }

    public init(_ settings: AppSettings) {
        self.init(language: settings.language, display: settings.display, captureTarget: settings.captureTarget)
    }
}

public enum RunAction: Sendable, Equatable {
    case stop, start
}

public enum RunDecision {
    /// 今動いている設定（止まっていれば nil）と望む状態から、実行する操作を順に返す。
    public static func next(running: RunKey?, desired: RunKey, shouldRun: Bool) -> [RunAction] {
        var actions: [RunAction] = []
        if let running, !shouldRun || running != desired { actions.append(.stop) }
        if shouldRun, running != desired { actions.append(.start) }
        return actions
    }
}
