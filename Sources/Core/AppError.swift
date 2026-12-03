import Foundation

/// A failure explained in a message for the user.
public struct AppError: LocalizedError {
    public let message: String
    /// False when the message tells the user what to do about their own setup or connection.
    public let isBug: Bool
    public var errorDescription: String? { message }

    public init(message: String, isBug: Bool = true) {
        self.message = message
        self.isBug = isBug
    }
}
