import Foundation
import Observation

struct PresentedError: Identifiable, Sendable, Equatable {
    let id = UUID()
    let title: String
    let message: String
}

/// Shows user-facing errors from anywhere in the app as alerts, one at a time. Errors that arrive
/// while one is showing wait their turn instead of replacing it.
@Observable
@MainActor
final class ErrorCenter {
    /// Errors waiting to be shown. The first is showing now.
    private(set) var pending: [PresentedError] = []

    /// At most this many errors wait. A burst of failures shouldn't mean dismissing dozens of alerts.
    static let maxPending = 5

    var current: PresentedError? { pending.first }

    func present(_ title: String, _ error: any Error) {
        var message = error.localizedDescription
        if let suggestion = (error as? LocalizedError)?.recoverySuggestion {
            message += "\n\n" + suggestion
        }
        present(title: title, message: message)
    }

    func present(title: String, message: String) {
        // The same problem reported twice in a row is shown once.
        guard !pending.contains(where: { $0.title == title && $0.message == message }) else { return }
        guard pending.count < Self.maxPending else { return }
        pending.append(PresentedError(title: title, message: message))
    }

    /// Dismisses the error showing now, revealing the next one if any.
    func dismissCurrent() {
        guard !pending.isEmpty else { return }
        pending.removeFirst()
    }
}
