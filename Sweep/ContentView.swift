import AppKit
import SwiftUI

struct ContentView: View {
    let model: SweepModel
    @Environment(AppState.self) private var appState
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                // Item rows sit directly in the lazy stack, so a row with
                // thousands of files only draws what's on screen.
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(CategoryGroup.allCases, id: \.self) { group in
                        Section {
                            ForEach(CleanupCategory.allCases.filter { $0.group == group }) { category in
                                CategoryRow(category: category, model: model)
                                if model.expanded.contains(category), let items = model.results[category]?.items {
                                    ForEach(items) { item in
                                        ItemRow(item: item, isSelected: model.isSelected(item)) {
                                            model.toggle(item)
                                        }
                                    }
                                }
                                Divider().padding(.leading, 16)
                            }
                        } header: {
                            GroupHeader(group: group)
                        }
                    }
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 620, idealWidth: 680, minHeight: 560, idealHeight: 720)
        .onAppear {
            // The model outlives tab switches, so only the first visit scans.
            if !model.hasScanned { Task { await model.scan() } }
        }
        .confirmationDialog(
            "Clean \(model.selectedSize.formattedBytes)?",
            isPresented: $confirming
        ) {
            Button(model.selectionIncludesPermanent ? "Clean" : "Move to Trash", role: .destructive) {
                Task { await model.clean() }
            }
        } message: {
            Text(model.selectionIncludesPermanent
                 ? "\(itemCount). Items already in the Trash and unused simulators are deleted for good. Everything else goes to the Trash."
                 : "\(itemCount) will go to the Trash, so you can undo until you empty it.")
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(model.selectedSize.formattedBytes)
                    .font(.system(size: 28, weight: .semibold))
                    .contentTransition(.numericText())
                    .animation(.default, value: model.selectedSize)
                    .accessibilityLabel("\(model.selectedSize.formattedBytes) selected")
                Text("of \(model.totalFound.formattedBytes) found, \(model.freeSpace.formattedBytes) free on disk")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Button {
                model.statusMessage = nil
                Task { await model.scan() }
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .disabled(model.isScanning || model.isCleaning)

            Button {
                confirming = true
            } label: {
                Label("Move to Trash", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(model.isCleaning || model.selectedSize == 0)
        }
        .padding(16)
    }

    private var itemCount: String {
        model.selectedCount == 1 ? "1 item" : "\(model.selectedCount) items"
    }

    private var headline: String {
        if model.isCleaning { return "Cleaning" }
        if model.pendingCount > 0 {
            return "Ready to clean, still scanning \(model.pendingCount) more"
        }
        return "Ready to clean"
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let message = model.statusMessage {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(Color.successText)
                    .accessibilityHidden(true)
                Text(message)
            } else {
                Image(systemName: "info.circle").accessibilityHidden(true)
                Text("Files go to the Trash, so you can undo until you empty it.")
            }
            Spacer()
            if model.needsFullDiskAccess {
                Button("Grant Full Disk Access") {
                    appState.reviewPermissions()
                }
                .buttonStyle(.link)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

private struct GroupHeader: View {
    let group: CategoryGroup

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(group.title).font(.headline)
            Text(group.subtitle).font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct CategoryRow: View {
    let category: CleanupCategory
    let model: SweepModel

    private var result: ScanResult? { model.results[category] }
    private var isExpanded: Bool { model.expanded.contains(category) }
    private var hasItems: Bool { !(result?.items.isEmpty ?? true) }

    var body: some View {
        HStack(spacing: 10) {
            DisclosureArrow(isExpanded: isExpanded, isVisible: hasItems, name: category.title) {
                model.toggleExpanded(category)
            }

            Checkbox(state: model.state(of: category), label: category.title) { model.toggle(category) }
                .disabled(!hasItems)

            SymbolTile(symbol: category.symbol)

            VStack(alignment: .leading, spacing: 1) {
                Text(category.title).fontWeight(.medium)
                Text(category.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)

            Spacer()

            trailing
                .frame(minWidth: 90, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture { if hasItems { model.toggleExpanded(category) } }
        .accessibilityElement(children: .contain)
        .contextMenu {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([category.folders[0]])
            }
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if let result {
            if result.needsFullDiskAccess && result.items.isEmpty {
                Label("No access", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(Color.warningText)
            } else if category.group == .review {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(result.size.formattedBytes).monospacedDigit()
                    Text("\(result.items.count) item\(result.items.count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else {
                Text(result.size.formattedBytes).monospacedDigit()
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Scanning \(category.title)")
        }
    }
}

private struct ItemRow: View {
    let item: FoundItem
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Checkbox(
                state: isSelected ? .all : .none,
                label: "\(item.displayName), \(item.size.formattedBytes)",
                action: toggle
            )
            .padding(.leading, 38)
            Image(nsImage: IconCache.icon(for: item.url))
                .resizable()
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let note = item.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Text(item.size.formattedBytes)
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .accessibilityElement(children: .contain)
        .contextMenu {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
        }
    }
}
