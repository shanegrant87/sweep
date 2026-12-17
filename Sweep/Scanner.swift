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

    static func scan(_ category: CleanupCategory, fullAccess: Bool) -> ScanResult {
        if !fullAccess, protectedCategories.contains(category) {
            return ScanResult(needsFullDiskAccess: true)
        }
        switch category {
        case .caches:
            return scanChildren(of: category.folders) {
                !developerCacheNames.contains($0.lastPathComponent) && !browserCacheNames.contains($0.lastPathComponent)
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
            let files = walkUserFiles(roots: homeRoots(fullAccess: fullAccess)) { $0.size >= largeFileBytes }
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
            return ScanResult(items: duplicates(fullAccess: fullAccess), needsFullDiskAccess: !fullAccess)
        case .unusedApps:
            return ScanResult(items: unusedApps())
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

    struct UserFile {
        let url: URL
        let size: Int64
        let logicalSize: Int64
    }

    /// Top-level folders in home, minus Library, Applications, and hidden folders.
    private static func homeRoots(fullAccess: Bool) -> [URL] {
        var skip: Set<String> = ["Library", "Applications"]
        if !fullAccess { skip.formUnion(protectedHomeFolders) }
        let children = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return children.filter { !skip.contains($0.lastPathComponent) }
    }

    /// Walks regular files under roots. Skips hidden files, app bundles and
    /// libraries, node_modules, and cloud files that aren't downloaded
    /// (their allocated size is zero, so nothing gets downloaded by accident).
    private static func walkUserFiles(roots: [URL], includePackages: Bool = false, where include: (UserFile) -> Bool) -> [UserFile] {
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

    private static func duplicates(fullAccess: Bool) -> [FoundItem] {
        let candidates = walkUserFiles(roots: homeRoots(fullAccess: fullAccess)) { $0.size >= duplicateMinBytes }
        let bySize = Dictionary(grouping: candidates, by: \.logicalSize).values.filter { $0.count > 1 }

        var items: [FoundItem] = []
        for group in bySize {
            // Cheap pass on the first 64 KB, then a full hash for what still matches.
            let byQuick = Dictionary(grouping: group) { hash($0.url, limit: 65_536) ?? UUID().uuidString }
            for quickGroup in byQuick.values where quickGroup.count > 1 {
                let byFull = Dictionary(grouping: quickGroup) { hash($0.url, limit: nil) ?? UUID().uuidString }
                for copies in byFull.values where copies.count > 1 {
                    let sorted = copies.sorted { creationDate($0.url) < creationDate($1.url) }
                    let original = sorted[0]
                    for copy in sorted.dropFirst() {
                        items.append(FoundItem(url: copy.url, size: copy.size, note: "Same as \(prettyPath(original.url))"))
                    }
                }
            }
        }
        return items.sorted { $0.size > $1.size }
    }

    private static func hash(_ url: URL, limit: Int?) -> String? {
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

    private static func unusedApps() -> [FoundItem] {
        let cutoff = Date().addingTimeInterval(-Double(unusedAppDays) * 86_400)
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleURL?.standardizedFileURL))
        var items: [FoundItem] = []
        for folder in CleanupCategory.unusedApps.folders {
            let apps = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for app in apps where app.pathExtension == "app" {
                guard !running.contains(app.standardizedFileURL) else { continue }
                if let id = Bundle(url: app)?.bundleIdentifier, id.hasPrefix("com.apple.") { continue }

                let lastUsed = MDItemCreateWithURL(nil, app as CFURL)
                    .flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
                if let lastUsed, lastUsed > cutoff { continue }

                let note = lastUsed.map { "Last opened \($0.formatted(date: .abbreviated, time: .omitted))" }
                    ?? "No record of being opened"
                items.append(FoundItem(
                    url: app, size: allocatedSize(of: app),
                    name: app.deletingPathExtension().lastPathComponent, note: note
                ))
            }
        }
        return items.sorted { $0.size > $1.size }
    }

    private static func prettyPath(_ url: URL) -> String {
        url.path.replacingOccurrences(of: home.path, with: "~")
    }

    // MARK: Cleaning

    struct CleanOutcome: Sendable {
        var freed: Int64 = 0
        var failed = 0
        var removed: [URL] = []
    }

    static func clean(_ items: [(item: FoundItem, permanent: Bool)]) -> CleanOutcome {
        var outcome = CleanOutcome()
        for (item, permanent) in items {
            do {
                if permanent {
                    try FileManager.default.removeItem(at: item.url)
                } else {
                    try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                }
                outcome.freed += item.size
                outcome.removed.append(item.url)
            } catch {
                outcome.failed += 1
            }
        }
        return outcome
    }

    static func freeSpace() -> Int64 {
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}

extension Int64 {
    var formattedBytes: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}
