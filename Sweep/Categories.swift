import Foundation

/// The kinds of clutter Sweep knows how to find.
enum CleanupCategory: String, CaseIterable, Identifiable, Sendable {
    case caches
    case logs
    case derivedData
    case simulators
    case oldDownloads
    case trash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .caches: "User caches"
        case .logs: "Logs"
        case .derivedData: "Xcode derived data"
        case .simulators: "iOS simulators (unused)"
        case .oldDownloads: "Old downloads"
        case .trash: "Trash"
        }
    }

    var detail: String {
        switch self {
        case .caches: "~/Library/Caches"
        case .logs: "~/Library/Logs"
        case .derivedData: "~/Library/Developer/Xcode/DerivedData"
        case .simulators: "Simulators for runtimes no longer installed"
        case .oldDownloads: "Downloads, added more than \(Scanner.oldDownloadDays) days ago"
        case .trash: "~/.Trash, deleted for good"
        }
    }

    var symbol: String {
        switch self {
        case .caches: "cylinder.split.1x2"
        case .logs: "doc.text"
        case .derivedData: "hammer"
        case .simulators: "iphone"
        case .oldDownloads: "arrow.down.circle"
        case .trash: "trash"
        }
    }

    /// Riskier categories start unchecked.
    var selectedByDefault: Bool {
        switch self {
        case .simulators, .oldDownloads: false
        default: true
        }
    }

    /// Trash items can't be moved to the Trash, so they're removed outright.
    var deletesPermanently: Bool { self == .trash }

    /// The folder to reveal in Finder for this category.
    var folder: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .caches: return home.appending(path: "Library/Caches")
        case .logs: return home.appending(path: "Library/Logs")
        case .derivedData: return home.appending(path: "Library/Developer/Xcode/DerivedData")
        case .simulators: return home.appending(path: "Library/Developer/CoreSimulator/Devices")
        case .oldDownloads: return home.appending(path: "Downloads")
        case .trash: return home.appending(path: ".Trash")
        }
    }
}

struct FoundItem: Sendable {
    let url: URL
    let size: Int64
}

struct ScanResult: Sendable {
    var items: [FoundItem] = []
    var needsFullDiskAccess = false
    var size: Int64 { items.reduce(0) { $0 + $1.size } }
}
