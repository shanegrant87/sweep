import Foundation
import Observation

@MainActor
@Observable
final class SweepModel {
    var results: [CleanupCategory: ScanResult] = [:]
    var selected: Set<CleanupCategory> = Set(CleanupCategory.allCases.filter(\.selectedByDefault))
    var isScanning = false
    var isCleaning = false
    var freeSpace: Int64 = 0
    var statusMessage: String?

    var totalFound: Int64 { results.values.reduce(0) { $0 + $1.size } }

    var selectedSize: Int64 {
        selected.reduce(0) { $0 + (results[$1]?.size ?? 0) }
    }

    var selectionIncludesTrash: Bool {
        selected.contains(.trash) && (results[.trash]?.items.isEmpty == false)
    }

    var needsFullDiskAccess: Bool {
        results.values.contains(where: \.needsFullDiskAccess)
    }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        results = [:]
        freeSpace = Scanner.freeSpace()

        await withTaskGroup(of: (CleanupCategory, ScanResult).self) { group in
            for category in CleanupCategory.allCases {
                group.addTask { (category, Scanner.scan(category)) }
            }
            for await (category, result) in group {
                results[category] = result
            }
        }
        isScanning = false
    }

    func clean() async {
        let work = selected.compactMap { category in
            results[category].map { (category, $0) }
        }
        guard !work.isEmpty else { return }
        isCleaning = true
        let outcome = await Task.detached { Scanner.clean(work) }.value
        isCleaning = false

        var message = "Freed \(outcome.freed.formattedBytes)"
        if outcome.failed > 0 {
            message += ". \(outcome.failed) item\(outcome.failed == 1 ? "" : "s") were in use or protected and were skipped"
        }
        statusMessage = message
        await scan()
    }

    func toggle(_ category: CleanupCategory) {
        if selected.contains(category) {
            selected.remove(category)
        } else {
            selected.insert(category)
        }
    }
}
