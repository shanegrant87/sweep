import Foundation
import Observation

enum CheckState { case none, some, all }

@MainActor
@Observable
final class SweepModel {
    private(set) var results: [CleanupCategory: ScanResult] = [:] {
        didSet { rebuildIndex() }
    }
    /// Picked files, by URL. A file found by two categories is counted once.
    private(set) var selected: Set<URL> = [] {
        didSet { recomputeSelection() }
    }
    var expanded: Set<CleanupCategory> = []
    var isScanning = false
    var isCleaning = false
    private(set) var hasScanned = false
    var freeSpace: Int64 = 0
    var statusMessage: String?
    /// Files removed since the last full scan. Scans still running filter them out.
    private var removed: Set<URL> = []

    // Worked out once per change instead of on every redraw.
    private(set) var totalFound: Int64 = 0
    private(set) var selectedSize: Int64 = 0
    private(set) var selectedCount = 0
    private(set) var selectionIncludesPermanent = false
    private var states: [CleanupCategory: CheckState] = [:]
    private var itemIndex: [URL: FoundItem] = [:]
    private var categoryOf: [URL: CleanupCategory] = [:]
    /// The selection with anything inside an already-selected folder left out.
    private var effectiveSelection: [URL] = []

    /// Categories whose scan hasn't finished yet.
    var pendingCount: Int { isScanning ? CleanupCategory.allCases.count - results.count : 0 }

    var needsFullDiskAccess: Bool {
        results.values.contains(where: \.needsFullDiskAccess)
    }

    func state(of category: CleanupCategory) -> CheckState {
        states[category] ?? .none
    }

    func isSelected(_ item: FoundItem) -> Bool {
        selected.contains(item.url)
    }

    // MARK: Selection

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

    // MARK: Derived values

    private func rebuildIndex() {
        var index: [URL: FoundItem] = [:]
        var owner: [URL: CleanupCategory] = [:]
        for category in CleanupCategory.allCases {
            for item in results[category]?.items ?? [] where index[item.url] == nil {
                index[item.url] = item
                owner[item.url] = category
            }
        }
        itemIndex = index
        categoryOf = owner
        totalFound = Self.outermost(Array(index.keys)).reduce(0) { $0 + (index[$1]?.size ?? 0) }
        recomputeSelection()
    }

    private func recomputeSelection() {
        let live = selected.filter { itemIndex[$0] != nil }
        effectiveSelection = Self.outermost(Array(live))
        selectedSize = effectiveSelection.reduce(0) { $0 + (itemIndex[$1]?.size ?? 0) }
        selectedCount = effectiveSelection.count
        selectionIncludesPermanent = effectiveSelection.contains { categoryOf[$0]?.deletesPermanently == true }

        var newStates: [CleanupCategory: CheckState] = [:]
        for (category, result) in results where !result.items.isEmpty {
            let picked = result.items.reduce(0) { $0 + (selected.contains($1.url) ? 1 : 0) }
            newStates[category] = picked == 0 ? .none : picked == result.items.count ? .all : .some
        }
        states = newStates
    }

    /// Drops any URL inside a folder that's also in the list, so nested items
    /// (a big file inside an old download folder) count and clean once.
    static func outermost(_ urls: [URL]) -> [URL] {
        let paths = Set(urls.map(\.path))
        return urls.filter { url in
            var path = Substring(url.path)
            while let slash = path.lastIndex(of: "/"), slash != path.startIndex {
                path = path[..<slash]
                if paths.contains(String(path)) { return false }
            }
            return true
        }
    }

    // MARK: Scanning and cleaning

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        hasScanned = true
        results = [:]
        selected = []
        removed = []
        freeSpace = Scanner.freeSpace()
        let context = ScanContext(fullAccess: Access.hasFullDiskAccess())

        await withTaskGroup(of: (CleanupCategory, ScanResult).self) { group in
            for category in CleanupCategory.allCases {
                group.addTask {
                    var result = Scanner.scan(category, context: context)
                    result.items.sort { $0.size > $1.size } // sorted once, not on every redraw
                    return (category, result)
                }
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
        // Never remove every copy of a duplicate: if its kept original is also
        // being cleaned (say, as an old download), leave the copy alone.
        let chosen = Set(effectiveSelection)
        var keptDuplicates = 0
        let work: [(item: FoundItem, removal: Scanner.Removal)] = effectiveSelection.compactMap { url in
            guard let item = itemIndex[url] else { return nil }
            if let keeper = item.keeper, chosen.contains(keeper) {
                keptDuplicates += 1
                return nil
            }
            let removal: Scanner.Removal = switch categoryOf[url] {
            case .trash: .deleteForGood
            case .simulators: .deleteSimulator
            default: .moveToTrash
            }
            return (item, removal)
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
        let cleanedPaths = Set(cleaned.map(\.path))
        var updated = results
        for category in updated.keys {
            updated[category]?.items.removeAll { cleaned.contains($0.url) || Self.isInside($0.url, anyOf: cleanedPaths) }
        }
        results = updated
        freeSpace = Scanner.freeSpace()

        var message = "Freed \(outcome.freed.formattedBytes)"
        if outcome.failed > 0 {
            message += ". Skipped \(outcome.failed) item\(outcome.failed == 1 ? "" : "s") that were in use or protected"
        }
        if keptDuplicates > 0 {
            message += ". Kept \(keptDuplicates) duplicate\(keptDuplicates == 1 ? "" : "s") whose original was also cleaned"
        }
        statusMessage = message
    }

    private static func isInside(_ url: URL, anyOf paths: Set<String>) -> Bool {
        var path = Substring(url.path)
        while let slash = path.lastIndex(of: "/"), slash != path.startIndex {
            path = path[..<slash]
            if paths.contains(String(path)) { return true }
        }
        return false
    }
}
