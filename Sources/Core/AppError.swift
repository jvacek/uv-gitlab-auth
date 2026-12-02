import Foundation

/// A failure explained in a message for the user.
public struct AppError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }

    public init(message: String) {
        self.message = message
    }
}
