import SwiftUI
import AppKit

@main
struct G2CaptionsApp: App {
    @StateObject private var controller = AppController()

    var body: some Scene {
        MenuBarExtra {
            MenuView(controller: controller)
        } label: {
            if let image = Self.menuBarImage() {
                Image(nsImage: image)
            } else {
                Image(systemName: "captions.bubble")
            }
        }
        Window("G2 Captions の設定", id: SettingsView.windowID) {
            SettingsView(controller: controller)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }

    /// 同梱のメニューバー用画像。`swift run` など同梱されない環境では nil。
    private static func menuBarImage() -> NSImage? {
        guard let image = Bundle.main.image(forResource: "MenuBarIcon") else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }
}
