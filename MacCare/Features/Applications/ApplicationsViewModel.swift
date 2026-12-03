import Foundation
import Observation

/// Installed apps with the files they keep in the Library folder, files left behind by apps that
/// are gone, what starts with your Mac, and uninstalling an app together with its files.
@Observable
@MainActor
final class ApplicationsViewModel {
    enum Mode: String, CaseIterable, Identifiable {
        case installed
        case leftovers
        case startup

        var id: String { rawValue }

        var title: String {
            switch self {
            case .installed: "Installed"
            case .leftovers: "Leftovers"
            case .startup: "Startup"
            }
        }
    }

    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    enum SortOrder: String, CaseIterable, Identifiable {
        case name, size, lastUsed

        var id: String { rawValue }

        var title: String {
            switch self {
            case .name: "Name"
            case .size: "Size"
            case .lastUsed: "Last Opened"
            }
        }
    }

    /// Which of the folders MacCare needs it has been given.
    struct Access: Equatable {
        /// An Applications folder is inside a granted folder, so its apps can be moved.
        var appsFolderGranted = false
        /// The Library folder is inside a granted folder, so support files can be found and moved.
        var libraryGranted = false
    }

    static let applicationsFolder = URL(filePath: "/Applications", directoryHint: .isDirectory)

    var mode: Mode = .installed
    var searchText = ""
    var sortOrder: SortOrder = .name
    /// Shows every app, or only those not opened in a while.
    var usageFilter: AppUsageFilter = .all
    var selectedAppID: InstalledApp.ID? {
        didSet {
            guard selectedAppID != oldValue else { return }
            uncheckedSupportPaths = []
            loadSupportFiles()
        }
    }
    /// Support files the user unchecked for the selected app's uninstall.
    var uncheckedSupportPaths: Set<String> = []
    /// Highlighted leftover rows, for Quick Look and context menus.
    var leftoverSelection: Set<String> = []

    private(set) var apps: [InstalledApp] = []
    private(set) var sizes: [String: Int64] = [:]
    private(set) var appsState: LoadState = .idle
    private(set) var access = Access()
    private(set) var unreadableFolders: [String] = []
    private(set) var supportItems: [AppSupportItem] = []
    private(set) var supportState: LoadState = .idle
    private(set) var leftovers: [LeftoverGroup] = [] {
        didSet { leftoverIndex = Dictionary(leftovers.flatMap(\.items).map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first }) }
    }
    @ObservationIgnored private var leftoverIndex: [String: AppSupportItem] = [:]
    private(set) var leftoversState: LoadState = .idle
    private(set) var startupItems: [StartupItem] = [] {
        didSet { startupPaths = Set(startupItems.map(\.path)) }
    }
    @ObservationIgnored private var startupPaths: Set<String> = []
    /// Startup folders MacCare couldn't read.
    private(set) var startupUnreadableFolders: [String] = []
    private(set) var startupState: LoadState = .idle
    /// Running apps, keyed by bundle identifier.
    private(set) var runningApps: [String: String] = [:]

    /// Opens access to every granted folder and returns their URLs.
    @ObservationIgnored var grantedRoots: () async -> [URL] = { [] }

    private let inventory: any ApplicationInventorying
    private let lookup: any ApplicationLookup
    private let runningApplications: any RunningApplicationsProviding
    private let sizer: any FolderSizing
    private let startupFinder: any StartupItemFinding
    private let homeDirectory: URL
    private let applicationFolders: [URL]
    @ObservationIgnored private var roots: [String] = []
    @ObservationIgnored private var sizingTask: Task<Void, Never>?
    @ObservationIgnored private var supportTask: Task<Void, Never>?
    @ObservationIgnored private var leftoversTask: Task<Void, Never>?
    @ObservationIgnored private var startupTask: Task<Void, Never>?

    init(
        inventory: any ApplicationInventorying,
        lookup: any ApplicationLookup,
        runningApplications: any RunningApplicationsProviding,
        sizer: any FolderSizing,
        startupFinder: any StartupItemFinding = StartupItemInventory(),
        homeDirectory: URL,
        applicationFolders: [URL]? = nil
    ) {
        self.inventory = inventory
        self.lookup = lookup
        self.runningApplications = runningApplications
        self.sizer = sizer
        self.startupFinder = startupFinder
        self.homeDirectory = homeDirectory
        self.applicationFolders = applicationFolders
            ?? [Self.applicationsFolder, homeDirectory.appending(path: "Applications", directoryHint: .isDirectory)]
    }

    var libraryURL: URL { homeDirectory.appending(path: "Library", directoryHint: .isDirectory) }

    // MARK: - Loading

    /// Lists apps again and works out which folders MacCare can change.
    func load() async {
        appsState = .loading
        roots = await grantedRoots().map(PathNormalizer.normalizedPath)
        access = Access(
            appsFolderGranted: applicationFolders.contains { isGranted($0.path) },
            libraryGranted: isGranted(libraryURL.path)
        )
        runningApps = runningApplications.runningApplications()

        let listing = await inventory.applications(in: applicationFolders)
        apps = listing.apps
        unreadableFolders = listing.unreadableFolders
        sizes = sizes.filter { path, _ in listing.apps.contains { $0.path == path } }
        appsState = listing.apps.isEmpty && !listing.unreadableFolders.isEmpty
            ? .failed("MacCare couldn't read your Applications folder.")
            : .loaded
        if let selectedAppID, app(id: selectedAppID) == nil {
            self.selectedAppID = nil
        } else {
            loadSupportFiles()
        }
        measureApps()
        if leftoversState != .idle { loadLeftovers() }
        if startupState != .idle { loadStartupItems() }
    }

    /// True when `path` is a granted folder or inside one.
    func isGranted(_ path: String) -> Bool {
        let normalized = PathNormalizer.normalizedPath(URL(filePath: path))
        return roots.contains { normalized == $0 || PathNormalizer.isDescendant(normalized, of: $0) }
    }

    /// Waits for app sizes. Used by tests.
    func waitForSizes() async {
        await sizingTask?.value
    }

    private func measureApps() {
        sizingTask?.cancel()
        let pending = apps.filter { sizes[$0.path] == nil }
        let sizer = sizer
        sizingTask = Task { [weak self] in
            for app in pending {
                guard !Task.isCancelled else { return }
                guard let size = try? await sizer.size(of: app.url) else { continue }
                self?.sizes[app.path] = size.allocatedSize
            }
        }
    }

    func app(id: InstalledApp.ID) -> InstalledApp? {
        apps.first { $0.id == id }
    }

    var selectedApp: InstalledApp? {
        selectedAppID.flatMap(app(id:))
    }

    /// macOS recorded when at least one app was last opened. Without that (for example, when
    /// Spotlight is turned off) MacCare can't tell which apps go unused.
    var isUsageRecorded: Bool { apps.contains { $0.lastUsedDate != nil } }

    /// Apps not opened for the filter's period. Empty when usage isn't recorded.
    func unusedApps(_ filter: AppUsageFilter, now: Date = Date()) -> [InstalledApp] {
        guard let days = filter.days, isUsageRecorded else { return [] }
        return apps.filter { $0.isUnused(forDays: days, now: now) }
    }

    /// Shows the apps not opened in six months, as from the Dashboard.
    func showUnusedApps() {
        mode = .installed
        usageFilter = .notOpenedIn6Months
        searchText = ""
    }

    /// Apps matching the search and the usage filter, in the chosen order.
    var visibleApps: [InstalledApp] {
        let search = searchText.trimmingCharacters(in: .whitespaces)
        let candidates = usageFilter == .all ? apps : unusedApps(usageFilter)
        let matching = search.isEmpty ? candidates : candidates.filter {
            $0.name.localizedStandardContains(search) || ($0.bundleIdentifier?.localizedStandardContains(search) ?? false)
        }
        switch sortOrder {
        case .name:
            return matching
        case .size:
            return matching.sorted { (sizes[$0.path] ?? -1) > (sizes[$1.path] ?? -1) }
        case .lastUsed:
            return matching.sorted { ($0.lastUsedDate ?? .distantPast) > ($1.lastUsedDate ?? .distantPast) }
        }
    }

    var totalAppBytes: Int64 { sizes.values.reduce(0, +) }

    /// Known size of some apps. Apps still being measured count as nothing.
    func bytes(of apps: [InstalledApp]) -> Int64 {
        apps.reduce(0) { $0 + (sizes[$1.path] ?? 0) }
    }

    // MARK: - Startup items

    /// Finds launch agents, launch daemons and app login items.
    func loadStartupItems() {
        startupTask?.cancel()
        startupState = .loading
        let finder = startupFinder
        let home = homeDirectory
        let apps = apps
        startupTask = Task { [weak self] in
            let listing = await finder.startupItems(home: home, apps: apps)
            guard !Task.isCancelled, let self else { return }
            self.startupItems = listing.items
            self.startupUnreadableFolders = listing.unreadableFolders
            self.startupState = .loaded
        }
    }

    /// Waits for startup items to load. Used by tests.
    func waitForStartupItems() async {
        await startupTask?.value
    }

    /// Startup items matching the search, by where they are.
    var startupGroups: [(scope: StartupItem.Scope, items: [StartupItem])] {
        let search = searchText.trimmingCharacters(in: .whitespaces)
        let matching = search.isEmpty ? startupItems : startupItems.filter {
            $0.label.localizedStandardContains(search) || ($0.ownerName?.localizedStandardContains(search) ?? false)
        }
        return StartupItem.Scope.allCases.compactMap { scope in
            let items = matching.filter { $0.scope == scope }
            return items.isEmpty ? nil : (scope, items)
        }
    }

    var brokenStartupItems: [StartupItem] { startupItems.filter(\.isBroken) }

    // MARK: - Support files

    private func loadSupportFiles() {
        supportTask?.cancel()
        supportItems = []
        guard let app = selectedApp else {
            supportState = .idle
            return
        }
        guard access.libraryGranted else {
            supportState = .loaded
            return
        }
        supportState = .loading
        let inventory = inventory
        let library = libraryURL
        supportTask = Task { [weak self] in
            do {
                let items = try await inventory.supportFiles(for: app, library: library)
                guard !Task.isCancelled, let self, self.selectedAppID == app.id else { return }
                self.supportItems = items
                self.uncheckedSupportPaths = Set(items.filter { $0.safety == .caution }.map(\.path))
                self.supportState = .loaded
            } catch is CancellationError {
            } catch {
                self?.supportState = .failed(error.localizedDescription)
            }
        }
    }

    /// Waits for support files to load. Used by tests.
    func waitForSupportFiles() async {
        await supportTask?.value
    }

    var checkedSupportItems: [AppSupportItem] {
        supportItems.filter { !uncheckedSupportPaths.contains($0.path) }
    }

    func isRunning(_ app: InstalledApp) -> Bool {
        app.bundleIdentifier.map { runningApps[$0] != nil } ?? false
    }

    /// Why the app can't be uninstalled right now, or `nil` if it can.
    func uninstallBlocker(for app: InstalledApp) -> String? {
        if app.isAppleApp {
            return "“\(app.name)” comes with macOS, so MacCare doesn't remove it."
        }
        if !isGranted(app.path) {
            return "MacCare doesn't have access to the folder “\(app.name)” is in. Grant access to it first."
        }
        if isRunning(app) {
            return "“\(app.name)” is open. Quit it first."
        }
        return nil
    }

    /// The app and its checked support files, for the Trash review.
    func uninstallItems(for app: InstalledApp) -> [SelectedItem] {
        [app.selectedItem(allocatedSize: sizes[app.path])] + checkedSupportItems.map(\.selectedItem)
    }

    // MARK: - Leftovers

    /// Finds files named after apps that aren't on this Mac anymore.
    func loadLeftovers() {
        leftoversTask?.cancel()
        guard access.libraryGranted else {
            leftovers = []
            leftoversState = .loaded
            return
        }
        leftoversState = .loading
        let inventory = inventory
        let library = libraryURL
        let excluded = Set(CleanupRuleSet.developer.flatMap(\.anchoredPaths).map { homeDirectory.appending(path: $0).path })
        leftoversTask = Task { [weak self] in
            do {
                let files = try await inventory.filesNamedByBundleIdentifier(library: library, excluding: excluded)
                guard !Task.isCancelled, let self else { return }
                self.leftovers = self.leftoverGroups(from: files)
                let paths = Set(self.leftovers.flatMap(\.items).map(\.path))
                self.leftoverSelection.formIntersection(paths)
                self.leftoversState = .loaded
            } catch is CancellationError {
            } catch {
                self?.leftoversState = .failed(error.localizedDescription)
            }
        }
    }

    /// Waits for leftovers to load. Used by tests.
    func waitForLeftovers() async {
        await leftoversTask?.value
    }

    /// Keeps the files of identifiers that no app on this Mac uses, largest first.
    func leftoverGroups(from files: [String: [AppSupportItem]]) -> [LeftoverGroup] {
        let installedIDs = Set(apps.compactMap { $0.bundleIdentifier?.lowercased() })
        var vendors: [String: String] = [:]
        for app in apps {
            if let id = app.bundleIdentifier, let vendor = BundleIdentifier.vendor(of: id), !Self.sharedVendors.contains(vendor) {
                vendors[vendor] = vendors[vendor] ?? app.name
            }
        }
        var installedCache: [String: Bool] = [:]
        func isInstalled(_ id: String) -> Bool {
            if installedIDs.contains(id.lowercased()) { return true }
            if let known = installedCache[id] { return known }
            let found = lookup.isInstalled(bundleIdentifier: id)
            installedCache[id] = found
            return found
        }

        var groups: [LeftoverGroup] = []
        for (identifier, items) in files where !items.isEmpty {
            if BundleIdentifier.candidates(for: identifier).contains(where: isInstalled) { continue }
            let related = BundleIdentifier.vendor(of: identifier).flatMap { vendors[$0] }
            groups.append(LeftoverGroup(bundleIdentifier: identifier, items: items, relatedAppName: related))
        }
        return groups.sorted {
            $0.totalBytes != $1.totalBytes ? $0.totalBytes > $1.totalBytes : $0.bundleIdentifier < $1.bundleIdentifier
        }
    }

    /// Developer prefixes many unrelated apps share, so sharing one doesn't make apps related.
    static let sharedVendors: Set<String> = ["com.github", "io.github", "org.github", "com.electron", "com.gitlab", "net.sourceforge"]

    var leftoverItems: [AppSupportItem] { leftovers.flatMap(\.items) }

    var leftoverBytes: Int64 { leftovers.reduce(0) { $0 + $1.totalBytes } }

    func leftoverItem(atPath path: String) -> AppSupportItem? {
        leftoverIndex[path]
    }

    // MARK: - Cleanup

    /// Notes for the Trash review. Applications explains every item it lists.
    func advice(for selected: [SelectedItem]) -> CleanupAdvice {
        runningApps = runningApplications.runningApplications()
        var notes: [String] = []
        let paths = Set(selected.map(\.path))

        let uninstalling = apps.filter { paths.contains($0.path) }
        let running = uninstalling.filter(isRunning).map { "“\($0.name)”" }
        if !running.isEmpty {
            notes.append("\(ListFormatter.localizedString(byJoining: running)) \(running.count == 1 ? "is" : "are") open. Quit \(running.count == 1 ? "it" : "them") before moving \(running.count == 1 ? "it" : "them") to the Trash.")
        }
        if uninstalling.contains(where: \.isFromAppStore) {
            notes.append("Apps from the App Store can be downloaded again from your purchases.")
        }

        let support = supportItems.filter { paths.contains($0.path) } + paths.compactMap { leftoverIndex[$0] }
        let caution = support.filter { $0.safety == .caution }.count
        if caution > 0 {
            notes.append("\(caution) selected item\(caution == 1 ? " is" : "s are") rated Caution, such as app data or containers, which may hold your documents. \(CleanupSafety.caution.summary)")
        }
        if support.contains(where: { $0.fileKind.isProtectedByMacOS }) {
            notes.append("macOS protects app containers and may ask you to allow MacCare to move them.")
        }
        if support.contains(where: { $0.fileKind == .launchAgents }) || paths.contains(where: startupPaths.contains) {
            notes.append("Background tasks stop after you log out or restart.")
        }

        let leftoverRelated = leftovers.filter { group in group.relatedAppName != nil && group.items.contains { paths.contains($0.path) } }
        if let related = leftoverRelated.first?.relatedAppName {
            notes.append("Some leftovers share a developer with “\(related)”, which is installed and may still use them.")
        }
        return CleanupAdvice(notes: notes, explainedPaths: paths)
    }

    /// Updates the lists after items moved to the Trash, without listing everything again.
    func itemsWereRemoved(_ paths: [String]) {
        let removed = Set(paths)
        guard !removed.isEmpty else { return }
        if let selectedAppID, removed.contains(selectedAppID) { self.selectedAppID = nil }
        apps.removeAll { removed.contains($0.path) }
        supportItems.removeAll { removed.contains($0.path) }
        leftovers = leftovers.map { $0.removing(paths: removed) }.filter { !$0.items.isEmpty }
        leftoverSelection.subtract(removed)
        // Items moved to the Trash, and items inside an app that was uninstalled.
        startupItems.removeAll { item in
            removed.contains(item.path) || removed.contains { item.path.hasPrefix($0 + "/") }
        }
        for path in removed { sizes.removeValue(forKey: path) }
    }
}
