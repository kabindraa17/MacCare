import AppKit
import SwiftUI

/// The pages of the welcome guide, in order.
enum WelcomePage: Int, CaseIterable, Identifiable {
    case welcome, privacy, folders, fullDiskAccess, ready

    var id: Int { rawValue }

    var animation: MacCareAnimation {
        switch self {
        case .welcome: .welcome
        case .privacy: .privacy
        case .folders: .fileBrowser
        case .fullDiskAccess: .access
        case .ready: .success
        }
    }

    var title: String {
        switch self {
        case .welcome: "Welcome to MacCare"
        case .privacy: "Everything Stays on Your Mac"
        case .folders: "Choose What MacCare Can Read"
        case .fullDiskAccess: "Full Disk Access Is Optional"
        case .ready: "You're All Set"
        }
    }

    var next: WelcomePage? { WelcomePage(rawValue: rawValue + 1) }
    var previous: WelcomePage? { WelcomePage(rawValue: rawValue - 1) }
}

/// A short guide shown the first time MacCare opens: what it does, how it keeps your files safe,
/// and the access it needs. It opens again from the Help menu or Settings.
struct WelcomeView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: WelcomePage = .welcome
    /// Moving forward, for the direction pages slide in from.
    @State private var isForward = true

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                pageView(page)
                    .id(page)
                    .transition(transition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            Divider()
            footer
        }
        .frame(width: 620, height: 540)
    }

    // MARK: - Pages

    private func pageView(_ page: WelcomePage) -> some View {
        VStack(spacing: 18) {
            AnimationView(animation: page.animation, size: 140)
            Text(page.title)
                .font(.largeTitle.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("welcome.title")
                .accessibilityAddTraits(.isHeader)
            details(page)
                .frame(maxWidth: 460)
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func details(_ page: WelcomePage) -> some View {
        switch page {
        case .welcome:
            VStack(spacing: 18) {
                paragraph("MacCare shows what's using your storage, helps you clean up safely, and keeps an eye on your Mac's health.")
                HStack(alignment: .top, spacing: 24) {
                    highlight(.storageAnalyzer, "See what takes space")
                    highlight(.smartJunk, "Clean up safely")
                    highlight(.securityCheck, "Check your Mac")
                }
            }
        case .privacy:
            VStack(alignment: .leading, spacing: 10) {
                point("network.slash", "No network access, no accounts and no analytics. Nothing about your files leaves this Mac.")
                point("trash", "Cleanups move items to the Trash instead of deleting them, so you can put them back.")
                point("checklist", "You review every item before anything moves.")
            }
        case .folders:
            foldersDetails
        case .fullDiskAccess:
            fullDiskAccessDetails
        case .ready:
            paragraph(readyMessage)
        }
    }

    private var foldersDetails: some View {
        let locations = appState.locations.locations
        let home = SystemPaths.realHomeDirectory.standardizedFileURL.path
        let hasHome = locations.contains { URL(filePath: $0.path).standardizedFileURL.path == home }

        return VStack(spacing: 14) {
            paragraph("macOS only lets MacCare read folders you choose. Choose your Home folder so MacCare can look across your files, including the Library folder where apps keep caches. You can change this any time in Settings.")
            if locations.isEmpty {
                Button("Choose Home Folder…") { chooseHome() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("welcome.chooseHome")
            } else {
                VStack(spacing: 6) {
                    ForEach(locations.prefix(3)) { location in
                        Label("MacCare can read “\(location.displayName)”", systemImage: "checkmark.circle.fill")
                            .symbolRenderingMode(.multicolor)
                            .accessibilityIdentifier("welcome.grantedFolder")
                    }
                }
                if !hasHome {
                    Button("Choose Home Folder…") { chooseHome() }
                        .accessibilityIdentifier("welcome.chooseHome")
                }
            }
        }
    }

    private var fullDiskAccessDetails: some View {
        VStack(spacing: 14) {
            paragraph("Some places in your Home folder, such as the Trash and the data of Mail and Safari, are protected by macOS. To include them, turn on MacCare in Privacy & Security › Full Disk Access. MacCare works without it, and macOS may ask you to reopen MacCare after you turn it on.")
            HStack {
                Button("Open Full Disk Access Settings…") { SystemSettingsLink.openFullDiskAccess() }
                Button("Check Again") { Task { await appState.trashBin.load() } }
            }
            if let status = fullDiskAccessStatus {
                Label(status.text, systemImage: status.isOn ? "checkmark.circle.fill" : "info.circle")
                    .symbolRenderingMode(status.isOn ? .multicolor : .monochrome)
                    .foregroundStyle(status.isOn ? .primary : .secondary)
                    .accessibilityIdentifier("welcome.fullDiskAccessStatus")
            }
        }
        // Listing the Trash is the check: macOS allows it only with Full Disk Access.
        .task { await appState.trashBin.load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await appState.trashBin.load() }
        }
    }

    /// Whether MacCare could list the Trash, which needs Full Disk Access. Unknown without access to
    /// the Home folder, since then macOS refuses either way.
    private var fullDiskAccessStatus: (isOn: Bool, text: String)? {
        let trash = appState.trashBin
        guard trash.state == .loaded else { return nil }
        if !trash.showsOnlyMacCareItems { return (true, "Full Disk Access is on.") }
        return appState.locations.locations.isEmpty ? nil : (false, "Full Disk Access is off. You can turn it on later.")
    }

    private var readyMessage: String {
        if let location = scanLocation {
            return "Scan “\(location.displayName)” to see what's using space. Scanning only reads file sizes and dates. You can open this guide again from the Help menu."
        }
        return "Choose a folder to scan any time from Storage Analyzer or Settings. You can open this guide again from the Help menu."
    }

    private var scanLocation: ScanLocation? {
        appState.locations.location(id: appState.analyzer.selectedLocationID) ?? appState.locations.locations.first
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            if page == .ready {
                Spacer().frame(width: 80)
            } else {
                Button("Skip") { appState.finishWelcome() }
                    .buttonStyle(.link)
                    .help("Close the guide. You can open it again from the Help menu.")
                    .accessibilityIdentifier("welcome.skip")
                    .frame(width: 80, alignment: .leading)
            }

            Spacer()
            PageDots(count: WelcomePage.allCases.count, current: page.rawValue)
            Spacer()

            HStack {
                if let previous = page.previous {
                    Button("Back") { go(to: previous, forward: false) }
                        .accessibilityIdentifier("welcome.back")
                }
                if let next = page.next {
                    Button("Continue") { go(to: next, forward: true) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("welcome.continue")
                } else if let location = scanLocation {
                    Button("Not Now") { appState.finishWelcome() }
                        .accessibilityIdentifier("welcome.done")
                    Button("Scan “\(location.displayName)”") {
                        appState.finishWelcome()
                        appState.startScan(of: location)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("welcome.scan")
                } else {
                    Button("Done") { appState.finishWelcome() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("welcome.done")
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Helpers

    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .move(edge: isForward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: isForward ? .leading : .trailing).combined(with: .opacity)
        )
    }

    private func go(to destination: WelcomePage, forward: Bool) {
        isForward = forward
        withAnimation(.smooth(duration: 0.35)) { page = destination }
    }

    private func chooseHome() {
        Task {
            let added = await appState.locations.addFolders(startingAt: SystemPaths.realHomeDirectory)
            if let first = added.first {
                appState.analyzer.selectedLocationID = first.id
            }
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(.title3)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func point(_ systemImage: String, _ text: String) -> some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.tint)
                .frame(width: 24)
        }
        .font(.body)
    }

    private func highlight(_ animation: MacCareAnimation, _ title: String) -> some View {
        VStack(spacing: 6) {
            AnimationView(animation: animation, size: 56)
            Text(title)
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.center)
        }
        .frame(width: 120)
    }
}

/// Dots showing which page of the guide is open.
private struct PageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: index == current ? 18 : 7, height: 7)
                    .animation(.smooth, value: current)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}
