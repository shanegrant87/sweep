import Foundation

/// Finds and removes files. Everything here runs off the main thread.
enum Scanner {
    static let oldDownloadDays = 90

    // MARK: Scanning

    static func scan(_ category: CleanupCategory) -> ScanResult {
        switch category {
        case .simulators:
            return ScanResult(items: unavailableSimulatorFolders().map(measure))
        case .oldDownloads:
            return scanChildren(of: category.folder) { url in
                let cutoff = Date().addingTimeInterval(-Double(oldDownloadDays) * 86_400)
                let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentModificationDateKey])
                guard let date = values?.addedToDirectoryDate ?? values?.contentModificationDate else { return false }
                return date < cutoff
            }
        default:
            return scanChildren(of: category.folder)
        }
    }

    private static func scanChildren(of folder: URL, where include: (URL) -> Bool = { _ in true }) -> ScanResult {
        guard FileManager.default.fileExists(atPath: folder.path) else { return ScanResult() }
        do {
            let children = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            let items = children
                .filter { $0.lastPathComponent != ".DS_Store" && $0.lastPathComponent != ".localized" }
                .filter(include)
                .map(measure)
                .filter { $0.size > 0 }
            return ScanResult(items: items)
        } catch {
            return ScanResult(needsFullDiskAccess: true)
        }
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

        let root = CleanupCategory.simulators.folder
        return listing.devices.values.flatMap { $0 }
            .map { root.appending(path: $0.udid) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: Cleaning

    struct CleanOutcome: Sendable {
        var freed: Int64 = 0
        var failed = 0
    }

    static func clean(_ results: [(CleanupCategory, ScanResult)]) -> CleanOutcome {
        var outcome = CleanOutcome()
        for (category, result) in results {
            for item in result.items {
                do {
                    if category.deletesPermanently {
                        try FileManager.default.removeItem(at: item.url)
                    } else {
                        try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                    }
                    outcome.freed += item.size
                } catch {
                    outcome.failed += 1
                }
            }
        }
        return outcome
    }

    static func freeSpace() -> Int64 {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}

extension Int64 {
    var formattedBytes: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}
