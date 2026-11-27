import AppKit
import CaptionServer
import CaptionsCore
import CaptionsEngines
import Combine
import Foundation
import ServiceManagement
import Synchronization
import Translation
import os

/// サーバーのキューから同期で読む値。`@MainActor`の値を直接読まないように、ここに写しておく。
final class ServerSnapshot: Sendable {
    private struct Values {
        var token: String
        var state: StatePayload
        var caption: CaptionPayload
    }

    private let values: Mutex<Values>

    init(token: String, state: StatePayload) {
        values = Mutex(Values(token: token, state: state, caption: .empty))
    }

    var token: String {
        get { values.withLock { $0.token } }
        set { values.withLock { $0.token = newValue } }
    }

    var state: StatePayload {
        get { values.withLock { $0.state } }
        set { values.withLock { $0.state = newValue } }
    }

    var caption: CaptionPayload {
        get { values.withLock { $0.caption } }
        set { values.withLock { $0.caption = newValue } }
    }

    var initialMessages: [ServerMessage] {
        values.withLock { [.state($0.state), .caption($0.caption)] }
    }
}

/// 字幕を送る先のサーバー。ポートを変えるとサーバーを作り直すので、パイプラインからはここを通して送る。
final class ServerHolder: Sendable {
    private let current = Mutex<CaptionServer?>(nil)

    var server: CaptionServer? {
        get { current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }
}

/// 設定、サーバー、音声の取得、字幕のパイプラインをつなぐ。
@MainActor
final class AppController: ObservableObject {
    @Published private(set) var settings: AppSettings
    @Published private(set) var policy = RunPolicy(connections: 0, paused: false, manualStop: false)
    @Published private(set) var lastError: String?
    /// 音声の取得とパイプラインが動いているか。
    @Published private(set) var running = false
    @Published private(set) var loginItemStatus: SMAppService.Status = .notRegistered
    @Published private(set) var loginItemError: String?
    /// 英語から日本語への翻訳の言語データの有無。確認前は nil。
    @Published private(set) var translationStatus: LanguageAvailability.Status?

    static let restartDelay: Duration = .seconds(2)

    private let store = SettingsStore(defaults: .standard)
    private let snapshot: ServerSnapshot
    private let holder = ServerHolder()
    private let log = Logger(subsystem: "com.yokomachi.g2captions", category: "app")

    private var server: CaptionServer?
    /// 開始と停止は前の処理が終わってから順に実行する。
    private var transition: Task<Void, Never>?

    // 動いている間だけ持つ。
    private struct Run {
        let id: Int
        let key: RunKey
        let capture: SystemAudioCapture
        let pipeline: CaptionPipeline
        let audioTask: Task<Void, Never>
        let tickTask: Task<Void, Never>
        let activity: NSObjectProtocol
    }

    /// 変わったら始め直す設定。
    private struct RunKey: Equatable {
        let language: SourceLanguage
        let display: DisplayMode
        let captureTarget: CaptureTarget
    }

    private var run: Run?
    private var runCounter = 0

    init() {
        let loaded = store.load()
        settings = loaded
        snapshot = ServerSnapshot(
            token: loaded.token,
            state: StatePayload(language: loaded.language, display: loaded.display, running: false, paused: false))
        refreshLoginItem()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutDown() }
        }
        Task { await startServer() }
    }

    // MARK: - メニューと設定画面からの操作

    var statusLine: String {
        if let lastError { return "エラー: \(lastError)" }
        if running { return "字幕を作成中" }
        if policy.paused { return "一時停止中" }
        return "待機中"
    }

    func toggleManualStop() {
        lastError = nil
        policy.manualStop.toggle()
        log.info("manual stop \(self.policy.manualStop, privacy: .public)")
        policyChanged()
    }

    func togglePaused() {
        setPaused(!policy.paused)
    }

    func setLanguage(_ language: SourceLanguage) {
        update { $0.language = language }
    }

    func setDisplay(_ display: DisplayMode) {
        update { $0.display = display }
    }

    func setCaptureTarget(_ target: CaptureTarget) {
        update { $0.captureTarget = target }
    }

    /// 1024〜65535のポートだけを受け付ける。受け付けたら true を返す。
    @discardableResult
    func setPort(_ port: Int) -> Bool {
        guard (1024...65535).contains(port) else { return false }
        update { $0.port = UInt16(port) }
        return true
    }

    func regenerateToken() {
        update { $0.token = SettingsStore.makeToken() }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        loginItemError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginItemError = "ログイン時の起動を変更できません（\(error.localizedDescription)）"
        }
        refreshLoginItem()
    }

    func refreshTranslationStatus() async {
        translationStatus = await TranslationReadiness.status(source: .en)
    }

    func refreshLoginItem() {
        loginItemStatus = SMAppService.mainApp.status
        let enabled = loginItemStatus == .enabled
        if settings.launchAtLogin != enabled {
            update { $0.launchAtLogin = enabled }
        }
    }

    // MARK: - 状態の変化

    private func setPaused(_ paused: Bool) {
        guard policy.paused != paused else { return }
        policy.paused = paused
        log.info("paused \(paused, privacy: .public)")
        policyChanged()
    }

    private func update(_ mutate: (inout AppSettings) -> Void) {
        var new = settings
        mutate(&new)
        guard new != settings else { return }
        let old = settings
        settings = new
        store.save(new)
        if new.token != old.token {
            snapshot.token = new.token
            server?.disconnectAll()
            log.info("token regenerated")
        }
        if new.port != old.port {
            log.info("port changed to \(new.port, privacy: .public)")
            Task { await startServer() }
        }
        publishState()
        reconcile()
    }

    private func policyChanged() {
        publishState()
        reconcile()
    }

    /// 最新の`state`をスナップショットに書き、変わっていればすべての接続に送る。
    private func publishState() {
        let state = StatePayload(
            language: settings.language, display: settings.display, running: running, paused: policy.paused)
        guard state != snapshot.state else { return }
        snapshot.state = state
        server?.broadcast(.state(state))
    }

    // MARK: - サーバー

    private func startServer() async {
        if let old = server {
            old.stop()
            server = nil
            holder.server = nil
            policy.connections = 0
            policyChanged()
        }
        let new = CaptionServer(port: settings.port) { [snapshot] in snapshot.token }
        new.initialMessages = { [snapshot] in snapshot.initialMessages }
        new.onAuthenticatedCountChanged = { [weak self, weak new] count in
            Task { @MainActor in
                guard let self, let new, self.server === new else { return }
                self.policy.connections = count
                self.policyChanged()
            }
        }
        new.onControl = { [weak self, weak new] message in
            Task { @MainActor in
                guard let self, let new, self.server === new else { return }
                self.handle(message)
            }
        }
        server = new
        holder.server = new
        do {
            try await new.start()
            if lastError?.hasPrefix("ポート") == true { lastError = nil }
        } catch {
            guard server === new else { return }
            log.error("server could not start")
            lastError = "ポート\(settings.port)で待ち受けられません"
        }
    }

    private func handle(_ message: ClientMessage) {
        switch message {
        case .hello:
            break
        case .setSettings(let language, let display):
            update {
                $0.language = language
                $0.display = display
            }
        case .setPaused(let paused):
            setPaused(paused)
        }
    }

    // MARK: - 開始と停止

    /// 望む状態と今の状態を比べ、必要なら止めるか始める。前の処理が終わってから実行する。
    private func reconcile() {
        enqueue { controller in
            let key = controller.currentKey
            if let run = controller.run, !controller.policy.shouldRun || run.key != key {
                await controller.stopRunning()
            }
            if controller.policy.shouldRun, controller.run == nil {
                await controller.startRunning()
            }
        }
    }

    private func enqueue(_ work: @escaping @MainActor (AppController) async -> Void) {
        let previous = transition
        transition = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await work(self)
        }
    }

    private var currentKey: RunKey {
        RunKey(language: settings.language, display: settings.display, captureTarget: settings.captureTarget)
    }

    private func startRunning() async {
        runCounter += 1
        let id = runCounter
        let key = currentKey
        let settings = self.settings
        let capture = SystemAudioCapture(target: settings.captureTarget)
        let pipeline = CaptionPipeline(
            transcriber: AppleTranscriber(), translators: AppleTranslatorFactory(),
            emit: { [snapshot, holder] payload in
                snapshot.caption = payload
                holder.server?.broadcast(.caption(payload))
            },
            onSessionEnded: { [weak self] error in
                Task { @MainActor in self?.sessionEnded(error, runID: id) }
            })

        do {
            try await pipeline.start(settings: settings)
        } catch {
            log.error("pipeline could not start")
            lastError = "文字起こしを始められません（\(Self.describe(error))）"
            return
        }
        let stream: AsyncStream<SystemAudioCapture.Item>
        do {
            stream = try capture.start()
        } catch {
            log.error("capture could not start")
            await pipeline.stop()
            lastError = "音声を取得できません（\(Self.describe(error))）"
            return
        }

        let audioTask = Task.detached {
            for await item in stream {
                await pipeline.audio(item.chunk, at: item.at)
            }
        }
        let tickTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Tuning.emitInterval / 2))
                guard !Task.isCancelled else { break }
                await pipeline.tick(now: ProcessInfo.processInfo.systemUptime)
            }
        }
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "字幕を作成中")
        run = Run(
            id: id, key: key, capture: capture, pipeline: pipeline,
            audioTask: audioTask, tickTask: tickTask, activity: activity)
        lastError = nil
        running = true
        log.info("running")
        publishState()
    }

    private func stopRunning() async {
        guard let run else { return }
        self.run = nil
        run.tickTask.cancel()
        run.capture.stop()
        await run.pipeline.stop()
        await run.audioTask.value
        ProcessInfo.processInfo.endActivity(run.activity)
        running = false
        log.info("stopped")
        publishState()
    }

    /// 文字起こしが自分から終わったら止め、まだ動かすべきなら少し待って1回だけ始め直す。
    private func sessionEnded(_ error: Error?, runID: Int) {
        guard run?.id == runID else { return }
        lastError = error.map { "文字起こしが止まりました（\(Self.describe($0))）" } ?? "文字起こしが止まりました"
        enqueue { controller in
            guard controller.run?.id == runID else { return }
            await controller.stopRunning()
        }
        Task { [weak self] in
            try? await Task.sleep(for: Self.restartDelay)
            guard let self, self.policy.shouldRun, self.run == nil else { return }
            self.log.info("restarting after session ended")
            self.reconcile()
        }
    }

    private func shutDown() {
        if let run {
            run.tickTask.cancel()
            run.capture.stop()
            ProcessInfo.processInfo.endActivity(run.activity)
        }
        server?.stop()
    }

    private static func describe(_ error: Error) -> String {
        String(describing: error)
    }
}
