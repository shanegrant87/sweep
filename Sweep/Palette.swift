import AppKit
import SwiftUI

/// Status text colors that stay readable on their tinted pills. The system
/// orange, green, and blue are too light for small text in light mode, so
/// light mode uses darker shades.
extension Color {
    static let warningText = adaptive(light: NSColor(srgbRed: 0.66, green: 0.33, blue: 0.0, alpha: 1), dark: .systemOrange)
    static let successText = adaptive(light: NSColor(srgbRed: 0.11, green: 0.47, blue: 0.20, alpha: 1), dark: .systemGreen)
    static let infoText = adaptive(light: NSColor(srgbRed: 0.0, green: 0.33, blue: 0.75, alpha: 1), dark: .systemBlue)

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

/// Finder icons are slow to look up, so files share one icon per type.
/// Apps keep their own icons.
@MainActor
enum IconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for url: URL) -> NSImage {
        let ext = url.pathExtension.lowercased()
        let key = ext == "app" ? url.path : (url.hasDirectoryPath ? "folder:" : "file:") + ext
        if let cached = cache[key] { return cached }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache[key] = image
        return image
    }
}

/// A checkbox that can also show a mixed state, with a VoiceOver label and value.
struct Checkbox: View {
    let state: CheckState
    let label: String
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
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityAddTraits(.isToggle)
    }

    private var symbol: String {
        switch state {
        case .none: "square"
        case .some: "minus.square.fill"
        case .all: "checkmark.square.fill"
        }
    }

    private var value: String {
        switch state {
        case .none: "Not selected"
        case .some: "Partly selected"
        case .all: "Selected"
        }
    }
}

/// The arrow that opens and closes a row, labeled for VoiceOver.
struct DisclosureArrow: View {
    let isExpanded: Bool
    let isVisible: Bool
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 12)
                .opacity(isVisible ? 1 : 0)
        }
        .buttonStyle(.plain)
        .disabled(!isVisible)
        .accessibilityHidden(!isVisible)
        .accessibilityLabel(isExpanded ? "Hide details for \(name)" : "Show details for \(name)")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

/// The tinted square behind each row's symbol. Decorative, so VoiceOver skips it.
struct SymbolTile: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14))
            .foregroundStyle(Color.accentColor)
            .frame(width: 28, height: 28)
            .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
            .accessibilityHidden(true)
    }
}
