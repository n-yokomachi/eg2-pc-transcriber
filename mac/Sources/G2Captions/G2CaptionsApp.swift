import SwiftUI

@main
struct G2CaptionsApp: App {
    @StateObject private var controller = AppController()

    var body: some Scene {
        MenuBarExtra("G2 Captions", systemImage: "captions.bubble") {
            MenuView(controller: controller)
        }
        Window("G2 Captions の設定", id: SettingsView.windowID) {
            SettingsView(controller: controller)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}
