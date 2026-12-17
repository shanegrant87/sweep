import AppKit
import Foundation

/// Full Disk Access covers every protected folder at once, so asking for it
/// up front replaces the separate Desktop, Documents, Downloads, and other
/// app data pop-ups macOS would otherwise show one by one.
enum Access {
    /// The privacy database is only readable with Full Disk Access, and
    /// trying to read it never shows a pop-up.
    static func hasFullDiskAccess() -> Bool {
        let probe = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/com.apple.TCC/TCC.db")
        guard let handle = try? FileHandle(forReadingFrom: probe) else { return false }
        try? handle.close()
        return true
    }

    @MainActor
    static func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(SettingsPane.privacy("Privacy_AllFiles"))
    }
}

/// Deep links into System Settings and other apps.
enum SettingsPane {
    private static func url(_ string: String) -> URL { URL(string: string)! }

    static let softwareUpdate = url("x-apple.systempreferences:com.apple.Software-Update-Settings.extension")
    static let loginItems = url("x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
    static let battery = url("x-apple.systempreferences:com.apple.Battery-Settings.extension")
    static let appStoreUpdates = url("macappstore://showUpdatesPage")

    static func privacy(_ anchor: String) -> URL {
        url("x-apple.systempreferences:com.apple.preference.security?\(anchor)")
    }
}
