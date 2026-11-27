import SwiftUI

@main
struct G2CaptionsApp: App {
    var body: some Scene {
        MenuBarExtra("G2 Captions", systemImage: "captions.bubble") {
            Button("終了") {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}
