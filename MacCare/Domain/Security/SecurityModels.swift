import Foundation

/// How a program or app is signed, as checked on this Mac without the network.
///
/// MacCare reports these as facts. A signature says who built something and that it hasn't
/// changed since; it doesn't say whether it's safe.
enum SignatureState: Sendable, Hashable {
    /// Part of macOS, or another program Apple signs itself.
    case apple
    /// From the Mac App Store.
    case appStore
    /// Signed with a Developer ID, as apps from outside the App Store are. `isNotarized` is true
    /// only when MacCare could confirm Apple checked it. Without the network that's rare, so false
    /// means "not confirmed", never "not notarized".
    case developerID(team: String?, signer: String?, isNotarized: Bool)
    /// Signed with another certificate, such as a developer's own testing certificate.
    case otherCertificate(team: String?, signer: String?)
    /// Signed without a developer identity. Anyone can do this, so it doesn't say who built it.
    case adHoc
    /// Not signed at all.
    case unsigned
    /// Changed after it was signed.
    case broken
    /// MacCare couldn't read it, as for programs in folders macOS protects.
    case unreadable

    /// The developer's team identifier, when the signature names one.
    var team: String? {
        switch self {
        case .developerID(let team, _, _), .otherCertificate(let team, _): team
        default: nil
        }
    }

    /// Whether the signature names who built it: Apple, the App Store or a developer.
    var identifiesDeveloper: Bool {
        switch self {
        case .apple, .appStore, .developerID: true
        default: false
        }
    }

    /// Signed by Apple, or signed by Apple Inc. with a Developer ID.
    var isFromApple: Bool {
        switch self {
        case .apple: true
        case .developerID(_, let signer, _): signer?.contains("Apple Inc.") == true
        default: false
        }
    }

    /// No developer identity: unsigned or ad-hoc signed.
    var isAnonymous: Bool { self == .unsigned || self == .adHoc }

    var title: String {
        switch self {
        case .apple: "Apple"
        case .appStore: "Mac App Store"
        case .developerID(_, let signer, _): signer.map(Self.developerName) ?? "Developer ID"
        case .otherCertificate(_, let signer): signer.map(Self.developerName) ?? "Other certificate"
        case .adHoc: "Ad-hoc signed"
        case .unsigned: "Not signed"
        case .broken: "Signature broken"
        case .unreadable: "Couldn't check"
        }
    }

    /// One line for a row's details.
    var summary: String {
        switch self {
        case .apple: "Signed by Apple"
        case .appStore: "From the Mac App Store"
        case .developerID(_, let signer, let isNotarized):
            // Notarization usually can't be confirmed offline, so it's mentioned only when it was.
            "Signed by \(signer.map(Self.developerName) ?? "a developer")" + (isNotarized ? ", notarized" : "")
        case .otherCertificate(_, let signer):
            "Signed by \(signer.map(Self.developerName) ?? "a developer") without a Developer ID"
        case .adHoc: "Signed without a developer identity"
        case .unsigned: "Not signed"
        case .broken: "Changed after it was signed"
        case .unreadable: "Couldn't check its signature"
        }
    }

    /// The developer's name from a certificate name such as
    /// “Developer ID Application: Example Inc. (ABCDE12345)”.
    static func developerName(_ signer: String) -> String {
        var name = signer
        if let colon = name.firstIndex(of: ":") {
            name = String(name[name.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        if name.hasSuffix(")"), let open = name.lastIndex(of: "(") {
            name = String(name[..<open]).trimmingCharacters(in: .whitespaces)
        }
        return name.isEmpty ? signer : name
    }
}

/// How much a finding deserves a look. Ordered from least to most.
enum SecurityLevel: Int, Comparable, Sendable, CaseIterable, Identifiable {
    case normal
    case unusual
    case attention

    var id: Int { rawValue }

    static func < (lhs: SecurityLevel, rhs: SecurityLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .attention: "Needs Attention"
        case .unusual: "Unusual"
        case .normal: "Looks Normal"
        }
    }

    var explanation: String {
        switch self {
        case .attention: "Set up the way unwanted software often is. If you don't recognize one, find out what installed it before removing it."
        case .unusual: "Not how most apps set things up, but common for developer tools and some utilities."
        case .normal: "Signed by Apple, the App Store or a developer, and belonging to an app on this Mac."
        }
    }

    var systemImage: String {
        switch self {
        case .attention: "exclamationmark.triangle.fill"
        case .unusual: "questionmark.circle.fill"
        case .normal: "checkmark.circle.fill"
        }
    }
}

/// One fact behind a finding, in plain words.
enum SecurityReason: Sendable, Hashable {
    case brokenSignature
    /// Unsigned or ad-hoc signed, starts on its own, and no app on this Mac claims it.
    case anonymousProgramWithoutApp
    /// Unsigned or ad-hoc signed, but it belongs to an app.
    case anonymousProgram
    /// Uses an Apple-style name, but isn't signed by Apple.
    case appleNameNotFromApple
    /// Uses an Apple-style name, and MacCare couldn't check who signed it.
    case appleNameUnchecked
    /// The program is in a temporary or shared folder anyone can write to.
    case programInSharedFolder
    /// The program is in a hidden folder.
    case programInHiddenFolder
    /// Runs a script from a folder your account can change.
    case scriptInYourFolders
    case script
    /// Runs a shell command written in its file.
    case inlineCommand
    /// The command downloads or decodes something each time it runs.
    case downloadingCommand
    case noApp
    /// Matched to an app only because they share a developer, and signed by someone else.
    case otherDeveloper
    case recentlyChanged
    case programMissing
    case unreadable
    /// Installed by a package manager such as Homebrew, which doesn't sign with a Developer ID.
    case packageManager
    /// For apps: signed with a certificate that isn't a Developer ID.
    case otherCertificate

    var level: SecurityLevel {
        switch self {
        case .brokenSignature, .anonymousProgramWithoutApp, .appleNameNotFromApple, .programInSharedFolder,
             .scriptInYourFolders, .downloadingCommand:
            .attention
        case .anonymousProgram, .appleNameUnchecked, .programInHiddenFolder, .script, .inlineCommand, .noApp,
             .otherDeveloper, .recentlyChanged, .otherCertificate:
            .unusual
        case .programMissing, .unreadable, .packageManager:
            .normal
        }
    }

    var title: String {
        switch self {
        case .brokenSignature: "Changed after it was signed"
        case .anonymousProgramWithoutApp: "Not signed by a developer, and no app claims it"
        case .anonymousProgram: "Not signed by a developer"
        case .appleNameNotFromApple: "Uses an Apple-style name but isn't from Apple"
        case .appleNameUnchecked: "Uses an Apple-style name, and MacCare couldn't check it"
        case .programInSharedFolder: "Runs from a temporary or shared folder"
        case .programInHiddenFolder: "Runs from a hidden folder"
        case .scriptInYourFolders: "Runs a script from your own folders"
        case .script: "Runs a script"
        case .inlineCommand: "Runs a command written in its file"
        case .downloadingCommand: "Downloads or decodes something when it runs"
        case .noApp: "No app on this Mac claims it"
        case .otherDeveloper: "Signed by a different developer than the app it seems to belong to"
        case .recentlyChanged: "Added or changed in the last 7 days"
        case .programMissing: "Program missing"
        case .unreadable: "Couldn't check its program"
        case .packageManager: "Installed by a package manager"
        case .otherCertificate: "Signed without a Developer ID"
        }
    }

    var explanation: String {
        switch self {
        case .brokenSignature:
            "Something changed it after its developer signed it. Updates sometimes do this when they fail partway, and so does software that tampers with other programs."
        case .anonymousProgramWithoutApp:
            "Its program doesn't say who built it, it starts on its own, and none of your apps installed it. Unwanted software is often set up this way."
        case .anonymousProgram:
            "Its program doesn't say who built it. Most developers sign what they ship."
        case .appleNameNotFromApple:
            "Its name starts with “com.apple.”, as parts of macOS do, but Apple didn't sign its program. Software that wants to look like part of macOS does this."
        case .appleNameUnchecked:
            "Its name starts with “com.apple.”, but macOS doesn't let MacCare check who signed its program."
        case .programInSharedFolder:
            "Its program is in a temporary or shared folder that any app can write to, which installers rarely use."
        case .programInHiddenFolder:
            "Its program is in a folder Finder hides. Developer tools often live there, and so does software that doesn't want to be noticed."
        case .scriptInYourFolders:
            "It runs a script from a folder your account can change, so anything you run could have changed it. Scripts aren't signed, so MacCare can't tell who wrote it."
        case .script:
            "It runs a script. Scripts aren't signed, so MacCare can't tell who wrote it."
        case .inlineCommand:
            "Instead of starting a program, its file holds a shell command that runs each time."
        case .downloadingCommand:
            "Its command uses curl, wget or base64, so what it runs can come from the internet or be hidden in its file."
        case .noApp:
            "MacCare didn't find an app on this Mac that installed it. It may come from a command-line tool or an app you deleted."
        case .otherDeveloper:
            "Its name matches an app's developer, but its program is signed by someone else."
        case .recentlyChanged:
            "It was added or changed in the last week. If you haven't installed anything recently, find out what did."
        case .programMissing:
            "The program it starts is gone, so it does nothing. It's usually left behind by an app you deleted."
        case .unreadable:
            "macOS doesn't let MacCare read its program, so its signature couldn't be checked."
        case .packageManager:
            "Package managers such as Homebrew build or sign programs themselves, so they don't name a developer."
        case .otherCertificate:
            "It's signed, but not with a Developer ID, so Apple hasn't checked who built it. Apps you build yourself are signed this way."
        }
    }
}

/// A startup item, with how its program is signed and what stands out.
struct BackgroundItemCheck: Identifiable, Sendable, Hashable {
    let item: StartupItem
    /// How its program is signed. `nil` when it runs a script or command, or has no program.
    let signature: SignatureState?
    /// What it runs, when that's a script or a command rather than a program.
    let launch: SecurityRules.Launch
    /// The app that owns it, matched by label, by location, or by the developer's team.
    let ownerName: String?
    let reasons: [SecurityReason]

    var id: String { item.id }
    var level: SecurityLevel { reasons.map(\.level).max() ?? .normal }
}

/// An app, with how it's signed and what stands out.
struct AppCheck: Identifiable, Sendable, Hashable {
    let app: InstalledApp
    let signature: SignatureState
    /// Whether every file in the app was checked, not only its program.
    let isDeep: Bool
    /// Where it was downloaded from, as macOS recorded when it arrived.
    let origin: DownloadOrigin?
    let reasons: [SecurityReason]

    var id: String { app.id }
    var level: SecurityLevel { reasons.map(\.level).max() ?? .normal }
}

/// Where a file was downloaded from, from its quarantine information.
struct DownloadOrigin: Sendable, Hashable {
    /// The app that downloaded it, such as Safari.
    let agent: String?
    /// The page or file it came from.
    let url: String?

    var description: String? {
        switch (agent, url) {
        case let (agent?, url?): "Downloaded by \(agent) from \(url)"
        case let (nil, url?): "Downloaded from \(url)"
        case let (agent?, nil): "Downloaded by \(agent)"
        case (nil, nil): nil
        }
    }
}

/// One of macOS's own protections, and whether it's on.
struct ProtectionStatus: Identifiable, Sendable, Hashable {
    enum Kind: String, CaseIterable, Sendable {
        case xprotect
        case fileVault
        case systemIntegrity
        case gatekeeper
        case firewall
        case securityUpdates

        var title: String {
            switch self {
            case .xprotect: "XProtect"
            case .fileVault: "FileVault"
            case .systemIntegrity: "System Integrity Protection"
            case .gatekeeper: "Gatekeeper"
            case .firewall: "Firewall"
            case .securityUpdates: "Security Responses"
            }
        }

        var explanation: String {
            switch self {
            case .xprotect: "macOS's built-in protection against known malware. Apple updates it in the background."
            case .fileVault: "Encrypts your startup disk, so no one can read it without your password."
            case .systemIntegrity: "Stops anything, even an administrator, from changing macOS itself."
            case .gatekeeper: "Checks apps from the internet before they open for the first time."
            case .firewall: "Blocks other computers from connecting to apps on your Mac that you haven't allowed."
            case .securityUpdates: "Installs Apple's security responses and system files automatically."
            }
        }

        var systemImage: String {
            switch self {
            case .xprotect: "shield.lefthalf.filled"
            case .fileVault: "lock.fill"
            case .systemIntegrity: "lock.shield"
            case .gatekeeper: "checkmark.seal"
            case .firewall: "flame"
            case .securityUpdates: "arrow.down.circle"
            }
        }

        /// The System Settings page that shows or changes it.
        var settingsURL: URL? {
            switch self {
            case .fileVault: URL(string: "x-apple.systempreferences:com.apple.preference.security?FileVault")
            case .firewall: URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall")
            case .gatekeeper: URL(string: "x-apple.systempreferences:com.apple.preference.security?Security")
            case .securityUpdates: URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")
            case .xprotect, .systemIntegrity: nil
            }
        }
    }

    enum State: Sendable, Hashable {
        case on
        case off
        /// MacCare couldn't find out from inside the App Sandbox.
        case unknown
    }

    let kind: Kind
    let state: State
    /// Extra detail, such as XProtect's version.
    let detail: String?

    var id: Kind.RawValue { kind.rawValue }

    var stateTitle: String {
        switch state {
        case .on: "On"
        case .off: "Off"
        case .unknown: "Can't check"
        }
    }
}
