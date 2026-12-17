import Foundation

enum CategoryGroup: String, CaseIterable, Sendable {
    case safe
    case review

    var title: String {
        switch self {
        case .safe: "Safe to clean"
        case .review: "Review first"
        }
    }

    var subtitle: String {
        switch self {
        case .safe: "Apps rebuild these on their own."
        case .review: "Nothing is picked for you. Open a row to choose files."
        }
    }
}

/// The kinds of clutter Sweep knows how to find.
enum CleanupCategory: String, CaseIterable, Identifiable, Sendable {
    // Safe
    case caches
    case logs
    case derivedData
    case deviceSupport
    case simulators
    case developerCaches
    case browserCaches
    case videoCaches
    case mailDownloads
    case trash
    // Review first
    case largeFiles
    case oldDownloads
    case installers
    case iphoneBackups
    case duplicates
    case unusedApps

    var id: String { rawValue }

    var group: CategoryGroup {
        switch self {
        // The Trash is deleted for good, so it's never picked for you.
        case .trash, .largeFiles, .oldDownloads, .installers, .iphoneBackups, .duplicates, .unusedApps: .review
        default: .safe
        }
    }

    var title: String {
        switch self {
        case .caches: "User caches"
        case .logs: "Logs"
        case .derivedData: "Xcode derived data"
        case .deviceSupport: "Xcode device support"
        case .simulators: "iOS simulators (unused)"
        case .developerCaches: "Developer caches"
        case .browserCaches: "Browser caches"
        case .videoCaches: "Video app caches"
        case .mailDownloads: "Mail attachments"
        case .trash: "Trash"
        case .largeFiles: "Large files"
        case .oldDownloads: "Old downloads"
        case .installers: "Installers"
        case .iphoneBackups: "iPhone and iPad backups"
        case .duplicates: "Duplicate files"
        case .unusedApps: "Unused apps"
        }
    }

    var detail: String {
        switch self {
        case .caches: "~/Library/Caches, except Apple's own"
        case .logs: "~/Library/Logs"
        case .derivedData: "~/Library/Developer/Xcode/DerivedData"
        case .deviceSupport: "Debug symbols copied from connected devices"
        case .simulators: "Simulators for runtimes no longer installed, deleted for good"
        case .developerCaches: "npm, Homebrew, CocoaPods, Yarn, pip, and Gradle"
        case .browserCaches: "Chrome, Brave, Edge, Arc, Firefox, and Safari. You stay signed in."
        case .videoCaches: "Premiere, After Effects, and DaVinci Resolve"
        case .mailDownloads: "Copies Mail saves when you open an attachment"
        case .trash: "~/.Trash, deleted for good"
        case .largeFiles: "Files over 1 GB in your home folder"
        case .oldDownloads: "Downloads added more than \(Scanner.oldDownloadDays) days ago"
        case .installers: "Disk images and packages in Downloads and Desktop"
        case .iphoneBackups: "Local device backups made by Finder"
        case .duplicates: "Extra copies of files over 1 MB, keeping the oldest"
        case .unusedApps: "Apps with no sign of use in \(Scanner.unusedAppDays / 30) months"
        }
    }

    var symbol: String {
        switch self {
        case .caches: "cylinder.split.1x2"
        case .logs: "doc.text"
        case .derivedData: "hammer"
        case .deviceSupport: "cable.connector"
        case .simulators: "iphone"
        case .developerCaches: "shippingbox"
        case .browserCaches: "globe"
        case .videoCaches: "film.stack"
        case .mailDownloads: "paperclip"
        case .trash: "trash"
        case .largeFiles: "externaldrive"
        case .oldDownloads: "arrow.down.circle"
        case .installers: "opticaldiscdrive"
        case .iphoneBackups: "iphone.gen3.radiowaves.left.and.right"
        case .duplicates: "doc.on.doc"
        case .unusedApps: "app.dashed"
        }
    }

    /// Safe categories start fully checked; review categories start empty.
    var selectedByDefault: Bool { group == .safe }

    /// Trash items can't be moved to the Trash, and simulators are removed
    /// with Xcode's own tool, so both are deleted for good.
    var deletesPermanently: Bool { self == .trash || self == .simulators }

    /// Folders this category reads. The first one is revealed in Finder.
    var folders: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let lib = home.appending(path: "Library")
        switch self {
        case .caches: return [lib.appending(path: "Caches")]
        case .logs: return [lib.appending(path: "Logs")]
        case .derivedData: return [lib.appending(path: "Developer/Xcode/DerivedData")]
        case .deviceSupport:
            return ["iOS", "watchOS", "tvOS", "visionOS"].map {
                lib.appending(path: "Developer/Xcode/\($0) DeviceSupport")
            }
        case .simulators: return [lib.appending(path: "Developer/CoreSimulator/Devices")]
        case .browserCaches: return [lib.appending(path: "Caches")]
        case .developerCaches:
            return Scanner.developerCacheNames.map { lib.appending(path: "Caches/\($0)") } + [
                home.appending(path: ".npm/_cacache"),
                home.appending(path: ".gradle/caches"),
                lib.appending(path: "pnpm/store"),
            ]
        case .videoCaches:
            return [
                lib.appending(path: "Application Support/Adobe/Common/Media Cache Files"),
                lib.appending(path: "Application Support/Adobe/Common/Peak Files"),
                home.appending(path: "Movies/CacheClip"),
            ]
        case .mailDownloads: return [lib.appending(path: "Containers/com.apple.mail/Data/Library/Mail Downloads")]
        case .trash: return [home.appending(path: ".Trash")]
        case .largeFiles, .duplicates: return [home]
        case .oldDownloads: return [home.appending(path: "Downloads")]
        case .installers: return [home.appending(path: "Downloads"), home.appending(path: "Desktop")]
        case .iphoneBackups: return [lib.appending(path: "Application Support/MobileSync/Backup")]
        case .unusedApps: return [URL(filePath: "/Applications"), home.appending(path: "Applications")]
        }
    }
}

struct FoundItem: Sendable, Identifiable, Hashable {
    let url: URL
    let size: Int64
    var name: String? = nil
    var note: String? = nil
    /// In a safe category, whether this item starts checked.
    var selectedByDefault = true
    /// For a duplicate, the copy that's being kept.
    var keeper: URL? = nil

    var id: URL { url }
    var displayName: String { name ?? url.lastPathComponent }
}

struct ScanResult: Sendable {
    var items: [FoundItem] = []
    var needsFullDiskAccess = false
    var size: Int64 { items.reduce(0) { $0 + $1.size } }
}
