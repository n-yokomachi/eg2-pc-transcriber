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

private let jaKey = RunKey(language: .ja, display: .translated, captureTarget: .allAudio)
private let enKey = RunKey(language: .en, display: .translated, captureTarget: .allAudio)

@Test func startsWhenNotRunningAndShouldRun() {
    #expect(RunDecision.next(running: nil, desired: jaKey, shouldRun: true) == [.start])
}

@Test func keepsRunningWithSameKey() {
    #expect(RunDecision.next(running: jaKey, desired: jaKey, shouldRun: true) == [])
}

@Test func restartsWhenKeyChanges() {
    #expect(RunDecision.next(running: jaKey, desired: enKey, shouldRun: true) == [.stop, .start])
}

@Test func stopsWhenShouldNotRun() {
    #expect(RunDecision.next(running: jaKey, desired: jaKey, shouldRun: false) == [.stop])
}

@Test func staysStoppedWhenShouldNotRun() {
    #expect(RunDecision.next(running: nil, desired: jaKey, shouldRun: false) == [])
}
