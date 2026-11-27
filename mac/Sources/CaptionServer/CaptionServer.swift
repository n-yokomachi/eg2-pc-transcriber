import CaptionsCore
import Foundation
import Network
import Synchronization
import os

/// スマホのアプリとつなぐ WebSocket サーバー。127.0.0.1 だけで待ち受ける
///
/// 接続の状態は `queue` の上だけで読み書きする。コールバックはこの `queue` から呼ぶ
public final class CaptionServer: @unchecked Sendable {
    private struct Callbacks {
        var onAuthenticatedCountChanged: (@Sendable (Int) -> Void)?
        var onControl: (@Sendable (ClientMessage) -> Void)?
        var initialMessages: (@Sendable () -> [ServerMessage])?
    }

    private enum ControlKind { case settings, paused }

    private let requestedPort: UInt16
    private let token: @Sendable () -> String
    private let queue = DispatchQueue(label: "com.yokomachi.g2captions.server")
    private let logger = Logger(subsystem: "com.yokomachi.g2captions", category: "server")
    private let callbacks = Mutex(Callbacks())
    private let listeningPort = Mutex<UInt16?>(nil)
    /// `stop()`で立てる。立ったあとは`start()`の待ち受けを始めない
    private let stopped = Mutex(false)

    // ここから下は queue の上だけで触る
    private var listener: NWListener?
    private var startContinuation: CheckedContinuation<Void, Error>?
    private var pending: [ObjectIdentifier: NWConnection] = [:]
    private var authenticated: [ObjectIdentifier: NWConnection] = [:]
    private var helloTimers: [ObjectIdentifier: DispatchWorkItem] = [:]
    private var controlTimers: [ControlKind: DispatchWorkItem] = [:]

    public init(port: UInt16, token: @escaping @Sendable () -> String) {
        self.requestedPort = port
        self.token = token
    }

    public var onAuthenticatedCountChanged: (@Sendable (Int) -> Void)? {
        get { callbacks.withLock { $0.onAuthenticatedCountChanged } }
        set { callbacks.withLock { $0.onAuthenticatedCountChanged = newValue } }
    }

    public var onControl: (@Sendable (ClientMessage) -> Void)? {
        get { callbacks.withLock { $0.onControl } }
        set { callbacks.withLock { $0.onControl = newValue } }
    }

    public var initialMessages: (@Sendable () -> [ServerMessage])? {
        get { callbacks.withLock { $0.initialMessages } }
        set { callbacks.withLock { $0.initialMessages = newValue } }
    }

    /// 実際に待ち受けているポート。待ち受けていなければ nil
    public var port: UInt16? { listeningPort.withLock { $0 } }

    // MARK: - 待ち受け

    /// 待ち受けを始める。`stop()`のあとは、`stop()`が`start()`より先でも後でも CancellationError で終わる
    public func start() async throws {
        guard !stopped.withLock({ $0 }) else { throw CancellationError() }
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = Tuning.maxMessageBytes
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        parameters.requiredLocalEndpoint = .hostPort(
            host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        let listener = try NWListener(using: parameters)

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                // stop() がこのブロックより先に走っていたら待ち受けを始めない
                guard !stopped.withLock({ $0 }) else {
                    cont.resume(throwing: CancellationError())
                    return
                }
                self.listener?.cancel()
                self.listener = listener
                startContinuation?.resume(throwing: CancellationError())
                startContinuation = cont
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    guard let self, let listener else { return }
                    self.listenerStateChanged(listener, state)
                }
                listener.newConnectionHandler = { [weak self] connection in
                    self?.accept(connection)
                }
                listener.start(queue: queue)
            }
        }
    }

    /// 待ち受けと全接続を同期的に止める。止めたサーバーは再び開始しない。
    /// サーバーのキューの上で同期するので、コールバックの中から stop を呼ばない
    public func stop() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {
            stopped.withLock { $0 = true }
            listener?.cancel()
            listener = nil
            listeningPort.withLock { $0 = nil }
            startContinuation?.resume(throwing: CancellationError())
            startContinuation = nil
            controlTimers.values.forEach { $0.cancel() }
            controlTimers.removeAll()
            closeAll()
        }
    }

    private func listenerStateChanged(_ listener: NWListener, _ state: NWListener.State) {
        guard listener === self.listener else { return }
        switch state {
        case .ready:
            listeningPort.withLock { $0 = listener.port?.rawValue }
            logger.info("listening on 127.0.0.1:\(listener.port?.rawValue ?? 0, privacy: .public)")
            startContinuation?.resume()
            startContinuation = nil
        case .failed(let error):
            logger.error("listener failed: \(error.localizedDescription, privacy: .public)")
            listener.cancel()
            self.listener = nil
            listeningPort.withLock { $0 = nil }
            startContinuation?.resume(throwing: error)
            startContinuation = nil
        case .cancelled:
            startContinuation?.resume(throwing: CancellationError())
            startContinuation = nil
        default:
            break
        }
    }

    // MARK: - 接続

    public func disconnectAll() {
        queue.async { [self] in closeAll() }
    }

    public func broadcast(_ m: ServerMessage) {
        let data = m.encoded()
        queue.async { [self] in
            for connection in authenticated.values { send(data, on: connection) }
        }
    }

    private func accept(_ connection: NWConnection) {
        guard listener != nil else {
            connection.cancel()
            return
        }
        guard pending.count < Tuning.maxPendingConnections else {
            logger.info("rejected: too many pending connections")
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        pending[id] = connection
        logger.info("connection opened (pending \(self.pending.count, privacy: .public))")

        let timer = DispatchWorkItem { [weak self, weak connection] in
            guard let self, let connection, self.pending[id] != nil else { return }
            self.logger.info("closed: hello timeout")
            self.close(connection)
        }
        helloTimers[id] = timer
        queue.asyncAfter(deadline: .now() + Tuning.helloTimeout, execute: timer)

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                self.receive(on: connection)
            case .failed, .cancelled:
                self.forget(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] content, context, _, error in
            guard let self, let connection else { return }
            // 帳簿から外したあとに残っていた受信は捨てる
            guard self.isTracked(connection) else {
                connection.cancel()
                return
            }
            guard error == nil else {
                self.close(connection)
                return
            }
            let metadata =
                context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .text:
                guard let content, self.handle(content, from: connection) else {
                    self.close(connection)
                    return
                }
            case .ping, .pong:
                break
            default:
                self.close(connection)
                return
            }
            self.receive(on: connection)
        }
    }

    /// 受け取ったテキストを処理する。接続を切るべきなら false を返す
    private func handle(_ data: Data, from connection: NWConnection) -> Bool {
        guard data.count <= Tuning.maxMessageBytes, let message = ClientMessage.decode(data) else {
            logger.info("closed: invalid message")
            return false
        }
        let id = ObjectIdentifier(connection)
        if pending[id] != nil {
            guard case .hello(let given) = message, Self.tokensMatch(given, token()) else {
                logger.info("closed: authentication failed")
                return false
            }
            guard authenticated.count < Tuning.maxConnections else {
                logger.info("closed: too many connections")
                return false
            }
            pending[id] = nil
            helloTimers.removeValue(forKey: id)?.cancel()
            authenticated[id] = connection
            logger.info("authenticated (\(self.authenticated.count, privacy: .public))")
            notifyCount()
            for m in initialMessages?() ?? [] { send(m.encoded(), on: connection) }
            return true
        }
        guard authenticated[id] != nil else { return false }
        switch message {
        case .hello:
            return false
        case .setSettings:
            debounce(message, kind: .settings)
        case .setPaused:
            debounce(message, kind: .paused)
        }
        return true
    }

    private func debounce(_ message: ClientMessage, kind: ControlKind) {
        controlTimers[kind]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.controlTimers[kind] = nil
            self.onControl?(message)
        }
        controlTimers[kind] = work
        queue.asyncAfter(deadline: .now() + Tuning.controlDebounce, execute: work)
    }

    private func send(_ data: Data, on connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        connection.send(
            content: data, contentContext: context, isComplete: true,
            completion: .contentProcessed { [weak self, weak connection] error in
                guard error != nil, let self, let connection else { return }
                self.close(connection)
            })
    }

    private func closeAll() {
        for connection in Array(pending.values) + Array(authenticated.values) { close(connection) }
    }

    /// 接続を帳簿から外してから切る
    private func close(_ connection: NWConnection) {
        forget(connection)
        connection.cancel()
    }

    private func forget(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        helloTimers.removeValue(forKey: id)?.cancel()
        if pending.removeValue(forKey: id) != nil {
            logger.info("connection closed (pending)")
        }
        if authenticated.removeValue(forKey: id) != nil {
            logger.info("connection closed (authenticated \(self.authenticated.count, privacy: .public))")
            notifyCount()
        }
    }

    private func isTracked(_ connection: NWConnection) -> Bool {
        let id = ObjectIdentifier(connection)
        return pending[id] != nil || authenticated[id] != nil
    }

    private func notifyCount() {
        onAuthenticatedCountChanged?(authenticated.count)
    }

    /// 長さと全バイトを最後まで比べる。途中で打ち切らないので一致した位置が時間から漏れない。期待するトークンが空なら常に一致しない
    static func tokensMatch(_ given: String, _ expected: String) -> Bool {
        let x = Array(given.utf8)
        let y = Array(expected.utf8)
        guard !y.isEmpty else { return false }
        var diff: UInt8 = x.count == y.count ? 0 : 1
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0
            let q = i < y.count ? y[i] : 0
            diff |= p ^ q
        }
        return diff == 0
    }
}
