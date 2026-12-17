import Foundation
import Observation

enum CheckState { case none, some, all }

@MainActor
@Observable
final class SweepModel {
    var results: [CleanupCategory: ScanResult] = [:]
    /// Picked files, by URL. A file found by two categories is counted once.
    var selected: Set<URL> = []
    var expanded: Set<CleanupCategory> = []
    var isScanning = false
    var isCleaning = false
    var freeSpace: Int64 = 0
    var statusMessage: String?
    /// Files removed since the last full scan. Scans still running filter them out.
    private var removed: Set<URL> = []

    /// Categories whose scan hasn't finished yet.
    var pendingCount: Int { isScanning ? CleanupCategory.allCases.count - results.count : 0 }

    /// Every found item, once per URL.
    private var allItems: [URL: FoundItem] {
        var map: [URL: FoundItem] = [:]
        for result in results.values {
            for item in result.items { map[item.url] = item }
        }
        return map
    }

    var totalFound: Int64 { allItems.values.reduce(0) { $0 + $1.size } }

    var selectedSize: Int64 {
        let items = allItems
        return selected.reduce(0) { $0 + (items[$1]?.size ?? 0) }
    }

    var selectedCount: Int { selected.count }

    var selectionIncludesTrash: Bool {
        guard let trash = results[.trash] else { return false }
        return trash.items.contains { selected.contains($0.url) }
    }

    var needsFullDiskAccess: Bool {
        results.values.contains(where: \.needsFullDiskAccess)
    }

    func size(of category: CleanupCategory) -> Int64 {
        results[category]?.size ?? 0
    }

    func selectedSize(of category: CleanupCategory) -> Int64 {
        results[category]?.items.filter { selected.contains($0.url) }.reduce(0) { $0 + $1.size } ?? 0
    }

    func state(of category: CleanupCategory) -> CheckState {
        guard let items = results[category]?.items, !items.isEmpty else { return .none }
        let picked = items.filter { selected.contains($0.url) }.count
        if picked == 0 { return .none }
        return picked == items.count ? .all : .some
    }

    func toggle(_ category: CleanupCategory) {
        guard let items = results[category]?.items else { return }
        let urls = items.map(\.url)
        if state(of: category) == .all {
            selected.subtract(urls)
        } else {
            selected.formUnion(urls)
        }
    }

    func toggle(_ item: FoundItem) {
        if selected.contains(item.url) {
            selected.remove(item.url)
        } else {
            selected.insert(item.url)
        }
    }

    func toggleExpanded(_ category: CleanupCategory) {
        if expanded.contains(category) {
            expanded.remove(category)
        } else {
            expanded.insert(category)
        }
    }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        results = [:]
        selected = []
        removed = []
        freeSpace = Scanner.freeSpace()
        let fullAccess = Access.hasFullDiskAccess()

        await withTaskGroup(of: (CleanupCategory, ScanResult).self) { group in
            for category in CleanupCategory.allCases {
                group.addTask { (category, Scanner.scan(category, fullAccess: fullAccess)) }
            }
            for await (category, found) in group {
                var result = found
                result.items.removeAll { removed.contains($0.url) }
                results[category] = result
                if category.selectedByDefault {
                    selected.formUnion(result.items.filter(\.selectedByDefault).map(\.url))
                }
            }
        }
        isScanning = false
    }

    func clean() async {
        let trashURLs = Set(results[.trash]?.items.map(\.url) ?? [])
        let items = allItems
        let work = selected.compactMap { url in
            items[url].map { (item: $0, permanent: trashURLs.contains(url)) }
        }
        guard !work.isEmpty else { return }
        isCleaning = true
        let outcome = await Task.detached { Scanner.clean(work) }.value
        isCleaning = false

        // Drop what was cleaned instead of rescanning everything. Scans still
        // running keep going and skip these files when they report.
        let cleaned = Set(outcome.removed)
        removed.formUnion(cleaned)
        selected.subtract(cleaned)
        for category in results.keys {
            results[category]?.items.removeAll { cleaned.contains($0.url) }
        }
        freeSpace = Scanner.freeSpace()

        var message = "Freed \(outcome.freed.formattedBytes)"
        if outcome.failed > 0 {
            message += ". Skipped \(outcome.failed) item\(outcome.failed == 1 ? "" : "s") that were in use or protected"
        }
        statusMessage = message
    }
}
