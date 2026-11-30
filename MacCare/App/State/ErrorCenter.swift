import Foundation
import Observation

struct PresentedError: Identifiable, Sendable, Equatable {
    let id = UUID()
    let title: String
    let message: String
}

/// Shows user-facing errors from anywhere in the app as a single alert.
@Observable
@MainActor
final class ErrorCenter {
    var current: PresentedError?

    func present(_ title: String, _ error: any Error) {
        var message = error.localizedDescription
        if let suggestion = (error as? LocalizedError)?.recoverySuggestion {
            message += "\n\n" + suggestion
        }
        current = PresentedError(title: title, message: message)
    }

    func present(title: String, message: String) {
        current = PresentedError(title: title, message: message)
    }
}
