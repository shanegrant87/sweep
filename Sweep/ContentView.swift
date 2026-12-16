import AppKit
import SwiftUI

struct ContentView: View {
    @State private var model = SweepModel()
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(CategoryGroup.allCases, id: \.self) { group in
                        Section {
                            ForEach(CleanupCategory.allCases.filter { $0.group == group }) { category in
                                CategorySection(category: category, model: model)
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
        .task { await model.scan() }
        .confirmationDialog(
            "Clean \(model.selectedSize.formattedBytes)?",
            isPresented: $confirming
        ) {
            Button(model.selectionIncludesTrash ? "Clean" : "Move to Trash", role: .destructive) {
                Task { await model.clean() }
            }
        } message: {
            Text(model.selectionIncludesTrash
                 ? "\(itemCount). Items already in the Trash will be deleted for good. Everything else goes to the Trash."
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
                Text("of \(model.totalFound.formattedBytes) found, \(model.freeSpace.formattedBytes) free on disk")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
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
                    .foregroundStyle(.green)
                Text(message)
            } else {
                Image(systemName: "info.circle")
                Text("Files go to the Trash, so you can undo until you empty it.")
            }
            Spacer()
            if model.needsFullDiskAccess {
                Button("Grant Full Disk Access") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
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
    }
}

private struct CategorySection: View {
    let category: CleanupCategory
    let model: SweepModel

    private var result: ScanResult? { model.results[category] }
    private var isExpanded: Bool { model.expanded.contains(category) }
    private var hasItems: Bool { !(result?.items.isEmpty ?? true) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    model.toggleExpanded(category)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12)
                        .opacity(hasItems ? 1 : 0)
                }
                .buttonStyle(.plain)
                .disabled(!hasItems)

                Checkbox(state: model.state(of: category)) { model.toggle(category) }
                    .disabled(!hasItems)

                Image(systemName: category.symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))

                VStack(alignment: .leading, spacing: 1) {
                    Text(category.title).fontWeight(.medium)
                    Text(category.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                trailing
                    .frame(minWidth: 90, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .onTapGesture { if hasItems { model.toggleExpanded(category) } }
            .contextMenu {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([category.folders[0]])
                }
            }

            if isExpanded, let items = result?.items {
                ForEach(items.sorted { $0.size > $1.size }) { item in
                    ItemRow(item: item, isSelected: model.selected.contains(item.url)) {
                        model.toggle(item)
                    }
                }
            }
            Divider().padding(.leading, 16)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if let result {
            if result.needsFullDiskAccess && result.items.isEmpty {
                Label("No access", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if category.group == .review {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(result.size.formattedBytes).monospacedDigit()
                    Text("\(result.items.count) item\(result.items.count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(result.size.formattedBytes).monospacedDigit()
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }
}

private struct ItemRow: View {
    let item: FoundItem
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Checkbox(state: isSelected ? .all : .none, action: toggle)
                .padding(.leading, 38)
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                .resizable()
                .frame(width: 18, height: 18)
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
            Spacer()
            Text(item.size.formattedBytes)
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .contextMenu {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
        }
    }
}

/// A checkbox that can also show a mixed state.
private struct Checkbox: View {
    let state: CheckState
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(state == .none ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
    }

    private var symbol: String {
        switch state {
        case .none: "square"
        case .some: "minus.square.fill"
        case .all: "checkmark.square.fill"
        }
    }
}
