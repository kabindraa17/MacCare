import Foundation

/// Reads whether macOS's own protections are on. Must run off the main actor.
protocol SystemProtectionReading: Sendable {
    func protections() async -> [ProtectionStatus]
}

/// Reads protections from files and from the command-line tools macOS includes. Anything the App
/// Sandbox blocks is reported as unknown, never guessed.
struct SystemProtectionReader: SystemProtectionReading {
    /// Runs a tool and returns what it printed, or `nil` if it couldn't run or failed.
    var runTool: @Sendable (_ path: String, _ arguments: [String]) async -> String? = SystemProtectionReader.run
    var xprotectInfo = URL(filePath: "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist")
    var softwareUpdatePreferences = URL(filePath: "/Library/Preferences/com.apple.SoftwareUpdate.plist")

    @concurrent
    func protections() async -> [ProtectionStatus] {
        async let fileVault = runTool("/usr/bin/fdesetup", ["status"])
        async let integrity = runTool("/usr/bin/csrutil", ["status"])
        async let gatekeeper = runTool("/usr/sbin/spctl", ["--status"])
        async let firewall = runTool("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"])
        return [
            xprotect(),
            Self.parseFileVault(await fileVault),
            Self.parseIntegrity(await integrity),
            Self.parseGatekeeper(await gatekeeper),
            Self.parseFirewall(await firewall),
            securityUpdates(),
        ]
    }

    func xprotect(now: Date = Date()) -> ProtectionStatus {
        guard let info = NSDictionary(contentsOf: xprotectInfo) as? [String: Any] else {
            return ProtectionStatus(kind: .xprotect, state: .unknown, detail: nil)
        }
        let version = info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String
        let updated = try? xprotectInfo.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        var parts: [String] = []
        if let version { parts.append("Version \(version)") }
        if let updated { parts.append("updated \(updated.formatted(.relative(presentation: .named, unitsStyle: .wide)))") }
        return ProtectionStatus(kind: .xprotect, state: .on, detail: parts.isEmpty ? nil : parts.joined(separator: ", "))
    }

    /// Security responses and system files install automatically unless turned off, so a missing
    /// setting means on.
    func securityUpdates() -> ProtectionStatus {
        guard let preferences = NSDictionary(contentsOf: softwareUpdatePreferences) as? [String: Any] else {
            return ProtectionStatus(kind: .securityUpdates, state: .unknown, detail: nil)
        }
        let critical = preferences["CriticalUpdateInstall"] as? Bool ?? true
        let config = preferences["ConfigDataInstall"] as? Bool ?? true
        return ProtectionStatus(
            kind: .securityUpdates,
            state: critical && config ? .on : .off,
            detail: critical && config ? nil : "Turned off in Software Update's Automatic Updates options"
        )
    }

    // MARK: - Parsing

    static func parseFileVault(_ output: String?) -> ProtectionStatus {
        let text = output?.lowercased() ?? ""
        let state: ProtectionStatus.State = if text.contains("filevault is on") {
            .on
        } else if text.contains("filevault is off") {
            .off
        } else {
            .unknown
        }
        let detail = text.contains("in progress") ? "Encryption in progress" : nil
        return ProtectionStatus(kind: .fileVault, state: state, detail: detail)
    }

    static func parseIntegrity(_ output: String?) -> ProtectionStatus {
        let text = output?.lowercased() ?? ""
        let state: ProtectionStatus.State = if text.contains("status: enabled") {
            .on
        } else if text.contains("status: disabled") {
            .off
        } else {
            .unknown
        }
        // A custom configuration turns off parts of it.
        let detail = text.contains("custom configuration") ? "Some parts are turned off" : nil
        return ProtectionStatus(kind: .systemIntegrity, state: state, detail: detail)
    }

    static func parseGatekeeper(_ output: String?) -> ProtectionStatus {
        let text = output?.lowercased() ?? ""
        let state: ProtectionStatus.State = if text.contains("assessments enabled") {
            .on
        } else if text.contains("assessments disabled") {
            .off
        } else {
            .unknown
        }
        return ProtectionStatus(kind: .gatekeeper, state: state, detail: nil)
    }

    static func parseFirewall(_ output: String?) -> ProtectionStatus {
        let text = output?.lowercased() ?? ""
        let state: ProtectionStatus.State = if text.contains("disabled") || text.contains("state = 0") {
            .off
        } else if text.contains("enabled") || text.contains("blocking all") || text.contains("state = 1") || text.contains("state = 2") {
            .on
        } else {
            .unknown
        }
        let detail = text.contains("block all") || text.contains("state = 2") ? "Blocking all incoming connections" : nil
        return ProtectionStatus(kind: .firewall, state: state, detail: detail)
    }

    // MARK: - Running tools

    /// Runs a tool for at most five seconds and returns its output if it succeeded.
    @Sendable @concurrent
    static func run(_ path: String, _ arguments: [String]) async -> String? {
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice

        return await withCheckedContinuation { continuation in
            let finished = ProcessFinish(continuation)
            process.terminationHandler = { process in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                finished.resume(process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil)
            }
            do {
                try process.run()
            } catch {
                finished.resume(nil)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if process.isRunning { process.terminate() }
                finished.resume(nil)
            }
        }
    }
}

/// Resumes a continuation once, whichever of finishing or timing out happens first.
private final class ProcessFinish: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?

    init(_ continuation: CheckedContinuation<String?, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: String?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
