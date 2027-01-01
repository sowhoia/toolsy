import Foundation

nonisolated struct ActionError: LocalizedError, Equatable {
    let message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }

    static var unavailable: Self { Self(String(localized: "Not available on this Mac")) }
}
