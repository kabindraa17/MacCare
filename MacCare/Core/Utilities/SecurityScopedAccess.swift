import Foundation
import os

/// Balances `startAccessingSecurityScopedResource()` with exactly one `stop` call,
/// either explicitly or when the object is released.
final class SecurityScopedAccess: Sendable {
    let url: URL
    /// False when macOS didn't need to (or couldn't) start scoped access, for example outside the
    /// sandbox or for paths inside the app's own container. Reads may still succeed.
    let didStartAccessing: Bool
    private let isActive: OSAllocatedUnfairLock<Bool>

    init(url: URL) {
        self.url = url
        let started = url.startAccessingSecurityScopedResource()
        didStartAccessing = started
        isActive = OSAllocatedUnfairLock(initialState: started)
    }

    func stop() {
        let shouldStop = isActive.withLock { active in
            defer { active = false }
            return active
        }
        if shouldStop {
            url.stopAccessingSecurityScopedResource()
        }
    }

    deinit {
        stop()
    }
}
