import AppKit
import CaptionsCore
import CaptionsEngines
import ServiceManagement
import SwiftUI
import Translation

/// 設定画面。開いている間だけDockにアイコンを出す。
struct SettingsView: View {
    static let windowID = "settings"

    @ObservedObject var controller: AppController

    @State private var apps: [AppEntry] = []
    @State private var portText = ""
    @State private var portInvalid = false
    @State private var serveStatus: TailscaleServe.Status?
    /// 外側の nil は確認中、内側の nil はTailscaleのホスト名を取得できなかったことを表す。
    @State private var tailscaleHost: String??
    @State private var translationConfig: TranslationSession.Configuration?

    var body: some View {
        Form {
            Section("字幕") {
                Picker(
                    "音声の言語",
                    selection: Binding(get: { controller.settings.language }, set: { controller.setLanguage($0) })
                ) {
                    ForEach(SourceLanguage.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker(
                    "表示",
                    selection: Binding(get: { controller.settings.display }, set: { controller.setDisplay($0) })
                ) {
                    ForEach(DisplayMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                HStack {
                    Picker("対象のアプリ", selection: captureSelection) {
                        Text("すべての音声").tag(AppEntry.allAudioTag)
                        ForEach(apps) { Text($0.label).tag($0.bundleID) }
                    }
                    Button("更新", action: refreshApps)
                }
            }

            Section("接続") {
                LabeledContent("接続先") {
                    switch tailscaleHost {
                    case .some(.some(let host)):
                        let url = "wss://\(host)"
                        HStack {
                            Text(url).textSelection(.enabled)
                            copyButton(url)
                        }
                    case .some(.none): Text("Tailscaleのホスト名を取得できません")
                    case .none: Text("確認中")
                    }
                }
                LabeledContent("トークン") {
                    HStack {
                        Text(controller.settings.token)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                        copyButton(controller.settings.token)
                        Button("作り直す") { controller.regenerateToken() }
                    }
                }
                LabeledContent("待ち受けのポート") {
                    HStack {
                        TextField("", text: $portText)
                            .frame(width: 80)
                            .onSubmit(applyPort)
                        Button("変更", action: applyPort)
                            .disabled(portText == String(controller.settings.port))
                        if portInvalid {
                            Text("1024〜65535で入力してください").foregroundStyle(.red)
                        }
                    }
                }
                LabeledContent("tailscale serve") {
                    switch serveStatus {
                    case .configured: Text("設定済み")
                    case .notConfigured: Text("未設定")
                    case .unknown: Text("確認できない")
                    case .none: Text("確認中")
                    }
                }
                if serveStatus == .notConfigured || serveStatus == .unknown {
                    let command = TailscaleServe.command(port: controller.settings.port)
                    HStack {
                        Text(command)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        copyButton(command)
                    }
                }
            }

            Section("翻訳の言語データ（英語から日本語）") {
                LabeledContent("状態") {
                    HStack {
                        Text(translationStatusLabel)
                        if controller.translationStatus == .supported {
                            Button("ダウンロード", action: requestDownload)
                        }
                    }
                }
                if let error = controller.translationError {
                    Text(error).foregroundStyle(.red)
                }
            }

            Section("起動") {
                Toggle(
                    "ログイン時に起動",
                    isOn: Binding(
                        get: { controller.loginItemStatus == .enabled },
                        set: { controller.setLaunchAtLogin($0) })
                )
                if controller.loginItemStatus == .requiresApproval {
                    Text("システム設定の「ログイン項目」で許可してください").foregroundStyle(.secondary)
                }
                if let error = controller.loginItemError {
                    Text(error).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .translationTask(translationConfig, action: Self.prepareTranslation { [controller] error in
            await controller.translationPrepared(error: error)
        })
        .task(id: controller.settings.port) {
            portText = String(controller.settings.port)
            portInvalid = false
            serveStatus = nil
            serveStatus = await TailscaleServe.status(port: controller.settings.port)
        }
        .task { await controller.refreshTranslationStatus() }
        .task { tailscaleHost = .some(await TailscaleHost.current()) }
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            refreshApps()
            controller.refreshLoginItem()
        }
        .onDisappear {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: - 対象のアプリ

    private var captureSelection: Binding<String> {
        Binding(
            get: {
                switch controller.settings.captureTarget {
                case .allAudio: AppEntry.allAudioTag
                case .app(let bundleID): bundleID
                }
            },
            set: { tag in
                controller.setCaptureTarget(tag == AppEntry.allAudioTag ? .allAudio : .app(bundleID: tag))
            })
    }

    /// 音声のクライアントと起動中の通常のアプリを合わせて名前で並べる。選んでいるアプリが起動していなければ残して印を付ける。
    private func refreshApps() {
        var byID: [String: String] = [:]
        for process in AudioProcesses.list() { byID[process.bundleID] = process.name }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, byID[id] == nil else { continue }
            byID[id] = app.localizedName ?? id
        }
        byID[Bundle.main.bundleIdentifier ?? ""] = nil
        var entries = byID.map { AppEntry(bundleID: $0.key, name: $0.value, running: true) }
        if case .app(let saved) = controller.settings.captureTarget, byID[saved] == nil {
            entries.append(AppEntry(bundleID: saved, name: saved, running: false))
        }
        apps = entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - 接続

    private func applyPort() {
        guard let port = Int(portText), controller.setPort(port) else {
            portInvalid = true
            return
        }
        portInvalid = false
    }

    private func copyButton(_ text: String) -> some View {
        Button("コピー") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    // MARK: - 翻訳の言語データ

    private var translationStatusLabel: String {
        switch controller.translationStatus {
        case .installed: "入っています"
        case .supported: "入っていません"
        case .unsupported: "この組み合わせは使えません"
        case .none: "確認中"
        @unknown default: "不明"
        }
    }

    /// `TranslationSession`は`Sendable`でないので、メインアクターの外で作ったクロージャーの中だけで使う。
    nonisolated private static func prepareTranslation(
        then done: @escaping @Sendable (String?) async -> Void
    ) -> (TranslationSession) async -> Void {
        { session in
            do {
                try await session.prepareTranslation()
                await done(nil)
            } catch {
                await done(error.localizedDescription)
            }
        }
    }

    private func requestDownload() {
        if translationConfig == nil {
            translationConfig = TranslationSession.Configuration(
                source: Locale.Language(identifier: "en"), target: Locale.Language(identifier: "ja"))
        } else {
            translationConfig?.invalidate()
        }
    }
}

private struct AppEntry: Identifiable {
    static let allAudioTag = ""

    let bundleID: String
    let name: String
    let running: Bool

    var id: String { bundleID }
    var label: String { running ? name : "\(name)（起動していません）" }
}
