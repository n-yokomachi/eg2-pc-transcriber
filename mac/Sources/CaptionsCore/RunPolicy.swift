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
