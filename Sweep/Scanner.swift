import AppKit
import CryptoKit
import Foundation

/// Finds and removes files. Everything here runs off the main thread.
enum Scanner {
    static let oldDownloadDays = 90
    static let unusedAppDays = 180
    static let largeFileBytes: Int64 = 1_000_000_000
    static let duplicateMinBytes: Int64 = 1_000_000

    /// Folders inside ~/Library/Caches that belong to developer tools.
    /// They're listed under Developer caches instead of User caches.
    static let developerCacheNames = ["Homebrew", "CocoaPods", "Yarn", "pip", "pnpm", "ms-playwright", "node-gyp"]

    /// Folders inside ~/Library/Caches that belong to browsers.
    /// They're listed under Browser caches instead of User caches.
    static let browserCacheNames = ["Google", "BraveSoftware", "Microsoft Edge", "Arc", "company.thebrowser.Browser", "Firefox", "com.apple.Safari"]

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    // MARK: Scanning

    /// Categories that only read protected folders. Without Full Disk Access
    /// they're skipped entirely, so macOS never shows a pop-up for them.
    private static let protectedCategories: Set<CleanupCategory> = [
        .oldDownloads, .installers, .mailDownloads, .trash, .iphoneBackups,
    ]

    /// Home folders macOS asks about one by one.
    private static let protectedHomeFolders: Set<String> = ["Desktop", "Documents", "Downloads"]

    static func scan(_ category: CleanupCategory, context: ScanContext) -> ScanResult {
        let fullAccess = context.fullAccess
        if !fullAccess, protectedCategories.contains(category) {
            return ScanResult(needsFullDiskAccess: true)
        }
        switch category {
        case .caches:
            // Apple's own caches are skipped: macOS and iCloud use them while
            // running, and clearing them can trigger re-syncs. Sweep's own
            // folder holds its update downloads and hash cache.
            let own = Bundle.main.bundleIdentifier ?? "com.shanegrant.sweep"
            return scanChildren(of: category.folders) {
                let name = $0.lastPathComponent
                return !developerCacheNames.contains(name) && !browserCacheNames.contains(name)
                    && !name.hasPrefix("com.apple.") && name != own
            }
        case .browserCaches:
            return browserCaches(fullAccess: fullAccess)
        case .developerCaches:
            let items = category.folders
                .filter { FileManager.default.fileExists(atPath: $0.path) }
                .map { url in
                    FoundItem(url: url, size: allocatedSize(of: url), name: developerCacheName(for: url))
                }
                .filter { $0.size > 0 }
            return ScanResult(items: items)
        case .simulators:
            return ScanResult(items: unavailableSimulatorFolders().map { measure($0) })
        case .oldDownloads:
            let cutoff = Date().addingTimeInterval(-Double(oldDownloadDays) * 86_400)
            return scanChildren(of: category.folders) { url in
                let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentModificationDateKey])
                guard let date = values?.addedToDirectoryDate ?? values?.contentModificationDate else { return false }
                return date < cutoff
            }
        case .largeFiles:
            let files = context.filesInHome().filter { $0.size >= largeFileBytes }
            return ScanResult(
                items: files.map { FoundItem(url: $0.url, size: $0.size, note: prettyPath($0.url.deletingLastPathComponent())) },
                needsFullDiskAccess: !fullAccess
            )
        case .installers:
            let extensions: Set<String> = ["dmg", "pkg", "mpkg", "xip", "iso"]
            let files = walkUserFiles(roots: category.folders, includePackages: true) {
                extensions.contains($0.url.pathExtension.lowercased())
            }
            return ScanResult(items: files.map { FoundItem(url: $0.url, size: $0.size, note: prettyPath($0.url.deletingLastPathComponent())) })
        case .iphoneBackups:
            return iphoneBackups()
        case .duplicates:
            return ScanResult(items: duplicates(candidates: context.filesInHome()), needsFullDiskAccess: !fullAccess)
        case .unusedApps:
            return ScanResult(items: unusedApps(fullAccess: fullAccess))
        default:
            return scanChildren(of: category.folders)
        }
    }

    private static func scanChildren(of folders: [URL], where include: (URL) -> Bool = { _ in true }) -> ScanResult {
        var result = ScanResult()
        for folder in folders where FileManager.default.fileExists(atPath: folder.path) {
            do {
                let children = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                result.items += children
                    .filter { $0.lastPathComponent != ".DS_Store" && $0.lastPathComponent != ".localized" }
                    .filter(include)
                    .map { measure($0) }
                    .filter { $0.size > 0 }
            } catch {
                result.needsFullDiskAccess = true
            }
        }
        return result
    }

    private static func measure(_ url: URL) -> FoundItem {
        FoundItem(url: url, size: allocatedSize(of: url))
    }

    static func allocatedSize(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        func size(_ u: URL) -> Int64 {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { return 0 }
            return Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        guard isDir.boolValue else { return size(url) }

        var total: Int64 = 0
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })
        while let file = enumerator?.nextObject() as? URL {
            total += size(file)
        }
        return total
    }

    private static func developerCacheName(for url: URL) -> String {
        switch url.path {
        case let p where p.hasSuffix(".npm/_cacache"): "npm"
        case let p where p.hasSuffix(".gradle/caches"): "Gradle"
        case let p where p.hasSuffix("pnpm/store"): "pnpm store"
        default: url.lastPathComponent
        }
    }

    // MARK: Browser caches

    private struct BrowserCacheSource {
        let name: String
        let bundleIDs: [String]
        /// Folders under ~/Library/Caches.
        let caches: [String]
        /// Chromium profile data under ~/Library/Application Support, if any.
        let profileRoot: String?
        var needsFullAccess = false
    }

    private static let browserSources = [
        BrowserCacheSource(name: "Google Chrome", bundleIDs: ["com.google.Chrome"],
                           caches: ["Google"], profileRoot: "Google/Chrome"),
        BrowserCacheSource(name: "Brave", bundleIDs: ["com.brave.Browser"],
                           caches: ["BraveSoftware"], profileRoot: "BraveSoftware/Brave-Browser"),
        BrowserCacheSource(name: "Microsoft Edge", bundleIDs: ["com.microsoft.edgemac"],
                           caches: ["Microsoft Edge"], profileRoot: "Microsoft Edge"),
        BrowserCacheSource(name: "Arc", bundleIDs: ["company.thebrowser.Browser"],
                           caches: ["Arc", "company.thebrowser.Browser"], profileRoot: "Arc/User Data"),
        BrowserCacheSource(name: "Firefox", bundleIDs: ["org.mozilla.firefox"],
                           caches: ["Firefox"], profileRoot: nil),
        BrowserCacheSource(name: "Safari", bundleIDs: ["com.apple.Safari"],
                           caches: ["com.apple.Safari"], profileRoot: nil, needsFullAccess: true),
    ]

    /// Cache folders kept inside each Chromium profile. Clearing these keeps
    /// cookies, passwords, history, and sign-ins.
    private static let chromiumProfileCaches = [
        "Code Cache", "GPUCache", "Service Worker/CacheStorage", "Service Worker/ScriptCache",
        "DawnGraphiteCache", "DawnWebGPUCache",
    ]
    private static let chromiumSharedCaches = ["GrShaderCache", "ShaderCache", "GraphiteDawnCache"]

    private static func browserCaches(fullAccess: Bool) -> ScanResult {
        let fm = FileManager.default
        let caches = home.appending(path: "Library/Caches")
        let support = home.appending(path: "Library/Application Support")
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        var result = ScanResult()

        for source in browserSources {
            if source.needsFullAccess && !fullAccess {
                result.needsFullDiskAccess = true
                continue
            }
            var folders = source.caches.map { caches.appending(path: $0) }
            if let root = source.profileRoot.map({ support.appending(path: $0) }) {
                folders += chromiumSharedCaches.map { root.appending(path: $0) }
                let profiles = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
                    .filter { $0 == "Default" || $0.hasPrefix("Profile ") }
                for profile in profiles {
                    folders += chromiumProfileCaches.map { root.appending(path: "\(profile)/\($0)") }
                }
            }

            let isOpen = source.bundleIDs.contains(where: running.contains)
            for folder in folders where fm.fileExists(atPath: folder.path) {
                let size = allocatedSize(of: folder)
                guard size > 0 else { continue }
                result.items.append(FoundItem(
                    url: folder,
                    size: size,
                    name: "\(source.name): \(cacheLabel(for: folder, root: source.profileRoot.map { support.appending(path: $0) }))",
                    note: isOpen ? "\(source.name) is open. Quit it first to clean this." : prettyPath(folder),
                    selectedByDefault: !isOpen
                ))
            }
        }
        return result
    }

    private static func cacheLabel(for folder: URL, root: URL?) -> String {
        guard let root, folder.path.hasPrefix(root.path + "/") else { return "Cache" }
        return String(folder.path.dropFirst(root.path.count + 1))
            .replacingOccurrences(of: "Default/", with: "")
    }

    // MARK: Walking the home folder

    struct UserFile: Sendable {
        let url: URL
        let size: Int64
        let logicalSize: Int64
    }

    /// Top-level folders in home, minus Library, Applications, and hidden folders.
    static func homeRoots(fullAccess: Bool) -> [URL] {
        var skip: Set<String> = ["Library", "Applications"]
        if !fullAccess { skip.formUnion(protectedHomeFolders) }
        let children = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return children.filter { !skip.contains($0.lastPathComponent) }
    }

    /// Walks regular files under roots. Skips hidden files, app bundles and
    /// libraries, node_modules, and cloud files that aren't downloaded
    /// (their allocated size is zero, so nothing gets downloaded by accident).
    static func walkUserFiles(roots: [URL], includePackages: Bool = false, where include: (UserFile) -> Bool) -> [UserFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        let skipDirs: Set<String> = ["node_modules", "DerivedData", "Pods", "CacheClip"]
        var found: [UserFile] = []
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in true }
            ) else { continue }
            while let url = enumerator.nextObject() as? URL {
                guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if v.isDirectory == true {
                    if skipDirs.contains(url.lastPathComponent) { enumerator.skipDescendants() }
                    // Packages like .pkg are directories; only count them when asked.
                    if includePackages, v.isPackage == true {
                        let file = UserFile(url: url, size: allocatedSize(of: url), logicalSize: 0)
                        if include(file) { found.append(file) }
                    }
                    continue
                }
                guard v.isRegularFile == true else { continue }
                let file = UserFile(url: url, size: Int64(v.totalFileAllocatedSize ?? 0), logicalSize: Int64(v.fileSize ?? 0))
                if file.size > 0, include(file) { found.append(file) }
            }
        }
        return found.sorted { $0.size > $1.size }
    }

    // MARK: Duplicates

    private static func duplicates(candidates: [UserFile]) -> [FoundItem] {
        let hashes = HashCache.shared
        defer { hashes.save() }
        let bySize = Dictionary(grouping: candidates, by: \.logicalSize).values.filter { $0.count > 1 }

        var items: [FoundItem] = []
        for group in bySize {
            // Cheap pass on the first 64 KB, then a full hash for what still matches.
            let byQuick = Dictionary(grouping: group) { hashes.hash($0.url, quick: true) ?? UUID().uuidString }
            for quickGroup in byQuick.values where quickGroup.count > 1 {
                let byFull = Dictionary(grouping: quickGroup) { hashes.hash($0.url, quick: false) ?? UUID().uuidString }
                for copies in byFull.values where copies.count > 1 {
                    let sorted = copies.sorted { creationDate($0.url) < creationDate($1.url) }
                    let original = sorted[0]
                    for copy in sorted.dropFirst() {
                        items.append(FoundItem(url: copy.url, size: copy.size,
                                               note: "Same as \(prettyPath(original.url))", keeper: original.url))
                    }
                }
            }
        }
        return items.sorted { $0.size > $1.size }
    }

    static func hashFile(_ url: URL, limit: Int?) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var remaining = limit ?? Int.max
        while remaining > 0 {
            let chunk = autoreleasepool { try? handle.read(upToCount: min(1_048_576, remaining)) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            remaining -= chunk.count
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func creationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantFuture
    }

    // MARK: Devices and apps

    /// Simulator devices whose runtime is gone, as reported by simctl.
    private static func unavailableSimulatorFolders() -> [URL] {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "list", "devices", "unavailable", "-j"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        struct Device: Decodable { let udid: String }
        struct Listing: Decodable { let devices: [String: [Device]] }
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else { return [] }

        let root = CleanupCategory.simulators.folders[0]
        return listing.devices.values.flatMap { $0 }
            .map { root.appending(path: $0.udid) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func iphoneBackups() -> ScanResult {
        var result = scanChildren(of: CleanupCategory.iphoneBackups.folders)
        result.items = result.items.map { item in
            let info = NSDictionary(contentsOf: item.url.appending(path: "Info.plist"))
            let device = info?["Device Name"] as? String ?? "Unknown device"
            var note = item.url.lastPathComponent
            if let date = info?["Last Backup Date"] as? Date {
                note = "Backed up \(date.formatted(date: .abbreviated, time: .omitted))"
            }
            return FoundItem(url: item.url, size: item.size, name: device, note: note)
        }
        return result
    }

    /// Apps with clear signs they haven't been used in a while. An app with no
    /// signs at all is left out: "no record" isn't the same as "unused", and
    /// Spotlight's record is often missing when its index is broken.
    private static func unusedApps(fullAccess: Bool) -> [FoundItem] {
        let cutoff = Date().addingTimeInterval(-Double(unusedAppDays) * 86_400)
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleURL?.standardizedFileURL))
        var items: [FoundItem] = []
        for folder in CleanupCategory.unusedApps.folders {
            let apps = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for app in apps where app.pathExtension == "app" {
                guard !running.contains(app.standardizedFileURL) else { continue }
                guard let id = Bundle(url: app)?.bundleIdentifier, !id.hasPrefix("com.apple.") else { continue }
                let name = app.deletingPathExtension().lastPathComponent

                guard let lastUsed = lastSignOfUse(app: app, bundleID: id, name: name, fullAccess: fullAccess),
                      lastUsed < cutoff else { continue }

                items.append(FoundItem(
                    url: app, size: allocatedSize(of: app), name: name,
                    note: "Last used around \(lastUsed.formatted(date: .abbreviated, time: .omitted))"
                ))
            }
        }
        return items.sorted { $0.size > $1.size }
    }

    /// The newest of several signs an app was used: Spotlight's last-used
    /// date, and when the app last wrote its settings, caches, or saved
    /// windows. Apps write these while open, so they track real use.
    private static func lastSignOfUse(app: URL, bundleID id: String, name: String, fullAccess: Bool) -> Date? {
        let lib = home.appending(path: "Library")
        var paths = [
            "Preferences/\(id).plist",
            "Saved Application State/\(id).savedState",
            "Caches/\(id)",
            "HTTPStorages/\(id)",
            "Application Support/\(id)",
            "Application Support/\(name)",
        ]
        // Sandboxed apps keep these inside their container, which needs Full
        // Disk Access to read without macOS asking.
        if fullAccess {
            let container = "Containers/\(id)/Data/Library"
            paths += [
                "\(container)/Preferences/\(id).plist",
                "\(container)/Saved Application State/\(id).savedState",
                "\(container)/Caches",
                "\(container)/Application Support",
            ]
        }

        var dates = paths.compactMap { path in
            try? lib.appending(path: path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        if let spotlight = MDItemCreateWithURL(nil, app as CFURL)
            .flatMap({ MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }) {
            dates.append(spotlight)
        }
        return dates.max()
    }

    private static func prettyPath(_ url: URL) -> String {
        url.path.replacingOccurrences(of: home.path, with: "~")
    }

    // MARK: Cleaning

    enum Removal: Sendable {
        case moveToTrash
        case deleteForGood
        /// Removed with `simctl delete`, so Xcode's device list stays in step.
        case deleteSimulator
    }

    struct CleanOutcome: Sendable {
        var freed: Int64 = 0
        var failed = 0
        var removed: [URL] = []
    }

    static func clean(_ items: [(item: FoundItem, removal: Removal)]) -> CleanOutcome {
        var outcome = CleanOutcome()
        for (item, removal) in items {
            do {
                switch removal {
                case .moveToTrash:
                    try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                case .deleteForGood:
                    try FileManager.default.removeItem(at: item.url)
                case .deleteSimulator:
                    try deleteSimulator(udid: item.url.lastPathComponent)
                }
                outcome.freed += item.size
                outcome.removed.append(item.url)
            } catch {
                outcome.failed += 1
            }
        }
        return outcome
    }

    private static func deleteSimulator(udid: String) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "delete", udid]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    static func freeSpace() -> Int64 {
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}

/// Shared by one scan pass, so Large files and Duplicates walk the home
/// folder once between them instead of twice.
final class ScanContext: @unchecked Sendable {
    let fullAccess: Bool
    private let lock = NSLock()
    private var homeFiles: [Scanner.UserFile]?

    init(fullAccess: Bool) {
        self.fullAccess = fullAccess
    }

    /// Files over 1 MB in the home folder. The first caller walks; the other waits and reuses it.
    func filesInHome() -> [Scanner.UserFile] {
        lock.lock()
        defer { lock.unlock() }
        if let homeFiles { return homeFiles }
        let files = Scanner.walkUserFiles(roots: Scanner.homeRoots(fullAccess: fullAccess)) {
            $0.size >= Scanner.duplicateMinBytes
        }
        homeFiles = files
        return files
    }
}

/// Remembers file hashes between launches, keyed by path, size, and
/// modification date, so unchanged files aren't read again.
final class HashCache: @unchecked Sendable {
    static let shared = HashCache()

    private struct Entry: Codable {
        let size: Int64
        let modified: Double
        var quick: String?
        var full: String?
    }

    private let lock = NSLock()
    private var entries: [String: Entry]?
    private var touched: Set<String> = []
    private let file: URL = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Caches/\(Bundle.main.bundleIdentifier ?? "com.shanegrant.sweep")/hashes.json")

    func hash(_ url: URL, quick: Bool) -> String? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? -1)
        let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = url.path

        lock.lock()
        if entries == nil { entries = load() }
        touched.insert(key)
        if let entry = entries?[key], entry.size == size, entry.modified == modified,
           let cached = quick ? entry.quick : entry.full {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let value = Scanner.hashFile(url, limit: quick ? 65_536 : nil) else { return nil }

        lock.lock()
        var entry = entries?[key].flatMap { $0.size == size && $0.modified == modified ? $0 : nil }
            ?? Entry(size: size, modified: modified)
        if quick { entry.quick = value } else { entry.full = value }
        entries?[key] = entry
        lock.unlock()
        return value
    }

    /// Saves only files seen this time, so deleted files drop out.
    func save() {
        lock.lock()
        defer { lock.unlock() }
        guard let entries else { return }
        let kept = entries.filter { touched.contains($0.key) }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(kept).write(to: file, options: .atomic)
        touched = []
    }

    private func load() -> [String: Entry] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }
}

extension Int64 {
    var formattedBytes: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}
