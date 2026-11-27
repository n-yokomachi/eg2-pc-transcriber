import Testing

@testable import CaptionsCore

@Test func runsOnlyWithConnectionAndNotPaused() {
    var p = RunPolicy(connections: 0, paused: false, manualStop: false)
    #expect(!p.shouldRun)
    p.connections = 1
    #expect(p.shouldRun)
    p.paused = true
    #expect(!p.shouldRun)
    p.connections = 2
    #expect(!p.shouldRun)  // 一時停止中は接続が増えても始めない
    p.paused = false
    p.connections = 0
    #expect(!p.shouldRun)  // 最後の接続が切れたら止める
    p.connections = 1
    p.manualStop = true
    #expect(!p.shouldRun)
}
