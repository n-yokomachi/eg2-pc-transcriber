import CaptionsCore
import SwiftUI

/// メニューバーのメニュー。
struct MenuView: View {
    @ObservedObject var controller: AppController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(controller.statusLine)
        Divider()
        Button(controller.policy.manualStop ? "開始" : "停止") {
            controller.toggleManualStop()
        }
        Button(controller.policy.paused ? "再開" : "一時停止") {
            controller.togglePaused()
        }
        Divider()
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
        Divider()
        Button("設定…") {
            NSApp.setActivationPolicy(.regular)
            openWindow(id: SettingsView.windowID)
            NSApp.activate()
        }
        .keyboardShortcut(",")
        Button("終了") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

extension SourceLanguage {
    var label: String {
        switch self {
        case .ja: "日本語"
        case .en: "英語"
        }
    }
}

extension DisplayMode {
    var label: String {
        switch self {
        case .translated: "訳文"
        case .original: "原文"
        }
    }
}
