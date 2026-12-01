import ServiceManagement
import SwiftUI

/// Launch agents, launch daemons and app login items: what starts with your Mac or runs in the
/// background. Only items in your own Library folder can be checked and moved to the Trash.
struct StartupItemsView: View {
    @Bindable var model: ApplicationsViewModel
    let operations: FileOperationsModel

    var body: some View {
        Group {
            switch model.startupState {
            case .idle, .loading:
                ProgressView("Looking for startup items…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView("Couldn't Check Startup Items", systemImage: "exclamationmark.triangle", description: Text(message))
            case .loaded where model.startupItems.isEmpty:
                ContentUnavailableView {
                    Label("No Startup Items Found", systemImage: "checkmark.circle")
                } description: {
                    Text("MacCare didn't find launch agents or app login items, other than the ones that come with macOS. System Settings lists apps that open at login.")
                } actions: {
                    Button("Open Login Items Settings…") { SMAppService.openSystemSettingsLoginItems() }
                }
            case .loaded:
                VStack(spacing: 0) {
                    header
                    Divider()
                    list
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !operations.selection.isEmpty {
                SelectionBar(selection: operations.selection) { operations.reviewSelectionForTrash() }
            }
        }
    }

    private var header: some View {
        let broken = model.brokenStartupItems.count
        // No vertical fixedSize in this header: measuring the window's minimum size offers a very
        // narrow width, and a fixed-height footnote then forces a window taller than the screen,
        // pushing the top of the list under the toolbar (as Cleanup History once did).
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(model.startupItems.count.formatted()) startup \(model.startupItems.count == 1 ? "item" : "items")")
                    .font(.title3.weight(.semibold))
                if broken > 0 {
                    Label("\(broken.formatted()) broken", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .help("Their program is gone, usually because the app they came with was deleted.")
                }
                Spacer()
                Button("Open Login Items Settings…") { SMAppService.openSystemSettingsLoginItems() }
                    .help("Turn items on or off, and see apps that open at login")
            }
            Text("What starts when you log in or runs in the background, other than parts of macOS. MacCare can't see which ones you've allowed, or the apps that open at login: System Settings shows both, under General > Login Items.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            if !model.startupUnreadableFolders.isEmpty {
                Text("MacCare couldn't read \(ListFormatter.localizedString(byJoining: model.startupUnreadableFolders)), so items there aren't listed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var list: some View {
        let selection = operations.selection
        return List {
            ForEach(model.startupGroups, id: \.scope) { group in
                Section {
                    ForEach(group.items) { item in
                        StartupRow(item: item, isChecked: item.canMoveToTrash ? selection.binding(for: item.selectedItem) : nil)
                            .contextMenu {
                                Button("Reveal in Finder") { operations.revealInFinder([item.url]) }
                                if item.canMoveToTrash {
                                    FileContextMenu(items: [item.selectedItem], operations: operations, showsCheckActions: false) {}
                                }
                            }
                    }
                } header: {
                    Text(group.scope.title)
                } footer: {
                    Text(group.scope.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.inset)
    }
}

private struct StartupRow: View {
    let item: StartupItem
    /// `nil` for items MacCare can't move.
    let isChecked: Binding<Bool>?

    var body: some View {
        let row = HStack(spacing: 8) {
            if let isChecked {
                SelectionCheckbox(isOn: isChecked, name: item.url.lastPathComponent)
            } else {
                Color.clear.frame(width: 16, height: 16)
            }
            Image(systemName: item.scope == .app ? "app.badge" : "gearshape.2")
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .lineLimit(1)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(item.isBroken ? .orange : .secondary)
                    .lineLimit(2)
            }
            .help(item.programPath.map { "\(item.path)\nStarts \($0)" } ?? item.path)
            Spacer(minLength: 12)
            if item.isBroken {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("The program it starts is gone")
                    .accessibilityHidden(true)
            }
        }

        if let isChecked {
            row.checkableRow(isChecked: isChecked)
        } else {
            row
                .accessibilityElement(children: .combine)
        }
    }

    /// The app's name when the item is clearly the app's, otherwise the item's own label.
    private var title: String {
        guard let owner = item.ownerName, item.ownerMatch != .developer else { return item.label }
        return owner
    }

    private var details: String {
        var parts: [String] = []
        if title != item.label { parts.append(item.label) }
        if item.ownerMatch == .developer, let owner = item.ownerName { parts.append("By the developer of \(owner)") }
        if item.isBroken { parts.append("Program missing") }
        if item.isDisabled { parts.append("Turned off in its file") }
        if item.runsAtLoad { parts.append(item.scope == .system ? "Starts with your Mac" : "Starts at login") }
        if item.keepsRunning { parts.append("Kept running") }
        return parts.joined(separator: " · ")
    }
}
