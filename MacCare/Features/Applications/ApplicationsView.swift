import AppKit
import SwiftUI

/// Installed apps and their files, uninstalling, and files left behind by apps that are gone.
struct ApplicationsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var model = appState.applications
        let operations = appState.applicationsFiles

        VStack(spacing: 0) {
            AccessBanner(model: model)
            switch model.mode {
            case .installed:
                InstalledAppsView(model: model, operations: operations)
            case .leftovers:
                LeftoversView(model: model, operations: operations)
            case .startup:
                StartupItemsView(model: model, operations: operations)
            }
        }
        .fileOperations(operations)
        .navigationTitle("Applications")
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search apps")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $model.mode) {
                    ForEach(ApplicationsViewModel.Mode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            ToolbarItemGroup {
                if model.mode == .installed {
                    Picker("Show", selection: $model.usageFilter) {
                        ForEach(AppUsageFilter.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                    .help("Show apps you haven't opened in a while")
                    .accessibilityIdentifier("applications.usageFilter")
                    Picker("Sort By", selection: $model.sortOrder) {
                        ForEach(ApplicationsViewModel.SortOrder.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                    .help("Sort apps")
                }
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await model.load() }
                }
                .disabled(model.appsState == .loading)
                .help("List apps again")
            }
        }
        .task { await model.load() }
        .onChange(of: model.mode) { _, mode in
            if mode == .leftovers && model.leftoversState == .idle { model.loadLeftovers() }
            if mode == .startup && model.startupState == .idle { model.loadStartupItems() }
        }
        .onChange(of: appState.locations.locations) { _, _ in
            Task { await model.load() }
        }
    }
}

/// Explains which folders MacCare still needs, with buttons to grant them.
private struct AccessBanner: View {
    let model: ApplicationsViewModel
    @Environment(AppState.self) private var appState

    var body: some View {
        let access = model.access
        if model.appsState != .idle && model.appsState != .loading && (!access.appsFolderGranted || !access.libraryGranted) {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield")
                        .font(.title3)
                        .foregroundStyle(.blue)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title(access))
                            .fontWeight(.medium)
                        Text(message(access))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 6) {
                        if !access.appsFolderGranted {
                            Button("Allow Applications Folder…") { grant(startingAt: ApplicationsViewModel.applicationsFolder) }
                        }
                        if !access.libraryGranted {
                            Button("Allow Home Folder…") { grant(startingAt: SystemPaths.realHomeDirectory) }
                        }
                    }
                }
                .padding(12)
                Divider()
            }
            .background(.blue.opacity(0.06))
        }
    }

    private func title(_ access: ApplicationsViewModel.Access) -> String {
        switch (access.appsFolderGranted, access.libraryGranted) {
        case (false, false): "MacCare needs access to your Applications and Home folders"
        case (false, true): "MacCare needs access to your Applications folder to uninstall apps"
        default: "MacCare needs access to your Home folder to find app files"
        }
    }

    private func message(_ access: ApplicationsViewModel.Access) -> String {
        var parts: [String] = []
        if !access.appsFolderGranted {
            parts.append("Choose the Applications folder so MacCare can move apps to the Trash.")
        }
        if !access.libraryGranted {
            parts.append("Choose your Home folder so MacCare can find the settings, caches and data apps keep in your Library folder.")
        }
        parts.append("You can remove access any time in Settings.")
        return parts.joined(separator: " ")
    }

    private func grant(startingAt folder: URL) {
        Task {
            await appState.locations.addFolders(startingAt: folder)
            await model.load()
        }
    }
}

// MARK: - Installed apps

private struct InstalledAppsView: View {
    @Bindable var model: ApplicationsViewModel
    let operations: FileOperationsModel

    var body: some View {
        switch model.appsState {
        case .idle:
            LoadingView("Looking for apps…", animation: .applications)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loading where model.apps.isEmpty:
            LoadingView("Looking for apps…", animation: .applications)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message) where model.apps.isEmpty:
            ContentUnavailableView {
                Label("Couldn't List Apps", systemImage: "exclamationmark.triangle")
            } description: {
                Text("\(message) Allow access to it above, then try again.")
            }
        default:
            HSplitView {
                appList
                    .frame(minWidth: 260, idealWidth: 300, maxWidth: 420)
                AppDetailView(model: model, operations: operations)
                    .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var appList: some View {
        let apps = model.visibleApps
        let filter = model.usageFilter
        let now = Date()

        return VStack(spacing: 0) {
            List(apps, selection: $model.selectedAppID) { app in
                AppRow(
                    app: app, size: model.sizes[app.path], isRunning: model.isRunning(app),
                    subtitle: filter == .all ? nil : app.usageDescription(now: now)
                )
            }
            .listStyle(.inset)
            .overlay {
                if apps.isEmpty {
                    if filter == .all || !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                        ContentUnavailableView.search(text: model.searchText)
                    } else if !model.isUsageRecorded {
                        ContentUnavailableView {
                            Label("No Record of App Use", systemImage: "clock.badge.questionmark")
                        } description: {
                            Text("macOS hasn't recorded when your apps were last opened, so MacCare can't tell which ones you don't use. Spotlight keeps this record; it may be turned off.")
                        }
                    } else {
                        ContentUnavailableView {
                            Label("No Unused Apps", systemImage: "checkmark.circle")
                        } description: {
                            Text("You've opened every app \(filter.period), apart from those that come with macOS.")
                        }
                    }
                }
            }
            Divider()
            HStack {
                if filter == .all {
                    Text("\(model.apps.count.formatted()) apps")
                    Spacer()
                    Text(model.totalAppBytes.formattedBytes)
                        .monospacedDigit()
                } else {
                    Text("\(apps.count.formatted()) of \(model.apps.count.formatted()) apps not opened \(filter.period)")
                        .accessibilityIdentifier("applications.unusedSummary")
                    Spacer()
                    Text(model.bytes(of: apps).formattedBytes)
                        .monospacedDigit()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }
}

private struct AppIcon: View {
    let path: String
    var size: CGFloat = 28

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct AppRow: View {
    let app: InstalledApp
    let size: Int64?
    let isRunning: Bool
    /// Shown instead of the version, such as when the app was last opened.
    var subtitle: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            AppIcon(path: app.path)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(app.name)
                        .lineLimit(1)
                    if isRunning {
                        Circle()
                            .fill(.green)
                            .frame(width: 6, height: 6)
                            .help("Open")
                            .accessibilityLabel("Open")
                    }
                }
                Text(subtitle ?? app.version.map { "Version \($0)" } ?? " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(size?.formattedBytes ?? "…")
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct AppDetailView: View {
    @Bindable var model: ApplicationsViewModel
    let operations: FileOperationsModel

    var body: some View {
        if let app = model.selectedApp {
            VStack(spacing: 0) {
                AppHeader(app: app, size: model.sizes[app.path], isRunning: model.isRunning(app))
                Divider()
                supportFiles(for: app)
                Divider()
                uninstallBar(for: app)
            }
        } else {
            ContentUnavailableView {
                Label("Select an App", systemImage: "square.grid.2x2")
            } description: {
                Text("See the files an app keeps in your Library folder, and uninstall it together with them. Everything goes to the Trash, so you can put it back.")
            }
        }
    }

    @ViewBuilder
    private func supportFiles(for app: InstalledApp) -> some View {
        if !model.access.libraryGranted {
            ContentUnavailableView {
                Label("App Files Not Checked", systemImage: "folder.badge.questionmark")
            } description: {
                Text("Allow access to your Home folder to find the settings, caches and data “\(app.name)” keeps.")
            }
        } else {
            switch model.supportState {
            case .idle, .loading:
                LoadingView("Looking for “\(app.name)” files…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView("Couldn't Check App Files", systemImage: "exclamationmark.triangle", description: Text(message))
            case .loaded where model.supportItems.isEmpty:
                ContentUnavailableView {
                    Label("No App Files Found", systemImage: "checkmark.circle")
                } description: {
                    Text("MacCare didn't find settings, caches or data for “\(app.name)” in your Library folder. Uninstalling moves only the app.")
                }
            case .loaded:
                List {
                    Section {
                        ForEach(model.supportItems) { item in
                            SupportItemRow(
                                item: item,
                                displayPath: displayPath(item.path),
                                isChecked: Binding(
                                    get: { !model.uncheckedSupportPaths.contains(item.path) },
                                    set: { checked in
                                        if checked { model.uncheckedSupportPaths.remove(item.path) } else { model.uncheckedSupportPaths.insert(item.path) }
                                    }
                                )
                            )
                            .contextMenu {
                                FileContextMenu(items: [item.selectedItem], operations: operations, showsCheckActions: false) {}
                            }
                        }
                    } header: {
                        Text("Files in Your Library Folder")
                    } footer: {
                        Text("Items rated Caution may hold your documents or data, so they start unchecked. Check them to remove them too.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func uninstallBar(for app: InstalledApp) -> some View {
        let blocker = model.uninstallBlocker(for: app)
        let checked = model.checkedSupportItems
        let total = (model.sizes[app.path] ?? 0) + checked.reduce(0) { $0 + ($1.allocatedSize ?? 0) }

        return HStack(spacing: 12) {
            if let blocker {
                Label(blocker, systemImage: app.isAppleApp ? "apple.logo" : "exclamationmark.triangle.fill")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .lineLimit(2)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("The app and \(checked.count.formatted()) \(checked.count == 1 ? "file" : "files")")
                        .fontWeight(.medium)
                    Text(total.formattedBytes)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Spacer()
            if model.isRunning(app) && !app.isAppleApp {
                Button("Quit “\(app.name)”") { quit(app) }
            }
            Button("Uninstall…") {
                operations.reviewTrash(model.uninstallItems(for: app))
            }
            .buttonStyle(.borderedProminent)
            .disabled(blocker != nil || operations.isCleanupRunning)
            .help("Review the app and its checked files, then move them to the Trash")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func quit(_ app: InstalledApp) {
        guard let id = app.bundleIdentifier else { return }
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
            running.terminate()
        }
        Task {
            try? await Task.sleep(for: .seconds(1))
            await model.load()
        }
    }

    private func displayPath(_ path: String) -> String {
        let home = SystemPaths.realHomeDirectory.path
        return PathNormalizer.isDescendant(path, of: home) ? "~" + path.dropFirst(home.count) : path
    }
}

private struct AppHeader: View {
    let app: InstalledApp
    let size: Int64?
    let isRunning: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            AppIcon(path: app.path, size: 64)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.title2.weight(.semibold))
                    if let version = app.version {
                        Text(version)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    if app.isAppleApp { badge("Part of macOS", color: .gray) }
                    if app.isFromAppStore { badge("App Store", color: .blue) }
                    if isRunning { badge("Open", color: .green) }
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                    row("Size", size?.formattedBytes ?? "Measuring…")
                    row("Last opened", app.lastUsedDate.map { $0.formatted(.relative(presentation: .named)) } ?? "Unknown")
                    if let id = app.bundleIdentifier { row("Identifier", id) }
                    row("Location", (app.path as NSString).deletingLastPathComponent)
                }
                .font(.callout)
            }
            Spacer()
        }
        .padding(16)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func badge(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }
}

private struct SupportItemRow: View {
    let item: AppSupportItem
    let displayPath: String
    @Binding var isChecked: Bool

    var body: some View {
        HStack(spacing: 8) {
            SelectionCheckbox(isOn: $isChecked, name: item.name)
            Image(systemName: item.fileKind.systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.fileKind.title)
                    SafetyBadge(safety: item.safety)
                    if item.matchedByName {
                        Text("Matched by name")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Found by the app's name rather than its identifier, so it may belong to something else. Check it before removing it.")
                    }
                }
                Text(displayPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.path)
                Text(item.fileKind.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Text(item.allocatedSize?.formattedBytes ?? "—")
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
                .help(item.allocatedSize == nil ? "macOS protects this folder, so MacCare doesn't measure it." : "")
        }
        .padding(.vertical, 2)
        .checkableRow(isChecked: $isChecked)
    }
}

// MARK: - Leftovers

private struct LeftoversView: View {
    @Bindable var model: ApplicationsViewModel
    let operations: FileOperationsModel
    @State private var collapsed: Set<String> = []

    var body: some View {
        Group {
            if !model.access.libraryGranted {
                ContentUnavailableView {
                    Label("Leftovers Not Checked", systemImage: "folder.badge.questionmark")
                } description: {
                    Text("Allow access to your Home folder so MacCare can look in your Library folder for files apps left behind.")
                }
            } else {
                switch model.leftoversState {
                case .idle, .loading:
                    LoadingView("Looking for files apps left behind…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    ContentUnavailableView("Couldn't Check for Leftovers", systemImage: "exclamationmark.triangle", description: Text(message))
                case .loaded where model.leftovers.isEmpty:
                    ContentUnavailableView {
                        Label("No Leftovers Found", systemImage: "checkmark.circle")
                    } description: {
                        Text("Every app file MacCare found in your Library folder belongs to an app on this Mac.")
                    }
                case .loaded:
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

    private var list: some View {
        let selection = operations.selection
        let search = model.searchText.trimmingCharacters(in: .whitespaces)
        let groups = search.isEmpty ? model.leftovers : model.leftovers.filter { $0.bundleIdentifier.localizedStandardContains(search) }

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(model.leftoverBytes.formattedBytes) in \(model.leftovers.count.formatted()) \(model.leftovers.count == 1 ? "app" : "apps")")
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                    Spacer()
                }
                // No vertical fixedSize: it can force a window taller than the screen (see Startup).
                Text("Files named after apps that macOS can't find on this Mac. They're usually left behind after an app is deleted, but apps on other disks, command-line tools and apps you haven't opened yet may use them too. Check before removing anything.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()

            List(selection: $model.leftoverSelection) {
                ForEach(groups) { group in
                    Section {
                        if !collapsed.contains(group.id) {
                            ForEach(group.items) { item in
                                LeftoverRow(item: item, isChecked: selection.binding(for: item.selectedItem))
                            }
                        }
                    } header: {
                        LeftoverGroupHeader(
                            group: group,
                            isExpanded: Binding(
                                get: { !collapsed.contains(group.id) },
                                set: { if $0 { collapsed.remove(group.id) } else { collapsed.insert(group.id) } }
                            ),
                            checkboxes: group.items.map { selection.binding(for: $0.selectedItem) }
                        )
                    }
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: String.self) { paths in
                let items = paths.compactMap(model.leftoverItem(atPath:)).map(\.selectedItem)
                if !items.isEmpty {
                    FileContextMenu(items: items, operations: operations)
                }
            } primaryAction: { paths in
                guard paths.count == 1, let path = paths.first, let item = model.leftoverItem(atPath: path) else { return }
                operations.revealInFinder([item.url])
            }
        }
    }
}

private struct LeftoverGroupHeader: View {
    let group: LeftoverGroup
    @Binding var isExpanded: Bool
    let checkboxes: [Binding<Bool>]

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button {
                isExpanded.toggle()
            } label: {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "Collapse \(group.bundleIdentifier)" : "Expand \(group.bundleIdentifier)")

            Toggle(sources: checkboxes, isOn: \.self) {
                Text("Select all files of \(group.bundleIdentifier)")
            }
            .toggleStyle(.checkbox)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(group.bundleIdentifier)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    SafetyBadge(safety: group.safety)
                }
                if let related = group.relatedAppName {
                    Text("“\(related)” is from the same developer and may still use these files.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text("No app with this identifier was found on this Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 3) {
                Text(group.hasUnmeasuredItems ? "≥ \(group.totalBytes.formattedBytes)" : group.totalBytes.formattedBytes)
                    .font(.headline)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                Text("\(group.items.count.formatted()) \(group.items.count == 1 ? "item" : "items")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct LeftoverRow: View {
    let item: AppSupportItem
    @Binding var isChecked: Bool

    var body: some View {
        HStack(spacing: 8) {
            SelectionCheckbox(isOn: $isChecked, name: item.name)
                .padding(.leading, 22)
            Image(systemName: item.fileKind.systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(item.fileKind.title) · \(item.fileKind.folder)")
                Text(item.fileKind.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .help(item.path)
            Spacer(minLength: 12)
            Group {
                if let date = item.modificationDate {
                    Text(date, format: .dateTime.year().month(.abbreviated).day())
                        .help("Modified \(date.formatted(.relative(presentation: .named)))")
                } else {
                    Text("—")
                }
            }
            .foregroundStyle(.secondary)
            .frame(width: 100, alignment: .trailing)
            Text(item.allocatedSize?.formattedBytes ?? "—")
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
        }
        .checkableRow(isChecked: $isChecked)
    }
}
