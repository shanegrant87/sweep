import SwiftUI

@MainActor
@Observable
final class HealthModel {
    var checks: [HealthCheckKind: HealthCheck] = [:]
    var expanded: Set<HealthCheckKind> = []
    var isRunning = false
    var lastChecked: Date?

    var warningCount: Int { checks.values.filter { $0.status == .warn }.count }

    func run() async {
        guard !isRunning else { return }
        isRunning = true
        checks = [:]
        let fullAccess = Access.hasFullDiskAccess()
        await withTaskGroup(of: (HealthCheckKind, HealthCheck).self) { group in
            for kind in HealthCheckKind.allCases {
                group.addTask { (kind, HealthChecks.run(kind, fullAccess: fullAccess)) }
            }
            for await (kind, check) in group {
                checks[kind] = check
            }
        }
        isRunning = false
        lastChecked = Date()
    }

    func perform(_ action: HealthAction) {
        if case .rebuildSpotlight = action.kind {
            guard Spotlight.rebuildIndex() else { return } // cancelled at the password prompt
            checks[.spotlight] = HealthCheck(
                status: .info,
                statusText: "Rebuilding",
                action: nil,
                details: [HealthDetail(
                    title: "Spotlight is rebuilding its index",
                    subtitle: "This can take up to an hour. Apps show up in search as it goes."
                )]
            )
            return
        }
        HealthActions.perform(action)
        if case .trash = action.kind {
            Task {
                let fullAccess = Access.hasFullDiskAccess()
                checks[.loginItems] = await Task.detached { HealthChecks.run(.loginItems, fullAccess: fullAccess) }.value
            }
        }
    }

    func toggleExpanded(_ kind: HealthCheckKind) {
        if expanded.contains(kind) { expanded.remove(kind) } else { expanded.insert(kind) }
    }
}

struct HealthView: View {
    @State private var model = HealthModel()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(HealthCheckKind.allCases) { kind in
                        HealthRow(kind: kind, model: model)
                    }
                }
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                Text("Read only checks open the right place to make changes. Sweep only removes leftovers from deleted apps.")
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(minWidth: 620, idealWidth: 680, minHeight: 560, idealHeight: 720)
        .task { await model.run() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Health check")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(headline)
                    .font(.system(size: 24, weight: .semibold))
                Text(checkedText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await model.run() }
            } label: {
                Label("Check again", systemImage: "arrow.clockwise")
            }
            .disabled(model.isRunning)
        }
        .padding(16)
    }

    private var headline: String {
        if model.isRunning && model.checks.count < HealthCheckKind.allCases.count && model.warningCount == 0 {
            return "Checking"
        }
        switch model.warningCount {
        case 0: return "Everything looks good"
        case 1: return "1 thing to look at"
        case let n: return "\(n) things to look at"
        }
    }

    private var checkedText: String {
        if model.isRunning { return "Checking updates can take a minute" }
        guard let date = model.lastChecked else { return " " }
        return "Checked " + date.formatted(.relative(presentation: .named))
    }
}

private struct HealthRow: View {
    let kind: HealthCheckKind
    let model: HealthModel

    private var check: HealthCheck? { model.checks[kind] }
    private var isExpanded: Bool { model.expanded.contains(kind) }
    private var hasDetails: Bool { !(check?.details.isEmpty ?? true) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12)
                    .opacity(hasDetails ? 1 : 0)

                Image(systemName: kind.symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(kind.title).fontWeight(.medium)
                        if kind.isReadOnly { ReadOnlyTag() }
                    }
                    Text(kind.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if let check {
                    StatusPill(status: check.status, text: check.statusText)
                    if let action = check.action {
                        Button(action.label) { model.perform(action) }
                            .controlSize(.small)
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture { if hasDetails { model.toggleExpanded(kind) } }

            if isExpanded, let check {
                ForEach(check.details) { detail in
                    DetailRow(detail: detail) { model.perform($0) }
                }
            }
            Divider().padding(.leading, 16)
        }
    }
}

private struct DetailRow: View {
    let detail: HealthDetail
    let perform: (HealthAction) -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(detail.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subtitle = detail.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(detail.isWarning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .lineLimit(2)
                }
            }
            Spacer()
            if let action = detail.action {
                Button(action.label) { perform(action) }
                    .controlSize(.small)
            }
        }
        .padding(.leading, 66)
        .padding(.trailing, 16)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.03))
    }
}

private struct ReadOnlyTag: View {
    var body: some View {
        Label("Read only", systemImage: "eye")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.15), in: Capsule())
    }
}

private struct StatusPill: View {
    let status: HealthStatus
    let text: String

    private var color: Color {
        switch status {
        case .ok: .green
        case .warn: .orange
        case .info: .accentColor
        case .none: .secondary
        }
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
    }
}
