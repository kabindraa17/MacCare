import Foundation
import Observation

/// How startup items and apps are signed, where they run from, and whether macOS's own protections
/// are on. MacCare reports what it checked; it isn't an antivirus and never calls anything malware.
@Observable
@MainActor
final class SecurityCheckViewModel {
    enum Phase: Equatable {
        case idle
        case checking(done: Int, total: Int)
        case loaded
    }

    struct Progress: Equatable {
        var done: Int
        var total: Int
    }

    private(set) var phase: Phase = .idle
    private(set) var protections: [ProtectionStatus] = []
    private(set) var backgroundItems: [BackgroundItemCheck] = [] {
        didSet { itemsByPath = Dictionary(backgroundItems.map { ($0.item.path, $0) }, uniquingKeysWith: { first, _ in first }) }
    }
    @ObservationIgnored private var itemsByPath: [String: BackgroundItemCheck] = [:]
    private(set) var appChecks: [AppCheck] = []
    /// Folders MacCare couldn't read, for apps or startup items.
    private(set) var unreadableFolders: [String] = []
    private(set) var checkedAt: Date?
    /// Progress of checking every file in apps, while it runs.
    private(set) var deepCheck: Progress?
    /// Shows apps that look normal too, not only the ones that stand out.
    var showsAllApps = false

    /// Opens access to every granted folder, so items in your Library folder can be read.
    @ObservationIgnored var grantedRoots: () async -> [URL] = { [] }

    private let inventory: any ApplicationInventorying
    private let startupFinder: any StartupItemFinding
    private let checker: any CodeSignatureChecking
    private let protectionReader: any SystemProtectionReading
    private let originReader: @Sendable (URL) -> DownloadOrigin?
    private let homeDirectory: URL
    private let applicationFolders: [URL]
    private let now: () -> Date
    /// Signatures checked at the same time. Checking reads each app's program in full.
    private let concurrency: Int
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var deepCheckTask: Task<Void, Never>?

    init(
        inventory: any ApplicationInventorying,
        startupFinder: any StartupItemFinding = StartupItemInventory(includesAppleLabels: true),
        checker: any CodeSignatureChecking,
        protectionReader: any SystemProtectionReading,
        originReader: @escaping @Sendable (URL) -> DownloadOrigin? = DownloadOriginReader.origin,
        homeDirectory: URL,
        applicationFolders: [URL]? = nil,
        concurrency: Int = 6,
        now: @escaping () -> Date = Date.init
    ) {
        self.inventory = inventory
        self.startupFinder = startupFinder
        self.checker = checker
        self.protectionReader = protectionReader
        self.originReader = originReader
        self.homeDirectory = homeDirectory
        self.applicationFolders = applicationFolders
            ?? [ApplicationsViewModel.applicationsFolder, homeDirectory.appending(path: "Applications", directoryHint: .isDirectory)]
        self.concurrency = max(1, concurrency)
        self.now = now
    }

    var isChecking: Bool {
        if case .checking = phase { return true }
        return false
    }

    // MARK: - Checking

    /// Checks everything again, replacing a check that's running.
    func startCheck() {
        checkTask?.cancel()
        deepCheckTask?.cancel()
        deepCheck = nil
        checkTask = Task { [weak self] in await self?.check() }
    }

    /// Starts a check unless one has run or is running.
    func checkIfNeeded() {
        if phase == .idle { startCheck() }
    }

    /// Waits for the check to finish. Used by tests.
    func waitForCheck() async {
        await checkTask?.value
    }

    private func check() async {
        phase = .checking(done: 0, total: 0)
        _ = await grantedRoots()
        let reader = protectionReader
        async let protections = reader.protections()

        let listing = await inventory.applications(in: applicationFolders)
        let startup = await startupFinder.startupItems(home: homeDirectory, apps: listing.apps)
        guard !Task.isCancelled else { return }
        let total = listing.apps.count + startup.items.count
        phase = .checking(done: 0, total: total)

        let appResults = await checkApps(listing.apps, deep: false) { [weak self] done in
            self?.phase = .checking(done: done, total: total)
        }
        guard !Task.isCancelled else { return }

        let signers = SecurityRules.AppSigners(appResults)
        let checker = checker
        let home = homeDirectory
        let date = now()
        let items = await mapConcurrently(startup.items) { item in
            let launch = SecurityRules.launch(of: item)
            var signature: SignatureState?
            if item.programState != .missing, let path = launch.signedPath {
                signature = await checker.signature(of: URL(filePath: path), deep: false)
            }
            return SecurityRules.check(item, launch: launch, signature: signature, signers: signers, home: home, now: date)
        } progress: { [weak self] done in
            self?.phase = .checking(done: listing.apps.count + done, total: total)
        }
        guard !Task.isCancelled else { return }

        appChecks = appResults
        backgroundItems = items.sorted(by: Self.order)
        unreadableFolders = listing.unreadableFolders + startup.unreadableFolders
        self.protections = await protections
        checkedAt = date
        phase = .loaded
    }

    private func checkApps(_ apps: [InstalledApp], deep: Bool, progress: @escaping (Int) -> Void) async -> [AppCheck] {
        let checker = checker
        let originReader = originReader
        return await mapConcurrently(apps) { app in
            let signature = await checker.signature(of: app.url, deep: deep)
            let quick = SecurityRules.check(app, signature: signature, isDeep: deep, origin: nil)
            // Only apps that stand out need to say where they came from.
            guard quick.level > .normal else { return quick }
            return SecurityRules.check(app, signature: signature, isDeep: deep, origin: originReader(app.url))
        } progress: { progress($0) }
    }

    /// Runs `transform` on every input, a few at a time, and keeps their order. `progress` is told
    /// how many have finished.
    private func mapConcurrently<Input: Sendable, Output: Sendable>(
        _ inputs: [Input],
        _ transform: @escaping @Sendable (Input) async -> Output,
        progress: (Int) -> Void
    ) async -> [Output] {
        var results = [Output?](repeating: nil, count: inputs.count)
        await withTaskGroup(of: (Int, Output).self) { group in
            var next = 0
            func addNext() {
                guard next < inputs.count else { return }
                let index = next
                let input = inputs[index]
                group.addTask { (index, await transform(input)) }
                next += 1
            }
            for _ in 0..<min(concurrency, inputs.count) { addNext() }
            var done = 0
            for await (index, output) in group {
                results[index] = output
                done += 1
                progress(done)
                if Task.isCancelled {
                    group.cancelAll()
                } else {
                    addNext()
                }
            }
        }
        return results.compactMap { $0 }
    }

    // MARK: - Checking every file

    /// Checks every file in `apps`, not only their programs. Large apps can take a minute each.
    func startDeepCheck(_ apps: [InstalledApp]) {
        guard !apps.isEmpty, deepCheck == nil, !isChecking else { return }
        deepCheck = Progress(done: 0, total: apps.count)
        deepCheckTask = Task { [weak self] in
            guard let self else { return }
            let results = await self.checkApps(apps, deep: true) { [weak self] done in
                self?.deepCheck?.done = done
            }
            let byPath = Dictionary(results.map { ($0.app.path, $0) }, uniquingKeysWith: { first, _ in first })
            self.appChecks = self.appChecks.map { byPath[$0.app.path] ?? $0 }
            self.deepCheck = nil
        }
    }

    func cancelDeepCheck() {
        deepCheckTask?.cancel()
        deepCheck = nil
    }

    /// Waits for checking every file to finish. Used by tests.
    func waitForDeepCheck() async {
        await deepCheckTask?.value
    }

    // MARK: - Results

    func items(at level: SecurityLevel) -> [BackgroundItemCheck] {
        backgroundItems.filter { $0.level == level }
    }

    var attentionCount: Int {
        backgroundItems.count(where: { $0.level == .attention }) + appChecks.count(where: { $0.level == .attention })
    }

    var unusualCount: Int {
        backgroundItems.count(where: { $0.level == .unusual }) + appChecks.count(where: { $0.level == .unusual })
    }

    /// Apps that stand out, most serious first, or every app when `showsAllApps` is on.
    var listedApps: [AppCheck] {
        let apps = showsAllApps ? appChecks : appChecks.filter { $0.level > .normal }
        return apps.sorted {
            $0.level != $1.level ? $0.level > $1.level : $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending
        }
    }

    var flaggedAppCount: Int {
        appChecks.count(where: { $0.level > .normal })
    }

    func item(atPath path: String) -> BackgroundItemCheck? {
        itemsByPath[path]
    }

    private static func order(_ lhs: BackgroundItemCheck, _ rhs: BackgroundItemCheck) -> Bool {
        if lhs.level != rhs.level { return lhs.level > rhs.level }
        return (lhs.ownerName ?? lhs.item.label).localizedStandardCompare(rhs.ownerName ?? rhs.item.label) == .orderedAscending
    }

    // MARK: - Cleanup

    /// Notes for the Trash review.
    func advice(for selected: [SelectedItem]) -> CleanupAdvice {
        let items = selected.compactMap { itemsByPath[$0.path] }
        var notes: [String] = []
        if !items.isEmpty {
            notes.append("Background tasks stop after you log out or restart.")
        }
        let owned = items.compactMap(\.ownerName)
        if let owner = owned.first {
            notes.append("“\(owner)” may stop working as expected, or set up \(owned.count == 1 ? "its item" : "its items") again the next time it opens.")
        }
        return CleanupAdvice(notes: notes, explainedPaths: Set(items.map(\.item.path)))
    }

    /// Updates the lists after items moved to the Trash, whichever feature moved them.
    func itemsWereRemoved(_ paths: [String]) {
        let removed = Set(paths)
        guard !removed.isEmpty else { return }
        func isRemoved(_ path: String) -> Bool {
            removed.contains(path) || removed.contains { path.hasPrefix($0 + "/") }
        }
        backgroundItems.removeAll { isRemoved($0.item.path) }
        appChecks.removeAll { isRemoved($0.app.path) }
    }
}
