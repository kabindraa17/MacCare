import AppKit
import ServiceManagement
import SwiftUI

/// How background items and apps are signed and where they run from, and macOS's own protections.
/// Every finding is a fact MacCare checked. It isn't an antivirus and never calls anything malware.
struct SecurityCheckView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let model = appState.security
        let operations = appState.securityFiles

        Group {
            switch model.phase {
            case .idle, .checking where model.checkedAt == nil:
                checkingView(model)
            case .checking, .loaded:
                SecurityResultsView(model: model, operations: operations) { app in
                    appState.applications.mode = .installed
                    appState.applications.usageFilter = .all
                    appState.applications.selectedAppID = app.id
                    appState.selection = .applications
                }
            }
        }
        .fileOperations(operations)
        .navigationTitle("Security Check")
        .toolbar {
            ToolbarItemGroup {
                if model.isChecking, model.checkedAt != nil {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Checking")
                }
                Button("Check Again", systemImage: "arrow.clockwise") { model.startCheck() }
                    .disabled(model.isChecking || model.deepCheck != nil)
                    .help("Check startup items, apps and protections again")
            }
        }
        .task { model.checkIfNeeded() }
    }

    private func checkingView(_ model: SecurityCheckViewModel) -> some View {
        VStack(spacing: 12) {
            if case .checking(let done, let total) = model.phase, total > 0 {
                AnimationView(animation: .securityCheck, size: 84)
                ProgressView(value: Double(done), total: Double(total)) {
                    Text("Checking signatures…")
                } currentValueLabel: {
                    Text("\(done.formatted()) of \(total.formatted())")
                        .monospacedDigit()
                }
                .frame(maxWidth: 320)
            } else {
                LoadingView("Finding startup items and apps…", animation: .securityCheck)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct SecurityResultsView: View {
    @Bindable var model: SecurityCheckViewModel
    let operations: FileOperationsModel
    let showInApplications: (InstalledApp) -> Void

    var body: some View {
        List {
            Section {
                header
                    .listRowSeparator(.hidden)
                ProtectionGrid(protections: model.protections)
                    .listRowSeparator(.hidden)
            }

            ForEach(SecurityLevel.allCases.reversed()) { level in
                let items = model.items(at: level)
                if !items.isEmpty {
                    Section {
                        if level == .normal {
                            DisclosureGroup("\(items.count.formatted()) \(items.count == 1 ? "item" : "items")") {
                                rows(items)
                            }
                            .accessibilityIdentifier("security.normalItems")
                        } else {
                            rows(items)
                        }
                    } header: {
                        Label {
                            Text("\(level.title) (\(items.count.formatted()))")
                        } icon: {
                            Image(systemName: level.systemImage).foregroundStyle(level.tint)
                        }
                            .accessibilityIdentifier("security.section.\(level.id)")
                    } footer: {
                        Text(level.explanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            appsSection
        }
        .listStyle(.inset)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !operations.selection.isEmpty {
                SelectionBar(selection: operations.selection) { operations.reviewSelectionForTrash() }
            }
        }
    }

    private var header: some View {
        let attention = model.attentionCount
        let unusual = model.unusualCount
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(summary(attention: attention, unusual: unusual))
                    .font(.title3.weight(.semibold))
                    .accessibilityIdentifier("security.summary")
                Spacer()
                Button("Open Login Items Settings…") { SMAppService.openSystemSettingsLoginItems() }
                    .help("Turn background items on or off")
            }
            Text("MacCare checks who signed each startup item and app, and where they run from. It isn't an antivirus: it can't tell whether something is malware, and it doesn't look inside your files. A finding is a reason to look, not proof of a problem.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !model.unreadableFolders.isEmpty {
                Text("MacCare couldn't read \(ListFormatter.localizedString(byJoining: model.unreadableFolders)), so items there aren't listed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let checkedAt = model.checkedAt {
                Text("Checked \(checkedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }

    private func summary(attention: Int, unusual: Int) -> String {
        switch (attention, unusual) {
        case (0, 0): "Nothing stands out"
        case (0, _): "\(unusual.formatted()) unusual \(unusual == 1 ? "item" : "items")"
        case (_, 0): "\(attention.formatted()) \(attention == 1 ? "item needs" : "items need") attention"
        default: "\(attention.formatted()) \(attention == 1 ? "item needs" : "items need") attention, \(unusual.formatted()) unusual"
        }
    }

    @ViewBuilder
    private func rows(_ items: [BackgroundItemCheck]) -> some View {
        let selection = operations.selection
        ForEach(items) { check in
            BackgroundItemRow(
                check: check,
                isChecked: check.item.canMoveToTrash ? selection.binding(for: check.item.selectedItem) : nil
            )
            .contextMenu {
                Button("Quick Look") { operations.toggleQuickLook([check.item.url]) }
                Button("Reveal in Finder") { operations.revealInFinder([check.item.url]) }
                if let program = programURL(check) {
                    Button("Reveal Program in Finder") { operations.revealInFinder([program]) }
                }
                Divider()
                Button("Copy Path") { operations.copyPaths([check.item.url]) }
                if check.item.canMoveToTrash {
                    Divider()
                    Button("Move to Trash…", role: .destructive) { operations.reviewTrash([check.item.selectedItem]) }
                }
            }
        }
    }

    private func programURL(_ check: BackgroundItemCheck) -> URL? {
        let path: String? = switch check.launch {
        case .program(let path), .script(_, let path): path
        case .command, .none: nil
        }
        guard let path, path.hasPrefix("/"), check.item.programState != .missing else { return nil }
        return URL(filePath: path)
    }

    @ViewBuilder
    private var appsSection: some View {
        Section {
            if let progress = model.deepCheck {
                HStack {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                        Text("Checking every file in \(progress.total.formatted()) \(progress.total == 1 ? "app" : "apps")…")
                    } currentValueLabel: {
                        Text("\(progress.done.formatted()) of \(progress.total.formatted())")
                            .monospacedDigit()
                    }
                    Button("Stop") { model.cancelDeepCheck() }
                }
            }
            let apps = model.listedApps
            if apps.isEmpty {
                Text(model.appChecks.isEmpty ? "No apps found." : "All \(model.appChecks.count.formatted()) apps are signed by Apple, the App Store or a developer.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("security.appsSummary")
            }
            ForEach(apps) { check in
                AppCheckRow(check: check)
                    .contextMenu {
                        Button("Check Every File") { model.startDeepCheck([check.app]) }
                            .disabled(model.deepCheck != nil || model.isChecking)
                        Button("Show in Applications") { showInApplications(check.app) }
                        Divider()
                        Button("Reveal in Finder") { operations.revealInFinder([check.app.url]) }
                    }
            }
        } header: {
            HStack {
                Text("Apps (\(model.flaggedAppCount.formatted()) of \(model.appChecks.count.formatted()) stand out)")
                Spacer()
                Toggle("Show All Apps", isOn: $model.showsAllApps)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                Button("Check Every File…") { model.startDeepCheck(model.appChecks.map(\.app)) }
                    .disabled(model.deepCheck != nil || model.isChecking || model.appChecks.isEmpty)
                    .help("Also check every file inside each app, not only its program. This can take several minutes.")
            }
        } footer: {
            Text("The first check reads each app's program. Checking every file finds changes anywhere in an app, but takes longer. Without the network, MacCare can't confirm whether Apple notarized an app, so it only mentions notarization when it can.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct ProtectionGrid: View {
    let protections: [ProtectionStatus]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
            ForEach(protections) { status in
                ProtectionCard(status: status)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct ProtectionCard: View {
    let status: ProtectionStatus

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: status.kind.systemImage)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(status.kind.title)
                    .fontWeight(.medium)
                Text(status.stateTitle)
                    .foregroundStyle(tint)
                if let detail = status.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if status.state != .on, let url = status.kind.settingsURL {
                    Button("Open Settings…") { NSWorkspace.shared.open(url) }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
        .help(status.state == .unknown ? "\(status.kind.explanation) macOS doesn't let MacCare check this from inside the App Sandbox." : status.kind.explanation)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("security.protection.\(status.kind.rawValue)")
    }

    private var tint: Color {
        switch status.state {
        case .on: .green
        case .off: .orange
        case .unknown: .secondary
        }
    }
}

private struct BackgroundItemRow: View {
    let check: BackgroundItemCheck
    /// `nil` for items MacCare can't move.
    let isChecked: Binding<Bool>?

    var body: some View {
        let row = HStack(alignment: .top, spacing: 8) {
            if let isChecked {
                SelectionCheckbox(isOn: isChecked, name: check.item.url.lastPathComponent)
            } else {
                Color.clear.frame(width: 16, height: 16)
            }
            Image(systemName: check.level.systemImage)
                .foregroundStyle(check.level.tint)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .lineLimit(1)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                ForEach(check.reasons, id: \.self) { reason in
                    ReasonView(reason: reason, showsExplanation: check.level > .normal)
                }
            }
            .help(helpText)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)

        if let isChecked {
            row.checkableRow(isChecked: isChecked)
        } else {
            row.accessibilityElement(children: .combine)
        }
    }

    private var title: String {
        check.ownerName ?? check.item.label
    }

    private var details: String {
        var parts: [String] = []
        if title != check.item.label { parts.append(check.item.label) }
        switch check.launch {
        case .program:
            if let signature = check.signature, check.item.programState != .missing { parts.append(signature.summary) }
        case .script(let interpreter, let path):
            parts.append("Runs \((path as NSString).lastPathComponent) with \((interpreter as NSString).lastPathComponent)")
        case .command(let interpreter, _):
            parts.append("Runs a command with \((interpreter as NSString).lastPathComponent)")
        case .none:
            break
        }
        parts.append(check.item.scope.shortTitle)
        return parts.joined(separator: " · ")
    }

    private var helpText: String {
        var lines = [check.item.path]
        switch check.launch {
        case .program(let path): lines.append("Starts \(path)")
        case .script(let interpreter, let path): lines.append("Runs \(path) with \(interpreter)")
        case .command(let interpreter, let text): lines.append("Runs with \(interpreter): \(text)")
        case .none: break
        }
        return lines.joined(separator: "\n")
    }
}

private struct ReasonView: View {
    let reason: SecurityReason
    let showsExplanation: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label {
                Text(reason.title)
                    .foregroundStyle(reason.level.textTint)
            } icon: {
                Image(systemName: reason.level.systemImage)
                    .foregroundStyle(reason.level.tint)
            }
            .font(.callout)
            .labelStyle(ReasonLabelStyle())
            if showsExplanation && reason.level > .normal {
                Text(reason.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 18)
            }
        }
        .help(reason.explanation)
    }
}

/// A small icon before the text, aligned to its first line.
private struct ReasonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            configuration.icon
                .font(.caption2)
                .frame(width: 14)
            configuration.title
        }
    }
}

private struct AppCheckRow: View {
    let check: AppCheck

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: check.app.path))
                .resizable()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(check.app.name)
                    .lineLimit(1)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                ForEach(check.reasons, id: \.self) { reason in
                    ReasonView(reason: reason, showsExplanation: true)
                }
                if let origin = check.origin?.description {
                    Text(origin)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: check.level.systemImage)
                .foregroundStyle(check.level.tint)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .help(check.app.path)
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        var parts = [check.signature.summary]
        if check.isDeep { parts.append("Every file checked") }
        return parts.joined(separator: " · ")
    }
}

extension SecurityLevel {
    /// For icons.
    var tint: Color {
        switch self {
        case .attention: .orange
        case .unusual: .yellow
        case .normal: .green
        }
    }

    /// For text, which yellow is too light for.
    var textTint: Color {
        switch self {
        case .attention: .orange
        case .unusual: .primary
        case .normal: .secondary
        }
    }
}

extension StartupItem.Scope {
    /// A few words for a row's details.
    var shortTitle: String {
        switch self {
        case .user: "In your Library folder"
        case .allUsers: "For all users"
        case .system: "Runs as the system"
        case .app: "Inside an app"
        }
    }
}
