import SwiftUI

@main
struct SweepApp: App {
    var body: some Scene {
        Window("Sweep", id: "main") {
            ContentView()
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 600, height: 540)
    }
}
