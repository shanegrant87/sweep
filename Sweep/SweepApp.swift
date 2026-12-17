import Sparkle
import SwiftUI

@main
struct SweepApp: App {
    /// Checks GitHub releases for new versions. The feed URL and signing key
    /// live in Info.plist (SUFeedURL, SUPublicEDKey).
    private let updater = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    var body: some Scene {
        Window("Sweep", id: "main") {
            RootView()
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 680, height: 720)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater.updater)
            }
        }
    }
}

private struct CheckForUpdatesButton: View {
    @ObservedObject private var model: CheckForUpdatesModel
    private let updater: SPUUpdater

    init(updater: SPUUpdater) {
        self.updater = updater
        model = CheckForUpdatesModel(updater: updater)
    }

    var body: some View {
        Button("Check for Updates…", action: updater.checkForUpdates)
            .disabled(!model.canCheckForUpdates)
    }
}

private final class CheckForUpdatesModel: ObservableObject {
    @Published var canCheckForUpdates = false

    init(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }
}

enum AppTab: String, CaseIterable {
    case clean = "Clean"
    case health = "Health"
}

/// Shows the one-step permission screen first, then the Clean and Health tabs.
/// Nothing scans until the permission screen is done, so no pop-ups appear early.
struct RootView: View {
    @AppStorage("didFinishPermissionScreen") private var didFinishPermissions = false
    @State private var tab: AppTab = .clean

    var body: some View {
        if didFinishPermissions || Access.hasFullDiskAccess() {
            ZStack {
                // Both stay alive so switching tabs doesn't rescan.
                ContentView()
                    .opacity(tab == .clean ? 1 : 0)
                    .allowsHitTesting(tab == .clean)
                    .accessibilityHidden(tab != .clean)
                HealthView()
                    .opacity(tab == .health ? 1 : 0)
                    .allowsHitTesting(tab == .health)
                    .accessibilityHidden(tab != .health)
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $tab) {
                        ForEach(AppTab.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 180)
                }
            }
        } else {
            PermissionView { didFinishPermissions = true }
        }
    }
}
