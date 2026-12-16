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
                VStack(spacing: 0) {
                    ForEach(Array(CleanupCategory.allCases.enumerated()), id: \.element) { index, category in
                        CategoryRow(
                            category: category,
                            result: model.results[category],
                            isSelected: model.selected.contains(category),
                            isScanning: model.isScanning,
                            toggle: { model.toggle(category) }
                        )
                        .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                        Divider()
                    }
                }
            }
            footer
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 500, idealHeight: 540)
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
                 ? "Items in the Trash will be deleted for good. Everything else goes to the Trash."
                 : "Files go to the Trash, so you can undo until you empty it.")
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.isCleaning ? "Cleaning" : "Ready to clean")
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
            .disabled(model.isScanning || model.isCleaning || model.selectedSize == 0)
        }
        .padding(16)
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

private struct CategoryRow: View {
    let category: CleanupCategory
    let result: ScanResult?
    let isSelected: Bool
    let isScanning: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { isSelected }, set: { _ in toggle() }))
                .toggleStyle(.checkbox)
                .labelsHidden()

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
                .frame(minWidth: 80, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .contextMenu {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([category.folder])
            }
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if let result {
            if result.needsFullDiskAccess {
                Label("No access", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Text(result.size.formattedBytes)
                    .monospacedDigit()
            }
        } else if isScanning {
            ProgressView().controlSize(.small)
        } else {
            Text("Zero KB").foregroundStyle(.secondary)
        }
    }
}
