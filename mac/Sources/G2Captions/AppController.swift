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
    /// 翻訳の言語データを取得できなかったときの説明。
    @Published private(set) var translationError: String?
    /// 待ち受けに失敗している間の説明。作り直しに成功するまで消さない。
    @Published private(set) var serverError: String?

    static let restartDelay: Duration = .seconds(2)
    static let serverRetryDelay: Duration = .seconds(5)
    /// 文字起こしが続けてこの回数止まったら、自動の始め直しをやめる。
    static let maxConsecutiveRestarts = 5
    /// 始めてからこの時間続いたら、続けて止まった回数を0に戻す。
    static let stableRunDuration: Duration = .seconds(30)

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

    private var run: Run?
    private var runCounter = 0
    private var serverCounter = 0
    /// 文字起こしが続けて自分から止まった回数。
    private var consecutiveSessionEnds = 0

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
        if let serverError { return "エラー: \(serverError)" }
        if let lastError { return "エラー: \(lastError)" }
        if running { return "字幕を作成中" }
        if policy.paused { return "一時停止中" }
        return "待機中"
    }

    func toggleManualStop() {
        lastError = nil
        consecutiveSessionEnds = 0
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

    /// 言語データの取得の結果を受け取る。失敗していれば説明を出す。
    func translationPrepared(error: String?) async {
        translationError = error.map { "言語データを取得できませんでした（\($0)）" }
        await refreshTranslationStatus()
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

    /// サーバーを作り直して待ち受ける。失敗したら`serverRetryDelay`後に1回だけやり直す。
    private func startServer(isRetry: Bool = false) async {
        serverCounter += 1
        let attempt = serverCounter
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
            guard server === new else { return }
            serverError = nil
        } catch {
            guard server === new else { return }
            log.error("server could not start")
            serverError = "ポート\(settings.port)で待ち受けられません"
            guard !isRetry else { return }
            Task { [weak self] in
                try? await Task.sleep(for: Self.serverRetryDelay)
                // 間にポートが変わって作り直していれば、そちらに任せる。
                guard let self, self.serverCounter == attempt else { return }
                self.log.info("retrying server")
                await self.startServer(isRetry: true)
            }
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
            let actions = RunDecision.next(
                running: controller.run?.key, desired: RunKey(controller.settings),
                shouldRun: controller.policy.shouldRun)
            for action in actions {
                switch action {
                case .stop: await controller.stopRunning()
                case .start:
                    // `.stop`を待つ間に一時停止や切断が起きていたら始めない。
                    guard controller.policy.shouldRun, controller.run == nil else { return }
                    await controller.startRunning()
                }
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

    private func startRunning() async {
        runCounter += 1
        let id = runCounter
        let key = RunKey(settings)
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
        Task { [weak self] in
            try? await Task.sleep(for: Self.stableRunDuration)
            guard let self, self.run?.id == id else { return }
            self.consecutiveSessionEnds = 0
        }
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
    /// 続けて`maxConsecutiveRestarts`回止まったら始め直さず、`lastError`を残す。
    private func sessionEnded(_ error: Error?, runID: Int) {
        guard run?.id == runID else { return }
        consecutiveSessionEnds += 1
        lastError = error.map { "文字起こしが止まりました（\(Self.describe($0))）" } ?? "文字起こしが止まりました"
        enqueue { controller in
            guard controller.run?.id == runID else { return }
            await controller.stopRunning()
        }
        guard consecutiveSessionEnds < Self.maxConsecutiveRestarts else {
            lastError = "文字起こしが続けて止まったので始め直しをやめました"
            log.error("session ended \(self.consecutiveSessionEnds, privacy: .public) times in a row; not restarting")
            return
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
