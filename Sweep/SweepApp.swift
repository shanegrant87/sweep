import AppKit
import Sparkle
import SwiftUI

@main
struct SweepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// Checks GitHub releases for new versions. The feed URL and signing key
    /// live in Info.plist (SUFeedURL, SUPublicEDKey).
    private let updater = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    @State private var appState = AppState()

    init() {
        Task.detached(priority: .background) { Spotlight.registerSelf() }
    }

    var body: some Scene {
        Window("Sweep", id: "main") {
            RootView()
                .environment(appState)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 680, height: 720)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater.updater)
                Button("Full Disk Access…") { appState.reviewPermissions() }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Only one Sweep should run at a time: two copies could scan and clean
    /// the same files at once. If another copy is already open, bring it to
    /// the front and quit this one before it shows a window.
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != me && !$0.isTerminated }
        guard let existing = others.first else { return }
        existing.activate()
        exit(0)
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

/// App-wide state shared by the menu bar and the window.
@MainActor
@Observable
final class AppState {
    /// Brings the permission screen back, for someone who skipped it.
    var showPermissions = false

    /// If access is already on, there's nothing to set up, so open the
    /// Settings page where it can be checked or turned off. Otherwise show
    /// the permission screen with its steps again.
    func reviewPermissions() {
        if Access.hasFullDiskAccess() {
            Access.openFullDiskAccessSettings()
        } else {
            showPermissions = true
        }
    }
}

enum AppTab: String, CaseIterable {
    case clean = "Clean"
    case health = "Health"
}

/// Checks for Full Disk Access on every launch. If it's off, even after being
/// turned on before (an update can need it again), the permission screen comes
/// back. "Continue with limited access" only lasts until Sweep quits.
/// Nothing scans until this screen is done, so no pop-ups appear early.
struct RootView: View {
    @Environment(AppState.self) private var appState
    @State private var hasAccess = Access.hasFullDiskAccess()
    @State private var continuedLimited = false
    @State private var tab: AppTab = .clean
    // The models live here, so switching tabs keeps results without keeping
    // the hidden tab on screen, where the Tab key could still reach it.
    @State private var cleanModel = SweepModel()
    @State private var healthModel = HealthModel()

    var body: some View {
        if (hasAccess || continuedLimited) && !appState.showPermissions {
            Group {
                switch tab {
                case .clean: ContentView(model: cleanModel)
                case .health: HealthView(model: healthModel)
                }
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
            PermissionView(
                onGranted: {
                    hasAccess = true
                    appState.showPermissions = false
                },
                onContinueLimited: {
                    continuedLimited = true
                    appState.showPermissions = false
                }
            )
        }
    }
}
