import CaptionServer
import CaptionsCore
import Darwin
import Foundation
import Synchronization
import Testing

private let rightToken = "secret-token"
private let initialState = StatePayload(language: .ja, display: .translated, running: true, paused: false)

/// コールバックから受け取った値を並べて保つ
private final class Recorder<T: Sendable>: Sendable {
    private let values = Mutex<[T]>([])
    func append(_ v: T) { values.withLock { $0.append(v) } }
    var all: [T] { values.withLock { $0 } }

    /// 条件が満たされるまで待つ。`timeout`を過ぎたら false を返す
    func wait(timeout: TimeInterval, until condition: ([T]) -> Bool) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if condition(all) { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition(all)
    }
}

private struct Harness {
    let server: CaptionServer
    let port: UInt16
    let counts: Recorder<Int>
    let controls: Recorder<ClientMessage>
}

/// テスト専用のセッション。共有のセッションの同時接続の上限に当たらないようにする
private let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.httpMaximumConnectionsPerHost = 64
    return URLSession(configuration: config)
}()

private func makeServer(token: String = rightToken) async throws -> Harness {
    let server = CaptionServer(port: 0, token: { token })
    let counts = Recorder<Int>()
    let controls = Recorder<ClientMessage>()
    server.onAuthenticatedCountChanged = { counts.append($0) }
    server.onControl = { controls.append($0) }
    server.initialMessages = { [.state(initialState), .caption(.empty)] }
    try await server.start()
    let port = try #require(server.port)
    return Harness(server: server, port: port, counts: counts, controls: controls)
}

private func connect(host: String = "127.0.0.1", port: UInt16) -> URLSessionWebSocketTask {
    let task = session.webSocketTask(with: URL(string: "ws://\(host):\(port)")!)
    task.resume()
    return task
}

private func helloText(_ token: String) -> String {
    #"{"type":"hello","token":"\#(token)"}"#
}

private enum Outcome {
    case message(URLSessionWebSocketTask.Message)
    case failed
    case timedOut

    var isMessage: Bool {
        if case .message = self { true } else { false }
    }
}

/// 1件を受け取る。時間内に届かなければ timedOut を返す（受信を止めるために task を cancel する）
private func receive(_ task: URLSessionWebSocketTask, timeout: TimeInterval) async -> Outcome {
    await withTaskGroup(of: Outcome.self) { group in
        group.addTask {
            do { return .message(try await task.receive()) } catch { return .failed }
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(timeout))
            return .timedOut
        }
        let first = await group.next()!
        if case .timedOut = first { task.cancel(with: .goingAway, reason: nil) }
        group.cancelAll()
        return first
    }
}

/// ping を送って pong が返るかを確認する。接続が生きていれば true
///
/// URLSessionWebSocketTask は同じ接続の2回目以降の pong を受け取れないことがあるので、1本につき1回だけ使う
private func ping(_ task: URLSessionWebSocketTask, timeout: TimeInterval = 2) async -> Bool {
    let done = Mutex(false)
    return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
        let finish: @Sendable (Bool) -> Void = { ok in
            let first = done.withLock { d -> Bool in
                defer { d = true }
                return !d
            }
            if first { cont.resume(returning: ok) }
        }
        task.sendPing { error in finish(error == nil) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
    }
}

private func stateMessage(_ outcome: Outcome) -> Bool {
    guard case .message(.string(let s)) = outcome else { return false }
    return s.contains(#""type":"state""#)
}

/// 正しいトークンで認証し、最初の state と caption を読み終えた接続を返す
private func authenticated(_ h: Harness) async throws -> URLSessionWebSocketTask {
    let task = connect(port: h.port)
    try await task.send(.string(helloText(rightToken)))
    #expect(stateMessage(await receive(task, timeout: 2)))
    guard case .message = await receive(task, timeout: 2) else {
        Issue.record("caption が届かない")
        return task
    }
    return task
}

private func lanIPv4() -> String? {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return nil }
    defer { freeifaddrs(head) }
    var p: UnsafeMutablePointer<ifaddrs>? = first
    while let ifa = p {
        defer { p = ifa.pointee.ifa_next }
        let flags = Int32(ifa.pointee.ifa_flags)
        guard let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
            flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0
        else { continue }
        var sin = sockaddr_in()
        memcpy(&sin, addr, MemoryLayout<sockaddr_in>.size)
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
        let ip = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        if !ip.hasPrefix("169.254.") { return ip }
    }
    return nil
}

@Test func helloWithRightTokenGetsInitialState() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    let task = connect(port: h.port)
    defer { task.cancel() }
    try await task.send(.string(helloText(rightToken)))
    #expect(stateMessage(await receive(task, timeout: 2)))
    #expect(await h.counts.wait(timeout: 2) { $0 == [1] })
}

@Test func wrongTokenIsClosedWithoutData() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    let task = connect(port: h.port)
    defer { task.cancel() }
    try await task.send(.string(helloText("wrong-token")))
    h.server.broadcast(.state(initialState))
    guard case .failed = await receive(task, timeout: Tuning.helloTimeout + 1) else {
        Issue.record("違うトークンの接続が切られない")
        return
    }
    #expect(h.counts.all.isEmpty)
}

@Test func silentClientIsClosedAfterHelloTimeout() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    let task = connect(port: h.port)
    defer { task.cancel() }
    let started = ProcessInfo.processInfo.systemUptime
    guard case .failed = await receive(task, timeout: Tuning.helloTimeout + 1) else {
        Issue.record("hello を送らない接続が切られない")
        return
    }
    let elapsed = ProcessInfo.processInfo.systemUptime - started
    #expect(elapsed <= Tuning.helloTimeout + 0.5)
    #expect(elapsed >= Tuning.helloTimeout - 0.5)
}

@Test func fifthConnectionIsRejected() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    var tasks: [URLSessionWebSocketTask] = []
    defer { tasks.forEach { $0.cancel() } }
    for _ in 0..<Tuning.maxConnections {
        tasks.append(try await authenticated(h))
    }
    #expect(await h.counts.wait(timeout: 2) { $0.last == Tuning.maxConnections })
    let fifth = connect(port: h.port)
    tasks.append(fifth)
    try await fifth.send(.string(helloText(rightToken)))
    guard case .failed = await receive(fifth, timeout: Tuning.helloTimeout + 1) else {
        Issue.record("上限を超えた接続が切られない")
        return
    }
    #expect(h.counts.all.max() == Tuning.maxConnections)
    // 認証済みの接続は残っている
    h.server.broadcast(.caption(.empty))
    #expect(await receive(tasks[0], timeout: 2).isMessage)
}

@Test func controlMessagesAreDebounced() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    let task = try await authenticated(h)
    defer { task.cancel() }
    for paused in [false, true, false] {
        try await task.send(.string(#"{"type":"setPaused","paused":\#(paused)}"#))
    }
    #expect(await h.controls.wait(timeout: 2) { !$0.isEmpty })
    try await Task.sleep(for: .seconds(Tuning.controlDebounce + 0.3))
    #expect(h.controls.all == [.setPaused(false)])
}

@Test func controlDebounceIsPerKind() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    let task = try await authenticated(h)
    defer { task.cancel() }
    let messages = [
        #"{"type":"setSettings","language":"en","display":"original"}"#,
        #"{"type":"setPaused","paused":true}"#,
        #"{"type":"setSettings","language":"ja","display":"original"}"#,
        #"{"type":"setPaused","paused":false}"#,
        #"{"type":"setSettings","language":"en","display":"translated"}"#,
    ]
    for m in messages { try await task.send(.string(m)) }
    #expect(await h.controls.wait(timeout: 2) { $0.count >= 2 })
    try await Task.sleep(for: .seconds(Tuning.controlDebounce + 0.3))
    let received = h.controls.all
    #expect(received.count == 2)
    #expect(received.contains(.setSettings(language: .en, display: .translated)))
    #expect(received.contains(.setPaused(false)))
}

@Test func emptyExpectedTokenRejectsEveryone() async throws {
    let h = try await makeServer(token: "")
    defer { h.server.stop() }
    let task = connect(port: h.port)
    defer { task.cancel() }
    try await task.send(.string(helloText("")))
    guard case .failed = await receive(task, timeout: Tuning.helloTimeout + 1) else {
        Issue.record("空のトークンで認証が通る")
        return
    }
    #expect(h.counts.all.isEmpty)
}

@Test func disconnectDecrementsCount() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    let task = try await authenticated(h)
    #expect(await h.counts.wait(timeout: 2) { $0 == [1] })
    task.cancel(with: .goingAway, reason: nil)
    #expect(await h.counts.wait(timeout: 2) { $0 == [1, 0] })
}

@Test(.enabled(if: lanIPv4() != nil, "ループバック以外のIPv4アドレスがない"))
func notReachableFromLANAddress() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    let ip = try #require(lanIPv4())
    let task = connect(host: ip, port: h.port)
    defer { task.cancel() }
    #expect(await ping(task) == false)
    if case .message = await receive(task, timeout: 2) {
        Issue.record("LANのアドレスから届いてしまう")
    }
    #expect(h.counts.all.isEmpty)
}

@Test func oversizedMessageClosesConnection() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    let task = try await authenticated(h)
    defer { task.cancel() }
    try? await task.send(.string(String(repeating: "a", count: Tuning.maxMessageBytes + 1)))
    guard case .failed = await receive(task, timeout: Tuning.helloTimeout + 1) else {
        Issue.record("大きすぎるメッセージで切られない")
        return
    }
    #expect(await h.counts.wait(timeout: 2) { $0 == [1, 0] })
}

@Test func pendingConnectionsAreLimited() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    var tasks: [URLSessionWebSocketTask] = []
    defer { tasks.forEach { $0.cancel() } }
    for _ in 0..<Tuning.maxPendingConnections {
        let t = connect(port: h.port)
        tasks.append(t)
        #expect(await ping(t))
    }
    let extra = connect(port: h.port)
    tasks.append(extra)
    // hello の待ち時間より早く切られることで、上限による切断だと分かる
    guard case .failed = await receive(extra, timeout: Tuning.helloTimeout - 1) else {
        Issue.record("上限を超えた認証前の接続が切られない")
        return
    }
    // 先に張った接続は残っていて、hello で認証できる
    try await tasks[0].send(.string(helloText(rightToken)))
    #expect(stateMessage(await receive(tasks[0], timeout: 2)))
}

@Test func disconnectAllClosesAuthenticated() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    let task = try await authenticated(h)
    defer { task.cancel() }
    #expect(await h.counts.wait(timeout: 2) { $0 == [1] })
    h.server.disconnectAll()
    guard case .failed = await receive(task, timeout: Tuning.helloTimeout + 1) else {
        Issue.record("disconnectAll で切られない")
        return
    }
    #expect(await h.counts.wait(timeout: 2) { $0.last == 0 })
}

@Test func broadcastReachesAuthenticated() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    let task = try await authenticated(h)
    defer { task.cancel() }
    h.server.broadcast(.caption(CaptionPayload(final: [], partial: "x")))
    guard case .message(.string(let s)) = await receive(task, timeout: 2) else {
        Issue.record("broadcast が届かない")
        return
    }
    #expect(s.contains(#""type":"caption""#))
}


@Test func startFailsWhenPortIsInUse() async throws {
    let h = try await makeServer()
    defer { h.server.stop() }
    let second = CaptionServer(port: h.port, token: { rightToken })
    defer { second.stop() }
    await #expect(throws: (any Error).self) { try await second.start() }
    #expect(second.port == nil)
}

@Test func stoppedServerDoesNotStart() async throws {
    let server = CaptionServer(port: 0, token: { rightToken })
    server.stop()
    await #expect(throws: CancellationError.self) { try await server.start() }
    #expect(server.port == nil)
}

@Test func stopDuringStartKeepsServerStopped() async throws {
    for _ in 0..<20 {
        let server = CaptionServer(port: 0, token: { rightToken })
        let starting = Task { try await server.start() }
        server.stop()
        await #expect(throws: CancellationError.self) { try await starting.value }
        #expect(server.port == nil)
    }
}
