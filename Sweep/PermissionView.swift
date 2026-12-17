import SwiftUI

/// First-launch screen that asks for Full Disk Access once, instead of
/// letting macOS ask about each protected folder separately.
struct PermissionView: View {
    let onGranted: () -> Void
    let onContinueLimited: () -> Void
    @State private var granted = Access.hasFullDiskAccess()

    private let covers: [(symbol: String, text: String)] = [
        ("folder", "Desktop, Documents, and Downloads"),
        ("trash", "Trash"),
        ("paperclip", "Mail attachments"),
        ("iphone", "iPhone and iPad backups"),
        ("lock", "Privacy permissions check"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 24))
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                .padding(.bottom, 12)
                .accessibilityHidden(true)

            Text("Give Sweep access in one step")
                .font(.system(size: 20, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Turning on Full Disk Access covers everything below at once, so macOS won't ask about each folder.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
                .padding(.bottom, 14)

            ForEach(covers, id: \.text) { item in
                HStack(spacing: 10) {
                    Image(systemName: "checkmark").foregroundStyle(Color.successText)
                    Image(systemName: item.symbol).foregroundStyle(.secondary).frame(width: 18)
                    Text(item.text)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.text)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("1. Click Open Settings")
                Text("2. Turn on Sweep in the list")
                Text("3. Click Quit and Reopen when macOS asks")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .padding(.vertical, 16)

            if granted {
                Label("Access granted", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.successText)
            } else {
                HStack(spacing: 10) {
                    Button("Open Settings", action: Access.openFullDiskAccessSettings)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                    Button("Continue with limited access", action: onContinueLimited)
                }
                Text("Limited access skips protected folders, so there are no pop-ups. You'll see this again next time until access is on, or choose Sweep > Full Disk Access.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 10)
            }
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(minWidth: 620, idealWidth: 680, minHeight: 560, idealHeight: 720, alignment: .topLeading)
        .task {
            // Already on (the first check at launch can come back early): skip ahead.
            if Access.hasFullDiskAccess() {
                onGranted()
                return
            }
            // Notice the switch being turned on, then move on.
            while !Task.isCancelled {
                if Access.hasFullDiskAccess() {
                    granted = true
                    try? await Task.sleep(for: .seconds(1))
                    onGranted()
                    return
                }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }
}
