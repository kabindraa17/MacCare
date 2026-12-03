import Foundation

/// Decides what stands out about a startup item or an app. Every reason is a fact MacCare checked,
/// never a verdict that something is malware.
enum SecurityRules {
    /// What a startup item runs.
    enum Launch: Sendable, Hashable {
        /// A program, checked by its signature.
        case program(path: String)
        /// A script run by an interpreter such as `sh` or `python3`.
        case script(interpreter: String, path: String)
        /// A command written in the item's file, run by an interpreter (`sh -c …`).
        case command(interpreter: String, text: String)
        /// No program, or none MacCare could work out.
        case none

        /// The file whose signature says who built it.
        var signedPath: String? {
            if case .program(let path) = self { return path }
            return nil
        }
    }

    /// Who signed each app on this Mac, for matching startup items to apps by developer.
    struct AppSigners: Sendable {
        var teamByAppName: [String: String] = [:]
        var appNameByTeam: [String: String] = [:]

        init(_ checks: [AppCheck] = []) {
            for check in checks {
                guard let team = check.signature.team else { continue }
                teamByAppName[check.app.name] = team
                if appNameByTeam[team] == nil { appNameByTeam[team] = check.app.name }
            }
        }
    }

    /// Programs that run scripts. Startup items that start one are judged by the script.
    static let interpreters: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish",
        "perl", "ruby", "php", "node", "osascript", "env",
    ]

    /// Flags that make an interpreter run the next argument as a command.
    private static let commandFlags: Set<String> = ["-c", "-e", "-lc", "-ic"]

    /// Folders any app can write to, which installers rarely use.
    static let sharedFolders = ["/tmp/", "/private/tmp/", "/var/tmp/", "/private/var/tmp/", "/Users/Shared/", "/var/folders/", "/private/var/folders/"]

    /// Folders package managers install into.
    static let packageManagerFolders = ["/opt/homebrew/", "/usr/local/Cellar/", "/usr/local/opt/", "/usr/local/Homebrew/", "/opt/local/", "/nix/"]

    static func isInterpreter(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return interpreters.contains(name) || name.hasPrefix("python")
    }

    /// What `item` runs: a program, or a script or command run by an interpreter.
    static func launch(of item: StartupItem) -> Launch {
        guard let program = item.programPath, !program.isEmpty else { return .none }
        guard isInterpreter(program) else { return .program(path: program) }

        var arguments = item.arguments[...]
        // `/usr/bin/env python3 script.py`: the interpreter is the first argument.
        if (program as NSString).lastPathComponent == "env" {
            while let first = arguments.first, first.hasPrefix("-") || first.contains("=") { arguments = arguments.dropFirst() }
            guard let named = arguments.first, isInterpreter(named) else {
                return arguments.first.map { .program(path: $0) } ?? .program(path: program)
            }
            arguments = arguments.dropFirst()
        }
        while let argument = arguments.first {
            arguments = arguments.dropFirst()
            if commandFlags.contains(argument) {
                return .command(interpreter: program, text: arguments.first ?? "")
            }
            if argument.hasPrefix("-") { continue }
            return .script(interpreter: program, path: argument)
        }
        // An interpreter with nothing to run reads from its input; judge it as a program.
        return .program(path: program)
    }

    static func isShared(_ path: String) -> Bool {
        sharedFolders.contains { path.hasPrefix($0) }
    }

    /// Whether any folder in `path` is hidden, as `~/.local/bin` is.
    static func isInHiddenFolder(_ path: String) -> Bool {
        let folders = (path as NSString).pathComponents.dropLast()
        return folders.contains { $0.hasPrefix(".") && $0 != "." && $0 != ".." }
    }

    static func isFromPackageManager(_ path: String) -> Bool {
        packageManagerFolders.contains { path.hasPrefix($0) }
    }

    /// The app an item belongs to, and whether that's proven. A match by developer counts only
    /// when the program is signed by the same team as the app; a program signed by a developer
    /// with an app on this Mac belongs to that app.
    static func owner(of item: StartupItem, signature: SignatureState?, signers: AppSigners) -> (name: String?, reason: SecurityReason?) {
        switch item.ownerMatch {
        case .insideApp, .label:
            return (item.ownerName, nil)
        case .developer:
            if let owner = item.ownerName, let appTeam = signers.teamByAppName[owner], let team = signature?.team {
                return team == appTeam ? (owner, nil) : (nil, .otherDeveloper)
            }
        case nil:
            break
        }
        if let team = signature?.team, let app = signers.appNameByTeam[team] {
            return (app, nil)
        }
        return (nil, .noApp)
    }

    /// Checks a startup item. `signature` is for the program it runs, when it runs one.
    static func check(
        _ item: StartupItem,
        launch: Launch,
        signature: SignatureState?,
        signers: AppSigners,
        home: URL,
        now: Date = Date()
    ) -> BackgroundItemCheck {
        if item.programState == .missing {
            return BackgroundItemCheck(item: item, signature: nil, launch: launch, ownerName: item.ownerName, reasons: [.programMissing])
        }

        let match = owner(of: item, signature: signature, signers: signers)
        let ownerName = match.name
        var ownerReason = match.reason
        // Apple's own programs don't need an app to explain them.
        if signature == .apple || signature == .appStore {
            ownerReason = nil
        }
        let isOwned = ownerReason == nil
        var reasons: [SecurityReason] = []

        func checkLocation(_ path: String) {
            if isShared(path) {
                reasons.append(.programInSharedFolder)
            } else if isInHiddenFolder(path) {
                reasons.append(.programInHiddenFolder)
            }
        }

        switch launch {
        case .program(let path):
            checkLocation(path)
            let packaged = isFromPackageManager(path)
            switch signature {
            case .broken:
                reasons.append(.brokenSignature)
            case .unsigned, .adHoc:
                if packaged {
                    reasons.append(.packageManager)
                    ownerReason = nil
                } else {
                    reasons.append(isOwned ? .anonymousProgram : .anonymousProgramWithoutApp)
                    ownerReason = nil
                }
            case .unreadable where packaged:
                // The App Sandbox doesn't let MacCare read Homebrew's folder.
                reasons.append(.packageManager)
                ownerReason = nil
            case .unreadable:
                reasons.append(.unreadable)
            case .otherCertificate where packaged:
                reasons.append(.packageManager)
                ownerReason = nil
            case .apple, .appStore, .developerID, .otherCertificate, nil:
                break
            }
        case .script(_, let path):
            checkLocation(path)
            let isYours = path.hasPrefix(home.path + "/") || isShared(path) || !path.hasPrefix("/")
            reasons.append(isYours ? .scriptInYourFolders : .script)
        case .command(_, let text):
            reasons.append(.inlineCommand)
            let lowered = text.lowercased()
            if ["curl ", "wget ", "base64"].contains(where: lowered.contains) {
                reasons.append(.downloadingCommand)
            }
        case .none:
            break
        }

        if item.label.lowercased().hasPrefix("com.apple.") {
            switch signature {
            case .some(let signature) where signature.isFromApple:
                break
            case .unreadable:
                reasons.append(.appleNameUnchecked)
            default:
                reasons.append(.appleNameNotFromApple)
            }
        }

        if let ownerReason { reasons.append(ownerReason) }
        if !isOwned, let modified = item.modificationDate, now.timeIntervalSince(modified) < 7 * 86_400 {
            reasons.append(.recentlyChanged)
        }
        return BackgroundItemCheck(
            item: item, signature: signature, launch: launch, ownerName: isOwned ? ownerName : nil,
            reasons: reasons.sorted { $0.level > $1.level }
        )
    }

    /// Checks an app's signature.
    static func check(_ app: InstalledApp, signature: SignatureState, isDeep: Bool, origin: DownloadOrigin?) -> AppCheck {
        var reasons: [SecurityReason] = []
        switch signature {
        case .broken: reasons.append(.brokenSignature)
        case .unsigned, .adHoc: reasons.append(.anonymousProgram)
        case .otherCertificate: reasons.append(.otherCertificate)
        case .unreadable: reasons.append(.unreadable)
        case .apple, .appStore, .developerID: break
        }
        if app.isAppleApp, signature != .unreadable, signature != .appStore, !signature.isFromApple {
            reasons.append(.appleNameNotFromApple)
        }
        return AppCheck(app: app, signature: signature, isDeep: isDeep, origin: origin, reasons: reasons.sorted { $0.level > $1.level })
    }
}
